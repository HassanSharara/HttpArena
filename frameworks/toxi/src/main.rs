//! Toxi entry for HTTP Arena.
//!
//! One router on every port: 8080 h1 (and ws, h2c gRPC), 8081 h1 over TLS,
//! 8082 h2c, 8443 h2 over TLS plus h3 on udp. The dataset loads once at
//! startup from `DATASET_PATH`.

use std::sync::Arc;
use toxi_core::*;

mod db;
mod fortunes;
mod prod;

pub mod benchmark {
    include!(concat!(env!("OUT_DIR"), "/benchmark.rs"));
}

#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

#[derive(serde::Deserialize, Clone)]
struct Item {
    id: i64,
    name: String,
    category: String,
    price: i64,
    quantity: i64,
    active: bool,
    tags: Vec<String>,
    rating: serde_json::Value,
}

/// One row, borrowed from the dataset. Fields are in the order the wire
/// format already had.
#[derive(serde::Serialize)]
struct OutItem<'a> {
    active: bool,
    category: &'a str,
    id: i64,
    name: &'a str,
    price: i64,
    quantity: i64,
    rating: &'a serde_json::Value,
    tags: &'a [String],
    total: i64,
}

#[derive(serde::Serialize)]
struct OutList<'a> {
    count: usize,
    items: Vec<OutItem<'a>>,
}

#[derive(serde::Deserialize)]
struct CountPath {
    count: usize,
}

#[derive(serde::Deserialize)]
struct SumQuery {
    a: Option<i64>,
    b: Option<i64>,
}

#[derive(serde::Deserialize)]
struct DelayPath {
    ms: u64,
}

#[derive(serde::Deserialize)]
struct Multiplier {
    #[serde(default = "default_m")]
    m: i64,
}

fn default_m() -> i64 {
    1
}

fn plain(text: String) -> Result<Response> {
    Ok(Response::text(text))
}

async fn baseline_get(Query(q): Query<SumQuery>) -> Result<Response> {
    plain((q.a.unwrap_or(0) + q.b.unwrap_or(0)).to_string())
}

async fn baseline_post(
    Query(q): Query<SumQuery>,
    RawBody(body): RawBody<Vec<u8>>,
) -> Result<Response> {
    // Mirrors the reference entries: the body carries a JSON integer.
    let n: i64 = serde_json::from_slice(&body).unwrap_or(0);
    plain((q.a.unwrap_or(0) + q.b.unwrap_or(0) + n).to_string())
}

async fn pipeline(_req: Request) -> Result<Response> {
    plain("ok".to_string())
}

async fn delay(Path(ms): Path<DelayPath>) -> Result<Response> {
    if ms.ms > 0 {
        tokio::time::sleep(std::time::Duration::from_millis(ms.ms)).await;
    }
    plain(ms.ms.to_string())
}

async fn echo_bytes(RawBody(body): RawBody<Vec<u8>>) -> Result<Response> {
    let res = http::Response::builder()
        .header(http::header::CONTENT_TYPE, "application/octet-stream")
        .body(
            toxi_core::types::Body::from(bytes::Bytes::from(body)),
        )
        .map_err(|e| Error::InternalServerError(e.to_string()))?;
    Ok(Response::new(res))
}

use toxi_core::extract::FromRequest;

async fn json_dataset(
    Path(path): Path<CountPath>,
    Query(m): Query<Multiplier>,
    State(items): State<Arc<Vec<Item>>>,
) -> Result<Response> {
    let n = path.count.min(items.len());
    let entries: Vec<OutItem> = items[..n]
        .iter()
        .map(|item| OutItem {
            active: item.active,
            category: &item.category,
            id: item.id,
            name: &item.name,
            price: item.price,
            quantity: item.quantity,
            rating: &item.rating,
            tags: &item.tags,
            total: item.price * item.quantity * m.m,
        })
        .collect();
    let body = serde_json::to_vec(&OutList { count: n, items: entries })
        .map_err(|e| Error::InternalServerError(e.to_string()))?;

    bytes_response(body, None)
}

/// Build a JSON response directly from serialized bytes, skipping the
/// serialize-parse-serialize round trip through `serde_json::Value`.
fn bytes_response(body: Vec<u8>, encoding: Option<&str>) -> Result<Response> {
    let mut res = http::Response::builder()
        .header(http::header::CONTENT_TYPE, "application/json")
        .body(
            toxi_core::types::Body::from(bytes::Bytes::from(body)),
        )
        .map_err(|e| Error::InternalServerError(e.to_string()))?;
    if let Some(enc) = encoding {
        res.headers_mut().insert(
            http::header::CONTENT_ENCODING,
            enc.parse()
                .map_err(|e| Error::InternalServerError(format!("{e}")))?,
        );
    }
    Ok(Response::new(res))
}

/// `/ws`: echo every frame back, which is what the echo-ws profile measures.
/// Toxi hands over its own socket here, so a pipelined client gets the
/// whole batch answered on one wakeup.
async fn ws_echo(ws: WebSocketUpgrade) -> Result<Response> {
    Ok(ws.on_upgrade_socket(|mut socket, _extensions| async move {
        while let Some(Ok(message)) = socket.recv().await {
            if message.is_close() {
                break;
            }
            if (message.is_text() || message.is_binary()) && socket.send(message).await.is_err() {
                break;
            }
        }
        // A close can arrive on top of a reply still queued.
        let _ = socket.flush().await;
    }))
}

#[derive(serde::Deserialize)]
struct RotateQuery {
    k: usize,
}

/// Content-Type, lowercased, without its parameters.
struct Mime(String);

impl FromRequest for Mime {
    async fn from_request(req: &mut toxi_core::ToxiRequest) -> toxi_core::Result<Self> {
        Ok(Self(
            req.headers()
                .get(http::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .map(|v| v.split(';').next().unwrap_or("").trim().to_ascii_lowercase())
                .unwrap_or_default(),
        ))
    }
}

/// Every array, at every depth, reversed and then rotated right by k.
/// Reversing the two parts either side of k % len does both in one pass.
fn reorder_arrays(value: &mut serde_json::Value, k: usize) {
    match value {
        serde_json::Value::Array(items) => {
            let len = items.len();
            if len > 1 {
                let (left, right) = items.split_at_mut(k % len);
                left.reverse();
                right.reverse();
            }
            for item in items {
                reorder_arrays(item, k);
            }
        }
        serde_json::Value::Object(fields) => {
            for field in fields.values_mut() {
                reorder_arrays(field, k);
            }
        }
        // -0 reads back as a float. It went in an integer, so it goes out one.
        serde_json::Value::Number(n) if n.is_f64() && n.as_f64() == Some(0.0) => *n = 0.into(),
        _ => {}
    }
}

fn status_only(code: u16) -> Result<Response> {
    let res = http::Response::builder()
        .status(code)
        .body(toxi_core::types::Body::from(bytes::Bytes::new()))
        .map_err(|e| Error::InternalServerError(e.to_string()))?;
    Ok(Response::new(res))
}

/// `POST /json?k=`: the document back with every array reversed and rotated.
/// The shape is not known ahead of time, so it goes through the dynamic type.
async fn json_rotate(
    Query(q): Query<RotateQuery>,
    Mime(mime): Mime,
    RawBody(body): RawBody<Vec<u8>>,
) -> Result<Response> {
    if mime != "application/json" {
        return status_only(415);
    }
    if body.len() > 1024 * 1024 {
        return status_only(413);
    }
    let Ok(mut doc) = serde_json::from_slice::<serde_json::Value>(&body) else {
        return status_only(400);
    };
    if q.k > 999_999_999 || !(doc.is_object() || doc.is_array()) {
        return status_only(400);
    }
    reorder_arrays(&mut doc, q.k);
    let out = serde_json::to_vec(&doc).map_err(|e| Error::InternalServerError(e.to_string()))?;
    bytes_response(out, None)
}

/// `/static/*`: the files the harness mounts at /data/static.
///
/// toxi-template's own `StaticFiles`, which keeps the bytes it has already
/// read and revalidates each one against its length and mtime, so the
/// rewrite the profile does partway through is still picked up on the next
/// request. `with_precompressed` sends the `.br` or `.gz` sibling the
/// harness ships beside each asset when the client takes that coding.
fn static_files() -> toxi_template::static_files::StaticFiles {
    let root = std::env::var("STATIC_DIR").unwrap_or_else(|_| "/data/static".to_string());
    toxi_template::static_files::StaticFiles::new(root, Some("/static".to_string()))
        .with_precompressed()
}

fn load_dataset() -> Vec<Item> {
    let path = std::env::var("DATASET_PATH").unwrap_or_else(|_| "/data/dataset.json".to_string());
    let data = std::fs::read_to_string(&path).expect("dataset readable");
    serde_json::from_str(&data).expect("dataset parses")
}

fn port(var: &str, fallback: u16) -> u16 {
    std::env::var(var).ok().and_then(|v| v.parse().ok()).unwrap_or(fallback)
}

fn addr(var: &str, fallback: u16) -> std::net::SocketAddr {
    std::net::SocketAddr::from(([0, 0, 0, 0], port(var, fallback)))
}

#[tokio::main]
async fn main() -> Result<()> {
    let items = Arc::new(load_dataset());
    let mut router = Router::new();
    router.with_state(items);
    // async-db and fortunes; the pools open on first use
    let pool = db::init();
    router.with_state(pool.clone());
    router.with_state(fortunes::Templates::load());
    router.get("/async-db", db::async_db);
    router.get("/fortunes", fortunes::fortunes);
    // production-stack, only with REDIS_URL set
    if let Some(p) = prod::init(pool).await {
        router.with_state(p);
        router.get("/public/baseline", baseline_get);
        router.get("/public/json/:count", json_dataset);
        router.get("/api/items/:id", prod::item_read);
        router.post("/api/items/:id", prod::item_write);
        router.get("/api/me", prod::me);
    }
    router.get("/baseline11", baseline_get);
    router.post("/baseline11", baseline_post);
    router.get("/pipeline", pipeline);
    router.get("/delay/:ms", delay);
    router.post("/echo", echo_bytes);
    router.post("/json", json_rotate);
    router.get("/ws", ws_echo);
    // same sum as /baseline11, the h2 and h3 profiles ask for it by this name
    router.get("/baseline2", baseline_get);
    router.get(
        "/static/*file",
        toxi_template::static_files::handler_for(static_files()),
    );
    router.post(
        "/benchmark.BenchmarkService/GetSum",
        grpc::unary(|req: benchmark::SumRequest| async move {
            Ok(benchmark::SumReply { result: req.a.wrapping_add(req.b) })
        }),
    );

    // json-comp: the framework's compression, on this route only
    let mut router = router.layer(toxi_middleware::CompressLayer::new().each_route());
    router.get("/json/:count", json_dataset);

    let cert = std::env::var("TLS_CERT").unwrap_or_else(|_| "/certs/server.crt".to_string());
    let key = std::env::var("TLS_KEY").unwrap_or_else(|_| "/certs/server.key".to_string());
    let has_tls = std::path::Path::new(&cert).exists() && std::path::Path::new(&key).exists();

    if has_tls {
        let tls = || toxi_core::tls::TlsConfig::new(cert.clone(), key.clone());

        // 8081: h1 only, static-tls checks this port does not offer h2
        let r = router.clone();
        let t = tls();
        tokio::spawn(async move {
            toxi_core::tls::SecureServer::new(r)
                .with_tls(t)
                .with_http_version(HttpVersion::Http1)
                .listen(addr("TLS_PORT", 8081))
                .await
        });

        // 8443 tcp: h2 through ALPN, which Auto turns on
        let r = router.clone();
        let t = tls();
        tokio::spawn(async move {
            toxi_core::tls::SecureServer::new(r)
                .with_tls(t)
                .with_http_version(HttpVersion::Auto)
                .listen(addr("H2_PORT", 8443))
                .await
        });

        // 8443 udp: h3
        let r = router.clone();
        let t = tls();
        tokio::spawn(async move {
            toxi_core::server::Http3Server::new(r)
                .listen_tls(addr("H2_PORT", 8443), &t)
                .await
        });
    }

    let r = router.clone();
    tokio::spawn(async move {
        Server::new(r)
            .with_http_version(HttpVersion::Auto)
            .listen(addr("H2C_PORT", 8082))
            .await
    });

    Server::new(router)
        .with_http_version(HttpVersion::Auto)
        .listen(addr("PORT", 8080))
        .await
}
