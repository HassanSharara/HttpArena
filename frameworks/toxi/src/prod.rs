//! production-stack: `/public/*` and `/api/*`.
//!
//! Cache-aside over two layers: an in-process map and Redis. A read fills
//! them only when it missed both, and a write clears both after the UPDATE
//! has gone through, which is what the profile checks for.
//!
//! No JWT work happens here. The edge verifies the token through the shared
//! authsvc and hands over an `X-User-Id` the server takes on trust.

use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use redis::aio::MultiplexedConnection;
use toxi_core::extract::FromRequest;
use toxi_core::*;

use crate::db::Db;

/// The profile caps these: an item lives at most a second, a user half a
/// minute, counted from the read that filled it.
const ITEM_TTL: Duration = Duration::from_millis(1000);
const USER_TTL: Duration = Duration::from_secs(30);

const SHARDS: usize = 64;

struct Cached {
    body: Arc<[u8]>,
    expires: Instant,
}

/// L1. Sharded because every worker reads it on every request and one lock
/// would serialise them.
struct L1 {
    shards: Vec<Mutex<HashMap<i32, Cached>>>,
}

impl L1 {
    fn new() -> Self {
        Self { shards: (0..SHARDS).map(|_| Mutex::new(HashMap::new())).collect() }
    }

    fn shard(&self, key: i32) -> &Mutex<HashMap<i32, Cached>> {
        &self.shards[(key as usize) % SHARDS]
    }

    fn get(&self, key: i32) -> Option<Arc<[u8]>> {
        let mut map = self.shard(key).lock().ok()?;
        match map.get(&key) {
            Some(e) if e.expires > Instant::now() => Some(Arc::clone(&e.body)),
            Some(_) => {
                map.remove(&key);
                None
            }
            None => None,
        }
    }

    fn put(&self, key: i32, body: Arc<[u8]>, ttl: Duration) {
        if let Ok(mut map) = self.shard(key).lock() {
            map.insert(key, Cached { body, expires: Instant::now() + ttl });
        }
    }

    fn remove(&self, key: i32) {
        if let Ok(mut map) = self.shard(key).lock() {
            map.remove(&key);
        }
    }
}

pub struct Prod {
    pool: Db,
    /// A handful of multiplexed connections rather than one, so a single
    /// pipeline does not become the ceiling.
    redis: Vec<MultiplexedConnection>,
    next: AtomicUsize,
    items: L1,
    users: L1,
}

impl Prod {
    fn conn(&self) -> MultiplexedConnection {
        let i = self.next.fetch_add(1, Ordering::Relaxed) % self.redis.len();
        self.redis[i].clone()
    }
}

/// None when REDIS_URL is unset, which leaves the /api and /public routes
/// unregistered and the binary unchanged for every other profile.
pub async fn init(pool: Db) -> Option<Arc<Prod>> {
    let url = std::env::var("REDIS_URL").ok()?;
    let n: usize = std::env::var("REDIS_CONNS").ok().and_then(|v| v.parse().ok()).unwrap_or(8);
    let client = redis::Client::open(url).ok()?;
    let mut redis = Vec::with_capacity(n);
    for _ in 0..n {
        redis.push(client.get_multiplexed_tokio_connection().await.ok()?);
    }
    Some(Arc::new(Prod {
        pool,
        redis,
        next: AtomicUsize::new(0),
        items: L1::new(),
        users: L1::new(),
    }))
}

#[derive(serde::Serialize)]
struct Rating {
    score: i32,
    count: i32,
}

#[derive(serde::Serialize)]
struct Item<'a> {
    id: i32,
    name: &'a str,
    category: &'a str,
    price: i32,
    quantity: i32,
    active: bool,
    tags: &'a serde_json::Value,
    rating: Rating,
}

#[derive(serde::Serialize)]
struct User<'a> {
    id: i32,
    name: &'a str,
    email: &'a str,
    plan: &'a str,
}

#[derive(serde::Deserialize)]
pub struct IdPath {
    id: i32,
}

#[derive(serde::Deserialize)]
struct ItemUpdate {
    name: Option<String>,
    price: Option<i32>,
    quantity: Option<i32>,
}

/// Whoever the edge says this is. Absent means the edge let something
/// through it should not have, so 401 rather than guess.
pub struct UserId(i32);

impl FromRequest for UserId {
    async fn from_request(req: &mut toxi_core::ToxiRequest) -> Result<Self> {
        req.headers()
            .get("x-user-id")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.parse().ok())
            .map(UserId)
            .ok_or_else(|| Error::Unauthorized("no user".into()))
    }
}

fn cached_json(body: Arc<[u8]>, hit: bool) -> Result<Response> {
    let res = http::Response::builder()
        .header(http::header::CONTENT_TYPE, "application/json")
        .header("x-cache", if hit { "HIT" } else { "MISS" })
        .body(toxi_core::types::Body::from(bytes::Bytes::copy_from_slice(&body)))
        .map_err(|e| Error::InternalServerError(e.to_string()))?;
    Ok(Response::new(res))
}

fn internal<E: std::fmt::Display>(e: E) -> Error {
    Error::InternalServerError(e.to_string())
}

/// `GET /api/items/{id}`: L1, then Redis, then Postgres, filling what missed.
pub async fn item_read(
    Path(p): Path<IdPath>,
    State(prod): State<Arc<Prod>>,
) -> Result<Response> {
    if let Some(body) = prod.items.get(p.id) {
        return cached_json(body, true);
    }

    let key = format!("item:{}", p.id);
    let mut redis = prod.conn();
    let l2: Option<Vec<u8>> = redis::cmd("GET")
        .arg(&key)
        .query_async(&mut redis)
        .await
        .unwrap_or(None);
    if let Some(bytes) = l2 {
        let body: Arc<[u8]> = bytes.into();
        prod.items.put(p.id, Arc::clone(&body), ITEM_TTL);
        return cached_json(body, true);
    }

    let pool = crate::db::pool(&prod.pool).await?;
    let conn = pool.get().await.ok_or_else(|| internal("no pool"))?;
    let row = conn.client.query_opt(&conn.item, &[&p.id]).await;
    pool.put(conn);
    let row = row.map_err(internal)?;
    let Some(row) = row else {
        return Err(Error::NotFound("no such item".into()));
    };

    let tags: serde_json::Value = row.get(6);
    let body = serde_json::to_vec(&Item {
        id: row.get(0),
        name: row.get(1),
        category: row.get(2),
        price: row.get(3),
        quantity: row.get(4),
        active: row.get(5),
        tags: &tags,
        rating: Rating { score: row.get(7), count: row.get(8) },
    })
    .map_err(internal)?;

    let body: Arc<[u8]> = body.into();
    prod.items.put(p.id, Arc::clone(&body), ITEM_TTL);
    let _: std::result::Result<(), _> = redis::cmd("SET")
        .arg(&key)
        .arg(&*body)
        .arg("PX")
        .arg(ITEM_TTL.as_millis() as u64)
        .query_async(&mut redis)
        .await;

    cached_json(body, false)
}

/// `POST /api/items/{id}`: the UPDATE runs whatever the body says, then both
/// layers lose the key, then 204. In that order: a 204 ahead of the UPDATE
/// would let the next read see the old row.
pub async fn item_write(
    Path(p): Path<IdPath>,
    State(prod): State<Arc<Prod>>,
    RawBody(body): RawBody<Vec<u8>>,
) -> Result<Response> {
    let update: ItemUpdate = serde_json::from_slice(&body)
        .map_err(|e| Error::BadRequest(e.to_string()))?;

    let pool = crate::db::pool(&prod.pool).await?;
    let conn = pool.get().await.ok_or_else(|| internal("no pool"))?;
    let res = conn
        .client
        .execute(
            &conn.update,
            &[&update.name, &update.price, &update.quantity, &p.id],
        )
        .await;
    pool.put(conn);
    res.map_err(internal)?;

    prod.items.remove(p.id);
    let mut redis = prod.conn();
    let _: std::result::Result<(), _> = redis::cmd("DEL")
        .arg(format!("item:{}", p.id))
        .query_async(&mut redis)
        .await;

    let res = http::Response::builder()
        .status(204)
        .body(toxi_core::types::Body::from(bytes::Bytes::new()))
        .map_err(internal)?;
    Ok(Response::new(res))
}

/// `GET /api/me`: the same cache-aside on the users table, longer TTL.
pub async fn me(UserId(id): UserId, State(prod): State<Arc<Prod>>) -> Result<Response> {
    if let Some(body) = prod.users.get(id) {
        return cached_json(body, true);
    }

    let key = format!("user:{}", id);
    let mut redis = prod.conn();
    let l2: Option<Vec<u8>> = redis::cmd("GET")
        .arg(&key)
        .query_async(&mut redis)
        .await
        .unwrap_or(None);
    if let Some(bytes) = l2 {
        let body: Arc<[u8]> = bytes.into();
        prod.users.put(id, Arc::clone(&body), USER_TTL);
        return cached_json(body, true);
    }

    let pool = crate::db::pool(&prod.pool).await?;
    let conn = pool.get().await.ok_or_else(|| internal("no pool"))?;
    let row = conn.client.query_opt(&conn.user, &[&id]).await;
    pool.put(conn);
    let row = row.map_err(internal)?;
    let Some(row) = row else {
        return Err(Error::NotFound("no such user".into()));
    };

    let body = serde_json::to_vec(&User {
        id: row.get(0),
        name: row.get(1),
        email: row.get(2),
        plan: row.get(3),
    })
    .map_err(internal)?;

    let body: Arc<[u8]> = body.into();
    prod.users.put(id, Arc::clone(&body), USER_TTL);
    let _: std::result::Result<(), _> = redis::cmd("SET")
        .arg(&key)
        .arg(&*body)
        .arg("PX")
        .arg(USER_TTL.as_millis() as u64)
        .query_async(&mut redis)
        .await;

    cached_json(body, false)
}
