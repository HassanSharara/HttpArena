//! Thread-local PostgreSQL access for water_http. Self-contained: the
//! connection pool lives in this file too.
//!
//! This module never spawns a thread. Every thread that serves requests owns
//! its own connections:
//!
//! 1. before your threads start, call [`set_workers`] once with their count,
//! 2. each of your threads calls [`init_thread`] once, from inside its own
//!    `LocalSet`, before it starts serving. It spawns a tokio task that opens
//!    this thread's connections in the background and returns at once (use
//!    [`init_thread_wait`] to wait for them instead). A thread that skips it
//!    connects on its first query,
//! 3. the HTTP handlers then just call [`items`] / [`fortunes`], which use the
//!    connections of the thread they run on. A connection never leaves its thread.
//!
//! Needs: `tokio` (features `rt`, `time`, `sync`), `tokio-postgres`
//! (feature `with-serde_json-1`), `serde` (feature `derive`) and `serde_json`.

use std::cell::Cell;
use std::rc::Rc;
use std::sync::OnceLock;
use std::time::Duration;

use serde::Serialize;
use tokio::sync::OnceCell;
use tokio_postgres::types::ToSql;
use tokio_postgres::{connect, Client, NoTls, Row, Statement};

/// Threads sharing `DATABASE_MAX_CONN`.
static WORKERS: OnceLock<usize> = OnceLock::new();

/// `DATABASE_URL`, leaked once because `fill_pool` needs a `&'static str`.
static URL: OnceLock<Option<&'static str>> = OnceLock::new();

thread_local! {
    // One pool per thread. The `OnceCell` makes the first connect run once
    // while concurrent callers on the same thread wait for it. It is behind an
    // `Rc` so it can be cloned out of the thread-local and awaited.
    static POOL: Rc<OnceCell<Rc<DbConnectionPool>>> = Rc::new(OnceCell::new());
}

// ----------------------------------------------------------------------
// the connection pool
// ----------------------------------------------------------------------

/// SQL of the `/fortunes` query.
pub const FORTUNES_QUERY: &str = "SELECT id, message FROM fortune";

/// SQL of the `/async-db` items query (`$1`, `$2` = price range, `$3` = limit).
pub const ITEMS_QUERY: &str = "SELECT id, name, category, price, quantity, active, tags, \
                               rating_score, rating_count FROM items \
                               WHERE price BETWEEN $1 AND $2 LIMIT $3";

/// One PostgreSQL connection with its prepared statements.
pub struct PgConnection {
    pub cl: Client,
    /// [`FORTUNES_QUERY`]
    pub fortune: Statement,
    /// [`ITEMS_QUERY`]
    pub items: Statement,
}

impl PgConnection {
    /// Connects (5 s timeout) and prepares the statements.
    pub async fn connect(db_url: &str) -> Result<PgConnection, ()> {
        let (cl, conn) = tokio::time::timeout(Duration::from_secs(5), connect(db_url, NoTls))
            .await
            .map_err(|_| ())?
            .map_err(|_| ())?;

        // drives the socket until the client is dropped
        _ = tokio::task::spawn(async move {
            let _ = conn.await;
        });

        let fortune = cl.prepare(FORTUNES_QUERY).await.map_err(|_| ())?;
        let items = cl.prepare(ITEMS_QUERY).await.map_err(|_| ())?;

        Ok(PgConnection { cl, fortune, items })
    }
}

/// Several [`PgConnection`]s handed out round-robin.
///
/// The connections are `Rc`, so a pool stays on the thread that built it.
pub struct DbConnectionPool {
    connections: Vec<Rc<PgConnection>>,
    next: Cell<usize>,
}

impl DbConnectionPool {
    /// An empty pool with room for `size` connections.
    pub fn with_capacity(size: usize) -> Self {
        DbConnectionPool {
            connections: Vec::with_capacity(size),
            next: Cell::new(0),
        }
    }

    /// Number of open connections.
    #[inline(always)]
    pub fn len(&self) -> usize {
        self.connections.len()
    }

    /// True when no connection could be opened.
    #[inline(always)]
    pub fn is_empty(&self) -> bool {
        self.connections.is_empty()
    }

    /// The next connection, round-robin.
    ///
    /// Panics on an empty pool. [`worker_pool`] never hands out an empty one.
    #[inline(always)]
    pub fn get_connection(&self) -> &Rc<PgConnection> {
        let n = self.next.get().wrapping_add(1);
        self.next.set(n);
        &self.connections[n % self.connections.len()]
    }

    /// Opens `size` connections, each retried up to 5 times. Connections that
    /// still fail are skipped, so the pool can end up smaller than `size`
    /// (or empty).
    pub async fn fill_pool(&mut self, url: &'static str, size: usize) {
        let mut tasks = Vec::with_capacity(size);
        for _ in 0..size {
            tasks.push(tokio::task::spawn(async move {
                for attempt in 0..5 {
                    match PgConnection::connect(url).await {
                        Ok(conn) => return Ok(conn),
                        Err(_) if attempt < 4 => {
                            tokio::time::sleep(Duration::from_millis(100)).await;
                        }
                        Err(_) => return Err(()),
                    }
                }
                Err(())
            }));
        }
        for t in tasks {
            if let Ok(Ok(conn)) = t.await {
                self.connections.push(Rc::new(conn));
            }
        }
    }
}

// ----------------------------------------------------------------------
// connecting
// ----------------------------------------------------------------------

/// Records how many threads split `DATABASE_MAX_CONN` between their pools.
/// Call it once, before your threads start. Without it every thread assumes it
/// is the only one and opens all of `DATABASE_MAX_CONN` connections.
pub fn set_workers(workers: usize) {
    let _ = WORKERS.set(workers.max(2));
}

fn database_url() -> Option<&'static str> {
    *URL.get_or_init(|| {
        std::env::var("DATABASE_URL")
            .ok()
            .map(|url| &*Box::leak(url.into_boxed_str()))
    })
}

async fn open() -> Result<Rc<DbConnectionPool>, ()> {
    let url = database_url().ok_or(())?;
    let max_conn = std::env::var("DATABASE_MAX_CONN")
        .ok()
        .and_then(|v| v.parse::<usize>().ok())
        .unwrap_or(256);
    let workers = WORKERS.get().copied().unwrap_or(1);
    let size = (max_conn / workers).max(1);

    let mut pool = DbConnectionPool::with_capacity(size);
    pool.fill_pool(url, size).await;

    // `get_connection` takes `% len`, so an empty pool must never be stored
    if pool.is_empty() {
        return Err(());
    }
    Ok(Rc::new(pool))
}

/// This thread's pool, connecting on first use.
///
/// Returns `None` when `DATABASE_URL` is unset or no connection could be
/// opened. A failed attempt is not cached, so the next call tries again.
pub async fn worker_pool() -> Option<Rc<DbConnectionPool>> {
    let cell = POOL.with(Rc::clone);
    cell.get_or_try_init(open).await.ok().cloned()
}

/// Starts opening the calling thread's connections in a background tokio task
/// and returns at once, instead of waiting for them or waiting for the first
/// query.
///
/// Call it once on every thread that will serve requests, from inside that
/// thread's `LocalSet` (the pool holds `Rc`s, so the task has to stay on this
/// thread, and `spawn_local` panics outside a `LocalSet`). It is safe to call
/// more than once.
///
/// A query that arrives while the task is still connecting just waits for that
/// same attempt (they share one `OnceCell`), so connections are never opened
/// twice. The returned handle yields `true` when this thread ended up with a
/// usable pool. Drop it if you don't care, or `.await` it to wait.
pub fn init_thread() -> tokio::task::JoinHandle<bool> {
    tokio::task::spawn_local(async { worker_pool().await.is_some() })
}

/// Same as [`init_thread`] but as a plain future: opens the calling thread's
/// connections and waits until they are ready. Returns `true` when this thread
/// has a usable pool. Needs no `LocalSet`.
pub async fn init_thread_wait() -> bool {
    worker_pool().await.is_some()
}

// ----------------------------------------------------------------------
// models
// ----------------------------------------------------------------------

#[derive(Serialize)]
pub struct DbRating {
    score: i32,
    count: i32,
}

#[derive(Serialize)]
pub struct DbItem<'a> {
    id: i32,
    name: &'a str,
    category: &'a str,
    price: i32,
    quantity: i32,
    active: bool,
    tags: serde_json::Value,
    rating: DbRating,
}

#[derive(Serialize)]
pub struct DbList<'a> {
    pub items: crate::buffers::DbItemsModels<'a>,
    pub count: usize,
}

pub fn item(row: &Row) -> DbItem<'_> {
    DbItem {
        id: row.get(0),
        name: row.get(1),
        category: row.get(2),
        price: row.get(3),
        quantity: row.get(4),
        active: row.get(5),
        tags: row.get(6),
        rating: DbRating {
            score: row.get(7),
            count: row.get(8),
        },
    }
}

// ----------------------------------------------------------------------
// queries (what the HTTP handlers call)
// ----------------------------------------------------------------------

/// All `fortune` rows as `(id, message)`, or `None` without a database or on
/// a database error.
pub async fn fortunes() -> Option<Vec<Row>> {
    let pool = worker_pool().await?;
    let conn = pool.get_connection();
    conn.cl.query(&conn.fortune, &[]).await.ok()
}

/// Rows of the items in the requested price range, or `None` without a
/// database or on a database error. `None` is meant to become a `500`, so a
/// failed query is counted as one instead of passing for an empty result.
pub async fn items(min: i32, max: i32, limit: i64) -> Option<Vec<Row>> {
    let pool = worker_pool().await?;
    let conn = pool.get_connection();
    let params: [&(dyn ToSql + Sync); 3] = [&min, &max, &limit];
    conn.cl.query(&conn.items, &params).await.ok()
}

/// Turns the rows from [`items`] into the JSON body.
// pub fn list(rows: &[Row]) -> DbList<'_> {
//     let items: Vec<_> = rows.iter().map(item).collect();
//     DbList {
//         count: items.len(),
//         items,
//     }
// }

/// Query parameters with the same defaults and limits as the actix version.
pub fn price_range(min: Option<i32>, max: Option<i32>, limit: Option<i32>) -> (i32, i32, i64) {
    (
        min.unwrap_or(10),
        max.unwrap_or(50),
        i64::from(limit.unwrap_or(50).clamp(1, 50)),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn price_range_defaults_and_clamp() {
        assert_eq!(price_range(None, None, None), (10, 50, 50));
        assert_eq!(price_range(Some(1), Some(2), Some(0)), (1, 2, 1));
        assert_eq!(price_range(None, None, Some(1000)), (10, 50, 50));
    }

    #[test]
    fn empty_pool_reports_empty() {
        let pool = DbConnectionPool::with_capacity(4);
        assert!(pool.is_empty());
        assert_eq!(pool.len(), 0);
    }
}

// ----------------------------------------------------------------------
// Example handler (water_http). Adjust `Holder`, the module path and the
// query accessor to your project.
// ----------------------------------------------------------------------
//
// WaterController! {
//     holder -> MainHolder,
//     name -> DbController,
//     functions -> {
//         GET "async-db" async_db(context) {
//             let q = |key: &str| context.get_from_query(key).and_then(|v| v.parse::<i32>().ok());
//             let (min, max, limit) = price_range(q("min"), q("max"), q("limit"));
//
//             let Some(rows) = items(min, max, limit).await else {
//                 _ = context
//                     .send_status_code_as_final_response(
//                         water_http::http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR,
//                     )
//                     .await;
//                 return;
//             };
//             let body = list(&rows);
//             let mut sender = context.sender();
//             _ = sender.send_json(&body).await;
//         }
//     }
// }