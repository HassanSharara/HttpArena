//! Thread-local recycling of the four buffers the two endpoints need:
//!
//! | endpoint     | models (rows -> structs)          | bytes (the written response) |
//! |--------------|-----------------------------------|------------------------------|
//! | `/fortunes`  | [`FortunesModels`] `Vec<Fortune>` | [`FortunesBytes`] HTML       |
//! | `/async-db`  | [`DbItemsModels`]  `Vec<DbItem>`  | [`DbItemsBytes`]  JSON       |
//!
//! Each `new()` / `with_capacity()` pops a buffer from the calling thread's
//! cache (or allocates one), and dropping the guard clears it and puts it back.
//! Every cache is per thread, so there is no locking.
//!
//! ```ignore
//! let rows = fortunes().await?;                       // rows first ...
//! let mut models = FortunesModels::new();             // ... guards after them
//! models.extend(rows.iter().map(|r| Fortune { id: r.get(0), message: r.get(1) }));
//!
//! let mut html = FortunesBytes::new();
//! FortunesTemplate { fortunes: models }.write_call(&mut BytesMuteWriter(&mut *html));
//! send(&html[..]).await;
//! // models and html are recycled here
//! ```
//!
//! `DbItemsModels` also implements `serde::Serialize`, as a plain JSON array, so
//! it can sit directly inside a response struct:
//!
//! ```ignore
//! #[derive(Serialize)]
//! pub struct DbList<'a> {
//!     pub items: DbItemsModels<'a>,
//!     pub count: usize,
//! }
//!
//! let rows = items(min, max, limit).await?;           // rows first
//! let mut models = DbItemsModels::new();
//! models.extend(rows.iter().map(item));
//! let list = DbList { count: models.len(), items: models };
//!
//! let mut json = DbItemsBytes::new();
//! sonic_rs::to_writer(BytesMuteWriter(&mut *json), &list).ok()?;
//! // `list` (and its models vec) and `json` are recycled when they drop
//! ```
//!
//! NOTE on the two `Models` guards: they hold items that borrow from the
//! database rows, so create them AFTER the rows. Locals drop in reverse order,
//! so the guard then goes away (and recycles its empty `Vec`) before the rows
//! do. The compiler rejects the opposite order.

// Both types must borrow from the rows: `Fortune<'a>` and `DbItem<'a>`.
use crate::db::DbItem;
use crate::fortunes::Fortune;

// ----------------------------------------------------------------------
// limits
// ----------------------------------------------------------------------

/// fortunes models (the table has 12 rows, plus the one added at request time)
pub const FORTUNES_MODELS_DEFAULT_CAPACITY: usize = 16;
pub const FORTUNES_MODELS_MAX_KEPT_CAPACITY: usize = 64;
pub const FORTUNES_MODELS_MAX_CACHED: usize = 64;

/// fortunes html
pub const FORTUNES_BYTES_DEFAULT_CAPACITY: usize = 16 * 1024;
pub const FORTUNES_BYTES_MAX_KEPT_CAPACITY: usize = 32 * 1024;
pub const FORTUNES_BYTES_MAX_CACHED: usize = 64;

/// db items models (`/async-db` limits the result to 50 rows)
pub const DB_ITEMS_MODELS_DEFAULT_CAPACITY: usize = 50;
pub const DB_ITEMS_MODELS_MAX_KEPT_CAPACITY: usize = 128;
pub const DB_ITEMS_MODELS_MAX_CACHED: usize = 64;

/// db items json
pub const DB_ITEMS_BYTES_DEFAULT_CAPACITY: usize = 16 * 1024;
pub const DB_ITEMS_BYTES_MAX_KEPT_CAPACITY: usize = 2 * DB_ITEMS_BYTES_DEFAULT_CAPACITY;
pub const DB_ITEMS_BYTES_MAX_CACHED: usize = 64;

// ----------------------------------------------------------------------
// recycled `BytesMut` (the written response)
// ----------------------------------------------------------------------

// `BytesMut` comes from the `bytes` crate. If your writers import it from
// `tokio_postgres::types::private`, change the `::bytes::` paths below so
// the types match.

/// Generates a thread-local cache and a guard for a `BytesMut`.
macro_rules! recycled_bytes {
    (
        $(#[$meta:meta])*
        $guard:ident, $cache:ident,
        default_capacity: $default_cap:expr,
        max_kept_capacity: $max_cap:expr,
        max_cached: $max_cached:expr $(,)?
    ) => {
        ::std::thread_local! {
            static $cache: ::std::cell::RefCell<Vec<::bytes::BytesMut>> =
                const { ::std::cell::RefCell::new(Vec::new()) };
        }

        $(#[$meta])*
        ///
        /// It can be moved to another thread. It is then recycled into the cache
        /// of the thread that drops it.
        pub struct $guard {
            // `None` only after `into_inner` / `freeze` took the buffer out
            inner: Option<::bytes::BytesMut>,
        }

        impl $guard {
            /// An empty buffer with the default capacity.
            pub fn new() -> Self {
                Self::with_capacity($default_cap)
            }

            /// An empty buffer with room for at least `cap` bytes.
            pub fn with_capacity(cap: usize) -> Self {
                let mut buf = $cache
                    .with(|cache| cache.borrow_mut().pop())
                    .unwrap_or_default();
                // the buffer is empty, so this guarantees `cap` bytes of room
                buf.reserve(cap);
                Self { inner: Some(buf) }
            }

            /// Takes the buffer out for good. It is not recycled.
            pub fn into_inner(mut self) -> ::bytes::BytesMut {
                self.inner.take().expect("buffer already taken")
            }

            /// Freezes the contents into `Bytes`, for a response that may
            /// outlive the guard. Not recycled, because `Bytes` may outlive it.
            pub fn freeze(self) -> ::bytes::Bytes {
                self.into_inner().freeze()
            }

            /// Buffers waiting in the calling thread's cache.
            pub fn pooled() -> usize {
                $cache.with(|cache| cache.borrow().len())
            }

            /// Drops every buffer in the calling thread's cache.
            pub fn clear_pool() {
                $cache.with(|cache| cache.borrow_mut().clear());
            }
        }

        impl Default for $guard {
            fn default() -> Self {
                Self::new()
            }
        }

        impl ::std::ops::Deref for $guard {
            type Target = ::bytes::BytesMut;

            #[inline(always)]
            fn deref(&self) -> &::bytes::BytesMut {
                self.inner.as_ref().expect("buffer already taken")
            }
        }

        impl ::std::ops::DerefMut for $guard {
            #[inline(always)]
            fn deref_mut(&mut self) -> &mut ::bytes::BytesMut {
                self.inner.as_mut().expect("buffer already taken")
            }
        }

        impl Drop for $guard {
            fn drop(&mut self) {
                let Some(mut buf) = self.inner.take() else { return };
                // don't keep a buffer that grew huge for one specific request
                if buf.capacity() > $max_cap {
                    return;
                }
                buf.clear();
                // `try_with`: the cache may already be gone while the thread exits
                let _ = $cache.try_with(|cache| {
                    let mut cache = cache.borrow_mut();
                    if cache.len() < $max_cached {
                        cache.push(buf);
                    }
                });
            }
        }
    };
}

recycled_bytes!(
    /// The HTML of the `/fortunes` response, a `BytesMut` that returns to the
    /// thread-local cache when dropped.
    FortunesBytes, FORTUNES_BYTES_CACHE,
    default_capacity: FORTUNES_BYTES_DEFAULT_CAPACITY,
    max_kept_capacity: FORTUNES_BYTES_MAX_KEPT_CAPACITY,
    max_cached: FORTUNES_BYTES_MAX_CACHED,
);

recycled_bytes!(
    /// The JSON of the `/async-db` response, a `BytesMut` that returns to the
    /// thread-local cache when dropped.
    DbItemsBytes, DB_ITEMS_BYTES_CACHE,
    default_capacity: DB_ITEMS_BYTES_DEFAULT_CAPACITY,
    max_kept_capacity: DB_ITEMS_BYTES_MAX_KEPT_CAPACITY,
    max_cached: DB_ITEMS_BYTES_MAX_CACHED,
);

// ----------------------------------------------------------------------
// recycled `Vec`s of models that borrow from the database rows
// ----------------------------------------------------------------------

/// Generates a thread-local cache and a guard for `Vec<$item<'a>>`.
///
/// Attributes placed before the guard name (docs, `#[derive(...)]`, ...) are
/// put on the generated struct.
///
/// The cache stores the vectors as `Vec<$item<'static>>`, always EMPTY, so no
/// reference can outlive the rows it pointed into:
/// - 'static -> 'a (taking one out) is a plain covariant coercion, no `unsafe`,
/// - 'a -> 'static (putting one back) is a `transmute` done only after
///   `clear()`. An empty `Vec` holds no values, and the two types have the
///   same layout because only the lifetime differs.
macro_rules! recycled_models {
    (
        $(#[$meta:meta])*
        $guard:ident, $cache:ident, $item:ident,
        default_capacity: $default_cap:expr,
        max_kept_capacity: $max_cap:expr,
        max_cached: $max_cached:expr $(,)?
    ) => {
        ::std::thread_local! {
            static $cache: ::std::cell::RefCell<Vec<Vec<$item<'static>>>> =
                const { ::std::cell::RefCell::new(Vec::new()) };
        }

        $(#[$meta])*
        pub struct $guard<'a> {
            // `None` only after `into_inner` took the vector out
            inner: Option<Vec<$item<'a>>>,
        }

        impl<'a> $guard<'a> {
            /// An empty vector with the default capacity.
            pub fn new() -> Self {
                Self::with_capacity($default_cap)
            }

            /// An empty vector with room for at least `cap` items.
            pub fn with_capacity(cap: usize) -> Self {
                let recycled: Option<Vec<$item<'static>>> =
                    $cache.with(|cache| cache.borrow_mut().pop());
                let mut vec: Vec<$item<'a>> = recycled.unwrap_or_default();
                // the vector is empty, so this guarantees `cap` items of room
                vec.reserve(cap);
                Self { inner: Some(vec) }
            }

            /// Takes the vector out for good. It is not recycled.
            pub fn into_inner(mut self) -> Vec<$item<'a>> {
                self.inner.take().expect("vector already taken")
            }

            /// Vectors waiting in the calling thread's cache.
            pub fn pooled() -> usize {
                $cache.with(|cache| cache.borrow().len())
            }

            /// Drops every vector in the calling thread's cache.
            pub fn clear_pool() {
                $cache.with(|cache| cache.borrow_mut().clear());
            }
        }

        impl<'a> Default for $guard<'a> {
            fn default() -> Self {
                Self::new()
            }
        }

        impl<'a> ::std::ops::Deref for $guard<'a> {
            type Target = Vec<$item<'a>>;

            #[inline(always)]
            fn deref(&self) -> &Vec<$item<'a>> {
                self.inner.as_ref().expect("vector already taken")
            }
        }

        impl<'a> ::std::ops::DerefMut for $guard<'a> {
            #[inline(always)]
            fn deref_mut(&mut self) -> &mut Vec<$item<'a>> {
                self.inner.as_mut().expect("vector already taken")
            }
        }

        // lets `for x in &guard` and a template's `{{#each guard}}` iterate it
        impl<'a, 'b> IntoIterator for &'b $guard<'a> {
            type Item = &'b $item<'a>;
            type IntoIter = ::std::slice::Iter<'b, $item<'a>>;

            fn into_iter(self) -> Self::IntoIter {
                self.iter()
            }
        }

        impl<'a, 'b> IntoIterator for &'b mut $guard<'a> {
            type Item = &'b mut $item<'a>;
            type IntoIter = ::std::slice::IterMut<'b, $item<'a>>;

            fn into_iter(self) -> Self::IntoIter {
                self.iter_mut()
            }
        }

        impl<'a> Drop for $guard<'a> {
            fn drop(&mut self) {
                let Some(mut vec) = self.inner.take() else { return };
                // don't keep a vector that grew huge for one specific request
                if vec.capacity() > $max_cap {
                    return;
                }
                // drops every item, so nothing borrowed is left inside
                vec.clear();
                // Safety: `vec` is empty, see the note on the macro
                let vec: Vec<$item<'static>> = unsafe {
                    ::std::mem::transmute::<Vec<$item<'a>>, Vec<$item<'static>>>(vec)
                };
                // `try_with`: the cache may already be gone while the thread exits
                let _ = $cache.try_with(|cache| {
                    let mut cache = cache.borrow_mut();
                    if cache.len() < $max_cached {
                        cache.push(vec);
                    }
                });
            }
        }
    };
}

recycled_models!(
    /// The `Fortune` models of one `/fortunes` response, a `Vec<Fortune>` that
    /// returns to the thread-local cache when dropped.
    FortunesModels, FORTUNES_MODELS_CACHE, Fortune,
    default_capacity: FORTUNES_MODELS_DEFAULT_CAPACITY,
    max_kept_capacity: FORTUNES_MODELS_MAX_KEPT_CAPACITY,
    max_cached: FORTUNES_MODELS_MAX_CACHED,
);

recycled_models!(
    /// The `DbItem` models of one `/async-db` response, a `Vec<DbItem>` that
    /// returns to the thread-local cache when dropped.
    ///
    /// Serializes as a plain JSON array of its items (`transparent`).
    #[derive(serde::Serialize)]
    #[serde(transparent)]
    DbItemsModels, DB_ITEMS_MODELS_CACHE, DbItem,
    default_capacity: DB_ITEMS_MODELS_DEFAULT_CAPACITY,
    max_kept_capacity: DB_ITEMS_MODELS_MAX_KEPT_CAPACITY,
    max_cached: DB_ITEMS_MODELS_MAX_CACHED,
);

/// Empties the four caches of the calling thread.
pub fn clear_all() {
    FortunesModels::clear_pool();
    FortunesBytes::clear_pool();
    DbItemsModels::clear_pool();
    DbItemsBytes::clear_pool();
}

#[cfg(test)]
mod tests {
    use super::*;

    // a stand-in model that borrows, like `Fortune` and `DbItem`
    pub struct Item<'a>(pub &'a str);

    recycled_models!(
        TestModels, TEST_MODELS_CACHE, Item,
        default_capacity: 4,
        max_kept_capacity: 64,
        max_cached: 2,
    );

    // same, but serializable, to test the attributes forwarded by the macro
    #[derive(serde::Serialize)]
    pub struct SerItem<'a>(pub &'a str);

    recycled_models!(
        #[derive(serde::Serialize)]
        #[serde(transparent)]
        SerModels, SER_MODELS_CACHE, SerItem,
        default_capacity: 4,
        max_kept_capacity: 64,
        max_cached: 2,
    );

    #[test]
    fn bytes_come_back_empty_with_their_capacity() {
        FortunesBytes::clear_pool();
        {
            let mut html = FortunesBytes::with_capacity(1024);
            html.extend_from_slice(&[7u8; 10_000]);
            assert_eq!(FortunesBytes::pooled(), 0);
        }
        assert_eq!(FortunesBytes::pooled(), 1);

        let html = FortunesBytes::with_capacity(1024);
        assert!(html.is_empty());
        assert!(html.capacity() >= 10_000, "capacity should be reused");
    }

    #[test]
    fn the_two_bytes_pools_are_separate() {
        clear_all();
        drop(FortunesBytes::new());
        assert_eq!(FortunesBytes::pooled(), 1);
        assert_eq!(DbItemsBytes::pooled(), 0);
    }

    #[test]
    fn oversized_bytes_are_not_kept() {
        FortunesBytes::clear_pool();
        {
            let mut html = FortunesBytes::new();
            html.resize(FORTUNES_BYTES_MAX_KEPT_CAPACITY + 1, 0);
        }
        assert_eq!(FortunesBytes::pooled(), 0);
    }

    #[test]
    fn freeze_and_into_inner_do_not_recycle() {
        DbItemsBytes::clear_pool();
        let mut a = DbItemsBytes::new();
        a.extend_from_slice(b"hello");
        assert_eq!(&a.freeze()[..], b"hello");
        let _inner = DbItemsBytes::new().into_inner();
        assert_eq!(DbItemsBytes::pooled(), 0);
    }

    #[test]
    fn models_are_reused_empty_and_can_borrow_again() {
        TestModels::clear_pool();
        let first = String::from("a b c d e f g h");
        let cap;
        {
            let mut items = TestModels::with_capacity(8);
            for word in first.split(' ') {
                items.push(Item(word));
            }
            cap = items.capacity();
        }
        assert_eq!(TestModels::pooled(), 1);

        // the recycled vector borrows from a different string this time
        let second = String::from("x y");
        let mut items = TestModels::new();
        assert!(items.is_empty(), "stale items must be gone");
        assert!(items.capacity() >= cap);
        for word in second.split(' ') {
            items.push(Item(word));
        }
        assert_eq!(items.len(), 2);
        assert_eq!(items[1].0, "y");
    }

    #[test]
    fn models_guard_can_be_iterated_by_reference() {
        let text = String::from("a b c");
        let mut items = TestModels::new();
        for word in text.split(' ') {
            items.push(Item(word));
        }
        let mut joined = String::new();
        for item in &items {
            joined.push_str(item.0);
        }
        assert_eq!(joined, "abc");
        for item in &mut items {
            item.0 = "z";
        }
        assert!(items.iter().all(|i| i.0 == "z"));
    }

    #[test]
    fn models_guard_serializes_as_a_plain_array() {
        let text = String::from("a b");
        let mut models = SerModels::new();
        for word in text.split(' ') {
            models.push(SerItem(word));
        }
        assert_eq!(serde_json::to_string(&models).unwrap(), r#"["a","b"]"#);

        // and nested inside another struct
        #[derive(serde::Serialize)]
        struct Wrapper<'a> {
            items: SerModels<'a>,
            count: usize,
        }
        let wrapper = Wrapper { count: models.len(), items: models };
        assert_eq!(
            serde_json::to_string(&wrapper).unwrap(),
            r#"{"items":["a","b"],"count":2}"#
        );
    }

    #[test]
    fn models_cache_is_capped() {
        TestModels::clear_pool();
        let guards: Vec<_> = (0..5).map(|_| TestModels::new()).collect();
        drop(guards);
        assert_eq!(TestModels::pooled(), 2);
    }

    #[test]
    fn caches_are_per_thread() {
        FortunesBytes::clear_pool();
        drop(FortunesBytes::new());
        assert_eq!(FortunesBytes::pooled(), 1);
        std::thread::spawn(|| assert_eq!(FortunesBytes::pooled(), 0))
            .join()
            .unwrap();
    }
}