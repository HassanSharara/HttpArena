use std::{io, path::Path};

use atoi::FromRadix10SignedChecked;
use ntex::http::{self, HttpMessage, HttpService, HttpServiceConfig};
use ntex::server::LoadBalancing;
use ntex::time::Seconds;
use ntex::tls::server::{TlsServerAcceptor, TlsServerConfig};
use ntex::tls::{ALPN_HTTP1, Rustls, x509::Identity};
use ntex::util::Bytes;
use ntex::web::{self, App, HttpResponse, middleware};
use serde::{Deserialize, Serialize};
use serde_json::Value;

mod db;
mod fortunes;
mod parse;
mod spec;

const MAX_BODY: usize = 64 * 1024 * 1024;

/// Integer response body. At most 20 bytes, which `Bytes` stores inline, so
/// there is no allocation and no `fmt` machinery.
fn int_body(n: impl itoa::Integer) -> Bytes {
    Bytes::copy_from_slice(itoa::Buffer::new().format(n).as_bytes())
}

#[derive(Deserialize)]
struct Rating {
    score: i64,
    count: i64,
}

#[derive(Deserialize)]
struct DatasetItem {
    id: i64,
    name: String,
    category: String,
    price: i64,
    quantity: i64,
    active: bool,
    tags: Vec<String>,
    rating: Rating,
}

#[derive(Serialize)]
struct OutRating {
    score: i64,
    count: i64,
}

// Field order is the wire order: id..rating then the computed total.
#[derive(Serialize)]
struct OutItem<'a> {
    id: i64,
    name: &'a str,
    category: &'a str,
    price: i64,
    quantity: i64,
    active: bool,
    tags: &'a [String],
    rating: OutRating,
    total: i64,
}

#[derive(Serialize)]
struct OutList<'a> {
    items: Vec<OutItem<'a>>,
    count: usize,
}

fn load_dataset() -> Vec<DatasetItem> {
    let path = std::env::var("DATASET_PATH").unwrap_or_else(|_| "/data/dataset.json".to_string());
    match std::fs::read_to_string(path) {
        Ok(text) => serde_json::from_str(&text).unwrap_or_default(),
        Err(_) => Vec::new(),
    }
}

async fn delay(path: web::types::Path<u64>) -> HttpResponse {
    let ms = path.into_inner();
    if ms > 0 {
        // The precise timer wheel fires within 1 ms of the deadline, the
        // default wheel works in 16 ms steps.
        ntex::time::sleep_precise(std::time::Duration::from_millis(ms)).await;
    }
    HttpResponse::Ok()
        .content_type("text/plain")
        .body(int_body(ms))
}

#[derive(Deserialize)]
struct BaselineQuery {
    a: Option<i64>,
    b: Option<i64>,
}

impl BaselineQuery {
    fn sum(&self) -> i64 {
        self.a.unwrap_or(0) + self.b.unwrap_or(0)
    }
}

async fn baseline11_get(query: web::types::Query<BaselineQuery>) -> HttpResponse {
    HttpResponse::Ok()
        .content_type("text/plain")
        .body(int_body(query.sum()))
}

async fn baseline11_post(query: web::types::Query<BaselineQuery>, body: Bytes) -> HttpResponse {
    let mut total = query.sum();
    let text = body.trim_ascii();
    // The body counts only if all of it is an integer. An empty body or a lone
    // sign parses as 0, which is the same as ignoring it.
    if let (Some(n), used) = i64::from_radix_10_signed_checked(text)
        && used == text.len()
    {
        total += n;
    }
    HttpResponse::Ok()
        .content_type("text/plain")
        .body(int_body(total))
}

fn build_json(dataset: &[DatasetItem], count: usize, m: i64) -> OutList<'_> {
    let n = count.min(dataset.len());
    let items = dataset[..n]
        .iter()
        .map(|d| OutItem {
            id: d.id,
            name: &d.name,
            category: &d.category,
            price: d.price,
            quantity: d.quantity,
            active: d.active,
            tags: &d.tags,
            rating: OutRating {
                score: d.rating.score,
                count: d.rating.count,
            },
            total: d.price * d.quantity * m,
        })
        .collect();
    OutList { items, count: n }
}

#[derive(Deserialize)]
struct JsonQuery {
    m: Option<i64>,
}

async fn json_items(
    query: web::types::Query<JsonQuery>,
    path: web::types::Path<usize>,
    dataset: &[DatasetItem],
) -> HttpResponse {
    HttpResponse::Ok()
        .header("Vary", "Accept-Encoding")
        .json(&build_json(
            dataset,
            path.into_inner(),
            query.m.unwrap_or(1),
        ))
}

#[derive(Deserialize)]
struct JsonPostQuery {
    k: usize,
}

fn reorder_arrays(value: &mut Value, k: usize) {
    match value {
        Value::Array(items) => {
            let len = items.len();
            if len > 1 {
                // Reversing both parts gives the same order as reversing
                // the whole array and then rotating it right by k.
                let (left, right) = items.split_at_mut(k % len);
                left.reverse();
                right.reverse();
            }
            for item in items {
                reorder_arrays(item, k);
            }
        }
        Value::Object(fields) => {
            for field in fields.values_mut() {
                reorder_arrays(field, k);
            }
        }
        // serde_json reads the integer -0 as -0.0. Whole numbers in this
        // profile must round-trip as integers.
        Value::Number(n) if n.is_f64() && n.as_f64() == Some(0.0) => *n = 0.into(),
        _ => {}
    }
}

async fn json_round_trip(
    req: web::HttpRequest,
    query: web::types::Query<JsonPostQuery>,
    body: Bytes,
) -> HttpResponse {
    if !req.content_type().eq_ignore_ascii_case("application/json") {
        return HttpResponse::UnsupportedMediaType().build();
    }
    // Keep the Json extractor's 32 KiB default for /parse.
    if body.len() > 1024 * 1024 {
        return HttpResponse::PayloadTooLarge().build();
    }
    let Ok(mut doc) = serde_json::from_slice::<Value>(&body) else {
        return HttpResponse::BadRequest().build();
    };
    if query.k > 999_999_999 || !(doc.is_object() || doc.is_array()) {
        return HttpResponse::BadRequest().build();
    }
    reorder_arrays(&mut doc, query.k);
    HttpResponse::Ok().json(&doc)
}

// Echo: ntex has already collected the body (chunked or not) into Bytes, so
// the response is that buffer unchanged.
async fn echo_body(body: Bytes) -> HttpResponse {
    HttpResponse::Ok()
        .content_type("application/octet-stream")
        .body(body)
}

async fn pipeline() -> HttpResponse {
    HttpResponse::Ok().content_type("text/plain").body("ok")
}

fn routes(
    cfg: &mut web::ServiceConfig<()>,
    dataset: &'static [DatasetItem],
    static_dir: &'static Path,
    compress: bool,
) {
    // json-comp on 8080 requires built-in compression; json-tls on 8081 does not.
    let json = web::resource("/json/{count}");
    let handler = web::get().to(async move |query, path| json_items(query, path, dataset).await);
    if compress {
        cfg.service(
            json.middleware(middleware::Compress::default())
                .route(handler),
        );
    } else {
        cfg.service(json.route(handler));
    }
    cfg.service(
        web::resource("/baseline11")
            .route(web::get().to(baseline11_get))
            .route(web::post().to(baseline11_post)),
    )
    .service(web::resource("/pipeline").route(web::get().to(pipeline)))
    .service(web::resource("/json").route(web::post().to(json_round_trip)))
    .service(web::resource("/async-db").route(web::get().to(db::async_db)))
    .service(web::resource("/fortunes").route(web::get().to(fortunes::fortunes)))
    .service(
        ntex_files::Files::new("/static", static_dir)
            .try_compressed()
            .disable_content_disposition(),
    )
    .service(web::resource("/delay/{ms}").route(web::get().to(delay)))
    .service(web::resource("/echo").route(web::post().to(echo_body)));
    spec::routes(cfg);
    parse::routes(cfg);
}

fn app_config() -> web::WebAppConfig {
    web::WebAppConfig::new().set_value(web::types::PayloadConfig::new(MAX_BODY))
}

// The connection profiles leave a connection idle for up to 4 s before its
// first request and between requests. ntex closes a connection without a
// request after 1 s by default (408), which drops connections there.
// CON-1M-TLS keeps up to 4096 handshakes in flight; under that load the
// default 5 s handshake deadline is tight.
fn server_cfg() -> ntex::SharedCfg {
    ntex::SharedCfg::new("httparena")
        .add(
            HttpServiceConfig::new()
                .set_client_timeout(Seconds(10))
                .set_keepalive(Seconds(35)),
        )
        .add(ntex::tls::TlsConfig::new().set_handshake_timeout(Seconds(10)))
        .into()
}

fn tls_acceptor(cert: &[u8], key: &[u8], alpn: &[&str]) -> io::Result<TlsServerAcceptor<Rustls>> {
    let identity = Identity::from_pem(cert, key).map_err(io::Error::other)?;
    TlsServerAcceptor::new(&TlsServerConfig::new(identity).alpn(alpn), Rustls)
}

#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

#[ntex::main]
async fn main() -> std::io::Result<()> {
    // Leaked once at startup so handlers borrow the items instead of cloning
    // every string into each response.
    let dataset: &'static [DatasetItem] = Box::leak(load_dataset().into_boxed_slice());
    let static_dir: &'static Path = Path::new("/data/static");

    // ntex starts one worker per CPU the process may use; the count is taken
    // here, before any worker starts, so it does not depend on worker affinity.
    db::set_workers(std::thread::available_parallelism().map_or(1, |n| n.get()));

    let app = async move |_: &(), compress: bool| {
        db::init();
        App::new()
            .with_config(app_config())
            .configure(move |cfg| routes(cfg, dataset, static_dir, compress))
    };

    // Each worker accepts connections on its own `SO_REUSEPORT` listener, the
    // kernel spreads new connections between them; no accept thread. The
    // backlog applies to every listener, CON-1M opens 31,250 connections at
    // once per load generator process.
    let mut server = ntex::server::build()
        .backlog(4096)
        .load_balancing(LoadBalancing::Reuseport)
        .bind("http", "0.0.0.0:8080", server_cfg(), async move |st| {
            HttpService::new(app(st, true).await)
        })?;

    // The harness mounts /certs only for the TLS profiles, so a missing pair
    // leaves the TLS listener down rather than aborting startup.
    let cert = Path::new("/certs/server.crt");
    let key = Path::new("/certs/server.key");
    if cert.exists() && key.exists() {
        // json-tls and static-tls on 8081 are exclusively HTTP/1.1.
        let tls = tls_acceptor(&std::fs::read(cert)?, &std::fs::read(key)?, &[ALPN_HTTP1])?;
        server = server.bind("tls-h1", "0.0.0.0:8081", server_cfg(), async move |st| {
            http::over_tls(tls.clone(), HttpService::new(app(st, false).await))
        })?;
    }

    server.run().await
}

#[cfg(test)]
mod tests {
    use super::*;
    use ntex::http::{StatusCode, header};
    use ntex::web::test::{self, TestRequest};
    use std::io::{Read, Write};

    fn static_dir() -> &'static Path {
        Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/../../data/static"))
    }

    /// STATEMENT: `GET /baseline11` sums the `a` and `b` query parameters and
    /// ignores a body, `POST /baseline11` also adds the body when all of it,
    /// after trimming, is an integer.
    ///
    /// HOW:
    /// - GET `?a=13&b=42` with body `20` and confirm `55`; GET with no query
    ///   and confirm `0`.
    /// - POST `?a=13&b=42` with body `20` and confirm `75`; POST
    ///   percent-encoded `a` and `b` plus another numeric parameter `c=7` with
    ///   body ` 20 ` and confirm `75`; POST the non-numeric body `x` and the
    ///   body `20x` with trailing non-digits and confirm `55` for both; POST
    ///   with no query or body and confirm `0`.
    /// - Every response is `200 OK`.
    #[ntex::test]
    async fn baseline_query_and_body() {
        let app =
            test::init_service(App::new().configure(|cfg| routes(cfg, &[], static_dir(), true)))
                .await;

        for (request, uri, body, expected) in [
            (TestRequest::get(), "/baseline11?a=13&b=42", "20", "55"),
            (TestRequest::get(), "/baseline11", "", "0"),
            (TestRequest::post(), "/baseline11?a=13&b=42", "20", "75"),
            (
                TestRequest::post(),
                "/baseline11?a=%31%33&b=%2B42&c=7",
                " 20 ",
                "75",
            ),
            (TestRequest::post(), "/baseline11?a=13&b=42", "x", "55"),
            (TestRequest::post(), "/baseline11?a=13&b=42", "20x", "55"),
            (TestRequest::post(), "/baseline11", "", "0"),
        ] {
            let response = app
                .call(request.uri(uri).payload(body).to_request())
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK, "{uri} {body:?}");
            assert_eq!(test::read_body(response).await, expected, "{uri} {body:?}");
        }
    }

    /// STATEMENT: A connection may stay idle for 4 s before its first request.
    ///
    /// HOW:
    /// - Start a server with `server_cfg()` and open a plain TCP connection.
    /// - Wait 4 s, send `GET /baseline11?a=1&b=2`, and confirm `200 OK` with
    ///   body `3` instead of `408 Request Timeout`.
    #[ntex::test]
    async fn first_request_after_four_idle_seconds() {
        let server = test::server_with(test::config().server_cfg(server_cfg()), async |_| {
            App::new().configure(|cfg| routes(cfg, &[], static_dir(), true))
        });

        let mut stream = std::net::TcpStream::connect(server.addr()).unwrap();
        stream
            .set_read_timeout(Some(std::time::Duration::from_secs(5)))
            .unwrap();
        ntex::time::sleep(Seconds(4)).await;
        stream
            .write_all(b"GET /baseline11?a=1&b=2 HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .unwrap();
        let mut buf = [0; 256];
        let n = stream.read(&mut buf).unwrap();
        let response = String::from_utf8_lossy(&buf[..n]);
        assert!(response.starts_with("HTTP/1.1 200 OK"), "{response}");
        assert!(response.ends_with("\r\n\r\n3"), "{response}");
    }

    /// STATEMENT: A TLS handshake that starts 6 s after connect still completes.
    ///
    /// HOW:
    /// - Start a TLS server with `server_cfg()` and open a plain TCP connection.
    /// - Wait 6 s (past ntex's 5 s default deadline), then handshake with
    ///   rustls and send `GET /baseline11?a=1&b=2`.
    /// - Confirm the server returns `200 OK` with body `3`.
    #[ntex::test]
    async fn tls_handshake_after_six_idle_seconds() {
        let rcgen::CertifiedKey { cert, signing_key } =
            rcgen::generate_simple_self_signed(vec!["localhost".into()]).unwrap();
        let tls = tls_acceptor(
            cert.pem().as_bytes(),
            signing_key.serialize_pem().as_bytes(),
            &[ALPN_HTTP1],
        )
        .unwrap();
        let mut roots = rustls::RootCertStore::empty();
        roots.add(cert.der().clone()).unwrap();
        #[allow(deprecated)]
        let provider = std::sync::Arc::new(rustls::crypto::ring::default_provider());
        let client_tls = rustls::ClientConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_root_certificates(roots)
            .with_no_client_auth();
        let server = test::server_with(
            test::config().tls(tls).server_cfg(server_cfg()),
            async |_| App::new().configure(|cfg| routes(cfg, &[], static_dir(), false)),
        );

        let tcp = std::net::TcpStream::connect(server.addr()).unwrap();
        tcp.set_read_timeout(Some(std::time::Duration::from_secs(5)))
            .unwrap();
        ntex::time::sleep(Seconds(6)).await;
        let conn = rustls::ClientConnection::new(
            std::sync::Arc::new(client_tls),
            "localhost".try_into().unwrap(),
        )
        .unwrap();
        let mut stream = rustls::StreamOwned::new(conn, tcp);
        stream
            .write_all(b"GET /baseline11?a=1&b=2 HTTP/1.1\r\nHost: localhost\r\n\r\n")
            .unwrap();
        let mut buf = [0; 256];
        let n = stream.read(&mut buf).unwrap();
        let response = String::from_utf8_lossy(&buf[..n]);
        assert!(response.starts_with("HTTP/1.1 200 OK"), "{response}");
        assert!(response.ends_with("\r\n\r\n3"), "{response}");
    }

    fn test_dataset() -> &'static [DatasetItem] {
        Box::leak(
            (1..=50)
                .map(|id| DatasetItem {
                    id,
                    name: format!("Item {id}"),
                    category: "test".into(),
                    price: id * 3,
                    quantity: 2,
                    active: true,
                    tags: vec!["tag".into()],
                    rating: Rating { score: 4, count: 7 },
                })
                .collect::<Vec<_>>()
                .into_boxed_slice(),
        )
    }

    /// STATEMENT: `POST /json` reverses every array and rotates it right by `k`
    /// modulo its length, preserving the types and values of its elements.
    ///
    /// HOW:
    /// - POST a root array with `k=5`, including an empty array and a four-item
    ///   array inside a singleton array in an object.
    /// - Check both permutations, integer `-0`, a large integer and a fraction.
    #[ntex::test]
    async fn json_post_nested_arrays() {
        let app = test::init_service(
            App::new()
                .with_config(app_config())
                .configure(|cfg| routes(cfg, &[], static_dir(), true)),
        )
        .await;
        let request = TestRequest::post()
            .uri("/json?k=5")
            .header(header::CONTENT_TYPE, "application/json")
            .payload(r#"[{"a":[[-0,0.30000000000000004,9007199254740991,"x"]],"b":[]},true,null]"#);
        let response = app.call(request.to_request()).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            response.headers().get(header::CONTENT_TYPE).unwrap(),
            "application/json"
        );
        let doc: Value = serde_json::from_slice(&test::read_body(response).await).unwrap();
        assert_eq!(
            doc,
            serde_json::json!([
                true, {"a": [[0, "x", 9_007_199_254_740_991_i64, 0.30000000000000004]], "b": []}, null
            ])
        );
    }

    /// STATEMENT: `POST /json` accepts a 1 MiB document without raising the
    /// `Json` extractor limit on `/parse`, and rejects malformed JSON.
    ///
    /// HOW:
    /// - POST the same 1 MiB array to both endpoints and check `200` and `413`.
    /// - Add one byte of whitespace and check `413` on `/json`; check `400`
    ///   for a truncated object.
    #[ntex::test]
    async fn json_post_body_limits() {
        let app = test::init_service(
            App::new()
                .with_config(app_config())
                .configure(|cfg| routes(cfg, &[], static_dir(), true)),
        )
        .await;
        let body = Bytes::from(format!(r#"["{}"] "#, "x".repeat(1024 * 1024 - 4)));
        let limit = body.slice(..1024 * 1024);
        for (uri, payload, status) in [
            ("/json?k=0", limit.clone(), StatusCode::OK),
            ("/parse", limit, StatusCode::PAYLOAD_TOO_LARGE),
            ("/json?k=0", body, StatusCode::PAYLOAD_TOO_LARGE),
            (
                "/json?k=1",
                Bytes::from_static(b"{"),
                StatusCode::BAD_REQUEST,
            ),
        ] {
            let request = TestRequest::post()
                .uri(uri)
                .header(header::CONTENT_TYPE, "application/json")
                .payload(payload);
            let response = app.call(request.to_request()).await.unwrap();
            assert_eq!(response.status(), status, "{uri}");
        }
    }

    /// STATEMENT: `/json/{count}` returns the first `count` items with
    /// `total = price * quantity * m`, a missing `m` counts as 1, and the body is gzipped only
    /// when gzip is accepted.
    ///
    /// HOW:
    /// - Start a test server with the routes built as on 8080 (compression on) and a
    ///   50-item dataset.
    /// - Request counts 25, 40, 50 and 60 with `m` 4, 8, 6 and 1, and count 5 with no `m`,
    ///   each with an `Accept-Encoding` that accepts or refuses gzip.
    /// - Confirm `Content-Encoding: gzip` only where gzip is accepted, decode the body, and
    ///   check `count` (capped at 50) and every item, including `total`.
    #[ntex::test]
    async fn json_serialization_and_compression() {
        let dataset = test_dataset();
        let server = test::server_with(
            test::config().server_cfg(ntex::SharedCfg::default()),
            async move |_| {
                App::new()
                    .with_config(app_config())
                    .configure(|cfg| routes(cfg, dataset, static_dir(), true))
            },
        );

        for (count, query, multiplier, accept, compressed) in [
            (25, "?m=4", 4, "gzip, br", true),
            (40, "?m=8", 8, "identity", false),
            (50, "?m=6", 6, "gzip;q=0", false),
            (60, "?m=1", 1, "gzip", true),
            (5, "", 1, "identity", false),
        ] {
            let response = server
                .get(format!("/json/{count}{query}"))
                .header("Accept-Encoding", accept)
                .no_decompress()
                .send()
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK);
            assert_eq!(
                response
                    .headers()
                    .get("Content-Encoding")
                    .map(|v| v.as_bytes()),
                compressed.then_some(b"gzip".as_slice())
            );
            let bytes = response.body().await.unwrap();
            let bytes = if compressed {
                let mut decoded = Vec::new();
                flate2::read::GzDecoder::new(bytes.as_ref())
                    .read_to_end(&mut decoded)
                    .unwrap();
                decoded
            } else {
                bytes.to_vec()
            };
            let body: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
            assert_eq!(body["count"], count.min(50));
            let items = body["items"].as_array().unwrap();
            assert_eq!(items.len(), count.min(50) as usize);
            for (index, item) in items.iter().enumerate() {
                let id = index + 1;
                assert_eq!(
                    item,
                    &serde_json::json!({
                        "id": id, "name": format!("Item {id}"), "category": "test",
                        "price": id * 3, "quantity": 2, "active": true,
                        "tags": ["tag"], "rating": {"score": 4, "count": 7},
                        "total": id * 6 * multiplier
                    })
                );
            }
        }
        server.stop().await;
    }

    /// STATEMENT: The TLS app serves echo, delay and uncompressed JSON over HTTP/1.1.
    ///
    /// HOW:
    /// - Start a TLS test server with the routes built as on 8081 (no compression).
    /// - Echo 10 KiB and 20 MiB bodies with `Accept-Encoding: gzip`; confirm HTTP/1.1,
    ///   no `Content-Encoding` and the same body.
    /// - Request `/json/50` (above the 1 KiB compression floor) with
    ///   `Accept-Encoding: gzip`; confirm no `Content-Encoding`.
    /// - Request `/delay/40` and confirm it takes at least 40 ms.
    #[ntex::test]
    async fn native_tls_echo_and_delay() {
        let rcgen::CertifiedKey { cert, signing_key } =
            rcgen::generate_simple_self_signed(vec!["localhost".into()]).unwrap();
        let tls = tls_acceptor(
            cert.pem().as_bytes(),
            signing_key.serialize_pem().as_bytes(),
            &[ALPN_HTTP1],
        )
        .unwrap();
        let client_tls = ntex::tls::client::TlsClientConfig::new()
            .roots([ntex::tls::x509::Certificate::from_der(cert.der().to_vec()).unwrap()]);
        let client = ntex::client::Client::builder()
            .tls(client_tls, ntex::tls::client::Rustls)
            .unwrap()
            .build(ntex::SharedCfg::default());
        let server = test::server_with(
            test::config()
                .tls(tls)
                .server_cfg(ntex::SharedCfg::default()),
            async |_| {
                App::new()
                    .with_config(app_config())
                    .configure(|cfg| routes(cfg, test_dataset(), static_dir(), false))
            },
        );

        let response = client
            .get(server.url("/json/50"))
            .header("Accept-Encoding", "gzip")
            .no_decompress()
            .send()
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert!(!response.headers().contains_key("Content-Encoding"));

        for size in [10 * 1024, 20 * 1024 * 1024] {
            let payload = Bytes::from(vec![b'x'; size]);
            let response = client
                .post(server.url("/echo"))
                .header("Accept-Encoding", "gzip")
                .send_body(payload.clone())
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK);
            assert_eq!(response.version(), ntex::http::Version::HTTP_11);
            assert!(!response.headers().contains_key("Content-Encoding"));
            assert_eq!(response.body().limit(MAX_BODY).await.unwrap(), payload);
        }

        let start = std::time::Instant::now();
        let response = client.get(server.url("/delay/40")).send().await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(response.body().await.unwrap(), "40");
        assert!(start.elapsed() >= std::time::Duration::from_millis(40));
        server.stop().await;
    }

    /// STATEMENT: `/pipeline` answers with a plain-text `ok`.
    ///
    /// HOW:
    /// - Call `/pipeline` on the test service.
    /// - Confirm `200 OK`, `text/plain` and the body `ok`.
    #[ntex::test]
    async fn pipeline_returns_ok() {
        let app =
            test::init_service(App::new().configure(|cfg| routes(cfg, &[], static_dir(), true)))
                .await;

        let response = app
            .call(TestRequest::get().uri("/pipeline").to_request())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            response.headers().get(header::CONTENT_TYPE).unwrap(),
            "text/plain"
        );
        assert_eq!(test::read_body(response).await, "ok");
    }

    /// STATEMENT: `/static/{name}` serves the best precompressed sibling with
    /// the original Content-Type, and falls back to the identity file.
    ///
    /// HOW:
    /// - Request `app.js`, `reset.css` and `hero.webp` with `br`, `gzip`
    ///   and no `Accept-Encoding`.
    /// - Confirm Content-Type follows the original name, Content-Encoding
    ///   names the sibling sent, `Vary` is set, and the body equals the
    ///   matching file on disk (`hero.webp` has no siblings, so it is always
    ///   sent unencoded).
    #[ntex::test]
    async fn static_files_select_precompressed_siblings() {
        let app =
            test::init_service(App::new().configure(|cfg| routes(cfg, &[], static_dir(), true)))
                .await;

        for (name, accept, encoding, suffix, content_type) in [
            ("app.js", "gzip, br", Some("br"), ".br", "javascript"),
            (
                "app.js",
                "br;q=0.1, gzip",
                Some("gzip"),
                ".gz",
                "javascript",
            ),
            ("reset.css", "", None, "", "text/css"),
            ("reset.css", "br;q=0, gzip;q=0", None, "", "text/css"),
            ("hero.webp", "br, gzip", None, "", "image/webp"),
        ] {
            let response = app
                .call(
                    TestRequest::get()
                        .uri(&format!("/static/{name}"))
                        .header(header::ACCEPT_ENCODING, accept)
                        .to_request(),
                )
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK, "{name} {accept}");
            let headers = response.headers();
            let ctype = headers.get(header::CONTENT_TYPE).unwrap().to_str().unwrap();
            assert!(ctype.contains(content_type), "{name}: {ctype}");
            assert_eq!(
                headers
                    .get(header::CONTENT_ENCODING)
                    .map(|v| v.to_str().unwrap()),
                encoding,
                "{name} {accept}"
            );
            assert_eq!(headers.get(header::VARY).unwrap(), "accept-encoding");
            assert!(!headers.contains_key(header::CONTENT_DISPOSITION));
            let expected = std::fs::read(static_dir().join(format!("{name}{suffix}"))).unwrap();
            assert_eq!(test::read_body(response).await, expected);
        }
    }

    /// STATEMENT: `/static/{name}` rejects missing files, directories and
    /// names that could escape the static directory.
    ///
    /// HOW:
    /// - Request a missing file, the parent directory, a dot file, encoded
    ///   traversal and encoded separators.
    /// - Confirm the missing file is `404 Not Found` and every other request
    ///   is a client error.
    #[ntex::test]
    async fn static_files_reject_missing_and_traversal() {
        let app =
            test::init_service(App::new().configure(|cfg| routes(cfg, &[], static_dir(), true)))
                .await;

        for uri in [
            "/static/nonexistent.txt",
            "/static/..",
            "/static/.hidden",
            "/static/..%2Fdataset.json",
            "/static/..%2F..%2Fframeworks%2Fntex%2FCargo.toml",
            "/static/..%5C..%5Cframeworks%5Cntex%5CCargo.toml",
        ] {
            let response = app
                .call(TestRequest::get().uri(uri).to_request())
                .await
                .unwrap();
            if uri == "/static/nonexistent.txt" {
                assert_eq!(response.status(), StatusCode::NOT_FOUND, "{uri}");
            } else {
                assert!(response.status().is_client_error(), "{uri}");
            }
        }
    }
}
