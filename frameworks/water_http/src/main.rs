pub mod db;
mod fortunes;
pub mod buffers;

use std::env;
use std::pin::Pin;
use std::rc::Rc;
use std::sync::OnceLock;
use water_http::{functions_builder, InitControllersRoot, RunServer, WaterController};
use water_http::http::HttpSenderTrait;
use water_http::server::ServerConfigurations;
use mimalloc::MiMalloc;
use serde::Serialize;
use serde_json::Value;
use sonic_rs::{Deserialize};
use water_http::http::status_code::HttpStatusCode;


#[global_allocator]
static GLOBAL: MiMalloc = MiMalloc;

InitControllersRoot! {
    name:ROOT,
    holder_type:MainType,
    shared_type:SharedType,
}

#[derive(Clone)]
pub struct ThreadSharedStruct {
    pub pg_connection: Option<Rc<db::DbConnectionPool>>,
}

pub type SharedType = Rc<ThreadSharedStruct>;

pub type MainType = u8;

pub fn run_server(){
    let cpu_nums = num_cpus::get();
    let mut conf = ServerConfigurations::bind_multi_ports(vec![8080, 8081]);
    conf.tls_ports  = vec![8081];
    conf.worker_threads_count = cpu_nums ;
    conf.listeners_count = 1;

    let cert_path = env::var("TLS_CERT").unwrap_or("/certs/server.crt".to_string());
    let key_path = env::var("TLS_KEY").unwrap_or("/certs/server.key".to_string());
    conf.set_tls_certificate(
        &cert_path,
        &key_path,
        None
    );

    conf.max_cached_buffers_count = 128;
    conf.enable_core_affinity();
    conf.default_read_buffer_size = 1024 * 4;
    conf.default_write_buffer_size = 1024 * 4;
    conf.default_body_buffer_size = 1024 * 4;
    conf.max_buffer_size_for_cache_reading_buffers = 1024 * 8;
    conf.max_buffer_size_for_cache_writing_buffers = 1024 * 16;
    conf.max_buffer_size_for_cache_body_buffers = 1024 * 4;
    conf.backlog = 8192;
    conf.set_nodelay(true);
    db::set_workers((cpu_nums * 2) - 2);
    // db::set_workers((conf.worker_threads_count * 2) - 2);
    RunServer!(
        conf,
        ROOT,
        EntryController,
        get_shared
    );
}

fn get_shared()->Pin<Box<dyn Future<Output=SharedType>>>{
    Box::pin(async{
        Rc::new(ThreadSharedStruct {
            pg_connection: db::worker_pool().await,
        })
    })
}

#[derive(Deserialize)]
pub struct Rating {
    score: i64,
    count: i64,
}
#[derive(Deserialize)]
pub struct DatasetItem {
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
pub struct RatingOut {
    score: i64,
    count: i64,
}
#[derive(Serialize)]
pub struct ProcessedItem<'a> {
    id: i64,
    name: &'a str,
    category: &'a str,
    price: i64,
    quantity: i64,
    active: bool,
    tags: &'a [String],
    rating: RatingOut,
    total: i64,
}

fn load_dataset() -> Vec<DatasetItem> {
    let path = env::var("DATASET_PATH").unwrap_or_else(|_| "/data/dataset.json".to_string());
    match std::fs::read_to_string(&path) {
        Ok(data) => serde_json::from_str(&data).unwrap_or_default(),
        Err(_) => Vec::new(),
    }
}

static DATASET: OnceLock<Vec<DatasetItem>> = OnceLock::new();

fn init_data(items: Vec<DatasetItem>) {
    DATASET.set(items).ok().expect("dataset already initialized");
}

pub fn get_data() -> &'static [DatasetItem] {
    DATASET.get().expect("dataset not initialized").as_slice()
}

fn main(){
    init_data(load_dataset());
    run_server();
}

/// Reads `a` and `b` in one pass over the query and returns their sum.
/// A missing or invalid value counts as 0.
#[inline]
fn sum_ab<'a>(pairs: impl Iterator<Item = (&'a str, &'a str)>) -> i64 {
    let (mut a, mut b) = (0i64, 0i64);
    for (key, value) in pairs {
        match key {
            "a" => a = value.parse().unwrap_or(0),
            "b" => b = value.parse().unwrap_or(0),
            _ => {}
        }
    }
    a.wrapping_add(b)
}


WaterController! {
    holder -> super::MainType,
    shared -> super::SharedType,
    name -> EntryController,
    functions -> {

        GET => baseline11 => bs11(cx) {
            let res = crate::sum_ab(cx.path_query_pairs());
            let mut sender = cx.sender();
            sender.set_header_ef("Content-Type","text/plain");
            let cl = crate::i64_len(res);
            sender.set_header_ef("Content-Length",cl);
            let r = unsafe {cx.get_write_buffer()};
            r.extend_from_slice(b"\r\n");
            res.put_into(r);
        }

        GET => baseline2 => bss2(context) {
            bs11(context).await
        }

        POST => json => js(context) {
            let mut k = 1usize;
            for (key, value) in context.path_query_pairs() {
                if key == "k" {
                    k = value.parse().unwrap_or(1);
                }
            }
            let body = match context.get_body_bytes_ef().await {
                Some(Ok(bytes)) => bytes,
                _ => {
                    _ = context.send_status_code_as_final_response(crate::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
                    return
                }
            };
            if body.len() > (1024 * 1024) {
                context.send_status_code_as_final_response(crate::HttpStatusCode::PAYLOAD_TOO_LARGE).await;
                return
            }
            let Ok(mut json_value) = serde_json::from_slice::<crate::Value>(body) else {
                _ = context.send_status_code_as_final_response(crate::HttpStatusCode::BAD_REQUEST).await;
                return
            };

            if k > 999_999_999 || !(json_value.is_object() || json_value.is_array()) {
                _ = context.send_status_code_as_final_response(crate::HttpStatusCode::BAD_REQUEST).await;
                return
            }
            crate::reorder_arrays(&mut json_value, k);
            let mut sender = context.sender();
            _ = sender.send_json(&json_value).await;
        }

        POST => baseline11 => bs11_post(context) async {
            let query_sum = crate::sum_ab(context.path_query_pairs());
            let body_bytes: &[u8] = match context.get_body_bytes_ef().await {
                Some(Ok(bytes)) => bytes,
                None => &[],
                Some(Err(_)) => {
                    _ = context.send_status_code_as_final_response(
                        http::status_code::HttpStatusCode::BAD_REQUEST).await;
                    return
                }
            };

            let body_value = std::str::from_utf8(body_bytes)
                .ok()
                .and_then(|s| s.parse::<i64>().ok())
                .unwrap_or(0);
            let res = query_sum.wrapping_add(body_value);
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            let cl = super::i64_len(res);
            sender.set_header_ef("Content-Length",cl);
            let wb = unsafe{context.get_write_buffer()};
            wb.extend_from_slice(b"\r\n");
            res.put_into(wb);
        }

        pipeline(context)async {
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            _ = sender.send_str("Ok").await;
        }

        POST => echo => echo_body(context)[super::echo_body]

        POST => parse => parse(context) {
            let _body =
            match context.get_body_full_bytes_encoded_or_original().await {
                Ok(Some(data))=>data,
                _=>{
                    _= context.send_status_code_as_final_response(
                        http::status_code::HttpStatusCode::BAD_REQUEST
                    ).await;
                    return
                }
            };
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","application/octet-stream");
            _=sender.send_data_as_final_response(
               http::ResponseData::Str("ok")
            ).await;
        }

        spec(context){
            let mut sender =context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            _= sender.send_str("Hello World").await;
        }

        HEAD => spec => spec_head(context){
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            _= sender.send_str("Hello World").await;
        }

        OPTIONS => spec => spec_options(context){
            let mut sender = context.sender();
            sender.set_header_ef("Allow","GET, HEAD, POST, OPTIONS");
            _= sender.send_data_as_final_response(http::ResponseData::Slice(&[])).await;
        }

        POST => spec => spec_post(context)[super::echo_body]

        GET => spec/headers => get_headers(context) [super::echo_headers]
        POST => spec/headers => gpost_headers(context) [super::echo_headers]

        GET => "async-db" => async_db(context){
            let (mut min, mut max, mut limit) = (None, None, None);
            for (key, value) in context.path_query_pairs() {
                match key {
                    "min" => min = value.parse().ok(),
                    "max" => max = value.parse().ok(),
                    "limit" => limit = value.parse().ok(),
                    _ => {}
                }
            }
            let (min, max, limit) = crate::db::price_range(min, max, limit);
            let shared = context.thread_shared_struct.clone().unwrap();
            let Some(pool) = shared.pg_connection.as_ref() else {
                _= context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
                return
            };
            let rows  =
            match crate::db::items_from(pool, min, max, limit).await {
                Some(data)=>{data}
                _=>{
                    _= context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
                    return
                }
            };
            let mut buffer = crate::buffers::DbItemsModels::with_capacity(rows.len());
            rows.iter().for_each(|r|{
                buffer.push(crate::db::item(r))
            });

            let db = crate::db::DbList{
                count:buffer.len(),
                items:buffer,
            };

            let mut json = crate::buffers::DbItemsBytes::new();
            if sonic_rs::to_writer(crate::fortunes::BytesMuteWriter(&mut *json), &db).is_err() {
                _= context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
                return
            }
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type", "application/json");
            _=sender.send_data_as_final_response(http::ResponseData::Slice(&json)).await;
        }

        fortunes(context){
            let shared = context.thread_shared_struct.clone().unwrap();
            let Some(pool) = shared.pg_connection.as_ref() else {
                context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
                return
            };
            let res =
            match crate::fortunes::FortunesTemplate::get_fortunes(pool).await {
                Some(bytes) => {bytes}
                _=>{
                    context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
                    return }
            };
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/html; charset=utf-8");
            _=sender.send_data_as_final_response(http::ResponseData::Slice(&res)).await;
        }

        GET => json/{count} => hj(context) {
            use super::*;

            let data = get_data();
            let count = count.parse::<usize>().unwrap_or(0).min(data.len());
            let mut m = 1i64;
            for (key, value) in context.path_query_pairs() {
                if key == "m" {
                    m = value.parse().unwrap_or(1);
                }
            }
            let accepts_gzip = context
                .get_from_headers_as_bytes("Accept-Encoding")
                .is_some_and(|v| v.windows(4).any(|w| w == b"gzip"));

            let res = ItemJsonResponse {
                items: Items { data: &data[..count], m },
                count,
            };

            let mut json = buffers::DbItemsBytes::new();
            if sonic_rs::to_writer(fortunes::BytesMuteWriter(&mut *json), &res).is_err() {
                _ = context
                    .send_status_code_as_final_response(HttpStatusCode::INTERNAL_SERVER_ERROR)
                    .await;
                return;
            }

            let mut gz = buffers::DbItemsBytes::new();
            let compressed = accepts_gzip && gzip_into(&json, &mut gz);

            let mut sender = context.sender();
            sender.set_header_ef("Content-Type", "application/json");

            let body: &[u8] = if compressed {
                sender.set_header_ef("Content-Encoding", "gzip");
                &gz
            } else {
                &json
            };

            _ = sender
                .send_data_as_final_response(http::ResponseData::Slice(body))
                .await;
        }

        GET => delay/{id} => d(context){
            let sec = id.parse::<u64>().unwrap_or(0);
            if sec > 0 {
                tokio::time::sleep(std::time::Duration::from_millis(sec)).await;
            }
            let bytes = unsafe {
                std::slice::from_raw_parts(
                    id.as_ptr(),
                    id.len()
                )
            };
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            _= sender.send_data_as_final_response(
                http::ResponseData::Slice(bytes)
            ).await;
        }

        GET=> "static/{path}" => serv(context) [super::serve_files]

    }

    extra_code -> (..{
        use integer_to_bytes::HumanInt;
    })
}


thread_local! {
    static GZIP: std::cell::RefCell<libdeflater::Compressor> = std::cell::RefCell::new(
        libdeflater::Compressor::new(libdeflater::CompressionLvl::fastest()),
    );
}

fn gzip_into(input: &[u8], out: &mut bytes::BytesMut) -> bool {
    GZIP.with(|c| {
        let mut c = c.borrow_mut();
        out.resize(c.gzip_compress_bound(input.len()), 0);
        match c.gzip_compress(input, &mut out[..]) {
            Ok(n) => {
                out.truncate(n);
                true
            }
            Err(_) => false,
        }
    })
}

/// Serializes the items one by one, without collecting them into a `Vec`.
pub struct Items<'a> {
    data: &'a [DatasetItem],
    m: i64,
}
#[derive(Serialize)]
pub struct ItemJsonResponse<'a> {
    items: Items<'a>,
    count: usize,
}
impl Serialize for Items<'_> {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.collect_seq(self.data.iter().map(|r| ProcessedItem {
            id: r.id,
            name: &r.name,
            category: &r.category,
            price: r.price,
            quantity: r.quantity,
            active: r.active,
            tags: &r.tags,
            rating: RatingOut { score: r.rating.score, count: r.rating.count },
            total: r.price.saturating_mul(r.quantity).saturating_mul(self.m),
        }))
    }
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

#[inline(always)]
fn i64_len(val: i64) -> usize {
    let digits = val.unsigned_abs().checked_ilog10().map_or(1, |d| d as usize + 1);
    digits + (val < 0) as usize // room for '-'
}

functions_builder!{

    async fn serve_files(context)(path){
        let full_path = format!("/data/static/{}",path);
        if full_path.contains("../") {
            _= context.send_status_code_as_final_response(
                HttpStatusCode::NOT_FOUND
            ).await;
            return
        }
        water_http::response!(context file -> &full_path
        => |set| {
           set.when_files_size_should_be_encoded(1024);
        });
    }

    async fn echo_headers(context){
        let mut out = Vec::new();
        context.headers_for_each(|k,v|{
            out.extend_from_slice(k.as_bytes());
            out.extend_from_slice(b": ");
            out.extend_from_slice(v);
            out.push(b'\n');
        });
        let mut sender = context.sender();
        sender.set_header_ef("Content-Type","text/plain");
        _=sender.send_data_as_final_response(water_http::http::ResponseData::Slice(&out)).await;
    }

    async fn echo_body(context){
        use water_http::http;
        use water_http::http::HttpSenderTrait;
        let bytes: &[u8] = match context.get_body_bytes_ef().await {
            Some(Ok(bytes)) => bytes,
            None => &[],
            Some(Err(_)) => {
                _ = context.send_status_code_as_final_response(
                    http::status_code::HttpStatusCode::BAD_REQUEST).await;
                return
            }
        };
        let body = unsafe { std::slice::from_raw_parts(bytes.as_ptr(), bytes.len()) };
        let mut sender = context.sender();
        sender.set_header_ef("Content-Type","application/octet-stream");
        _=sender.send_data_as_final_response(
           http::ResponseData::Slice(body)
        ).await;
    }
}

// pub mod db;
// mod fortunes;
// pub mod buffers;
//
// // use std::borrow::Cow;
// use std::env;
// // use std::io::Write;
// use std::pin::Pin;
// use std::rc::Rc;
// use std::sync::OnceLock;
// use water_http::{functions_builder, InitControllersRoot, RunServer, WaterController};
// use water_http::http::HttpSenderTrait;
// use water_http::server::ServerConfigurations;
// use mimalloc::MiMalloc;
// use serde::Serialize;
// use serde_json::Value;
// use sonic_rs::{Deserialize};
// use water_http::http::status_code::HttpStatusCode;
//
//
// #[global_allocator]
// static GLOBAL: MiMalloc = MiMalloc;
//
// InitControllersRoot! {
//     name:ROOT,
//     holder_type:MainType,
//     shared_type:SharedType,
// }
//
// #[derive(Clone)]
// pub struct ThreadSharedStruct {
//     pub pg_connection: Option<Rc<db::DbConnectionPool>>,
// }
//
// pub type SharedType = Rc<ThreadSharedStruct>;
//
// pub type MainType = u8;
//
//
//
//
//
// pub fn run_server(){
//     let cpu_nums = num_cpus::get();
//     // let buffer = buffers::FortunesModels::new();
//     let mut conf = ServerConfigurations::bind_multi_ports(vec![
//         8080,
//
//         8081
//     ]);
//     conf.tls_ports  = vec![8081];
//     conf.worker_threads_count = cpu_nums + 2 ;
//
//     let cert_path = env::var("TLS_CERT").unwrap_or("/certs/server.crt".to_string());
//     let key_path = env::var("TLS_KEY").unwrap_or("/certs/server.key".to_string());
//     conf.set_tls_certificate(
//         &cert_path,
//         &key_path,
//         None
//     );
//
//     // conf.max_cached_buffers_count = 2;
//     // conf.default_write_buffer_size = 1024 * 4;
//     // conf.default_read_buffer_size = 1024 * 2;
//     // conf.default_body_buffer_size = 1024 * 4 ;
//     // conf.max_buffer_size_for_cache_reading_buffers = conf.default_read_buffer_size;
//     // conf.max_buffer_size_for_cache_writing_buffers = conf.default_write_buffer_size;
//     // conf.max_buffer_size_for_cache_body_buffers = conf.default_body_buffer_size;
//
//     conf.max_cached_buffers_count = 2;
//     conf.default_read_buffer_size = 1024 * 4;
//     conf.default_write_buffer_size = 1024 * 16;
//     conf.default_body_buffer_size = 1024 * 4;
//     conf.max_buffer_size_for_cache_reading_buffers = 1024 * 8;
//     conf.max_buffer_size_for_cache_writing_buffers = 1024 * 32;
//     conf.max_buffer_size_for_cache_body_buffers = 1024 * 4;
//
//     // conf.max_buffer_size_for_cache = BFS ;
//     conf.backlog = 4069;
//     db::set_workers((conf.worker_threads_count * 2) - 2);
//     RunServer!(
//         conf,
//         ROOT,
//         EntryController,
//         get_shared
//     );
// }
//
// fn get_shared()->Pin<Box<dyn Future<Output=SharedType>>>{
//     Box::pin(async{
//         Rc::new(ThreadSharedStruct {
//             pg_connection: db::worker_pool().await,
//         })
//     })
// }
// #[derive(Deserialize)]
// pub struct Rating {
//     score: i64,
//     count: i64,
// }
// #[derive(Deserialize)]
// pub struct DatasetItem {
//     id: i64,
//     name: String,
//     category: String,
//     price: i64,
//     quantity: i64,
//     active: bool,
//     tags: Vec<String>,
//     rating: Rating,
// }
// #[derive(Serialize)]
// pub struct RatingOut {
//     score: i64,
//     count: i64,
// }
// #[derive(Serialize)]
// pub struct ProcessedItem<'a> {
//     id: i64,
//     name: &'a str,
//     category: &'a str,
//     price: i64,
//     quantity: i64,
//     active: bool,
//     tags: &'a [String],
//     rating: RatingOut,
//     total: i64,
// }
//
// // #[derive(Serialize)]
// // pub struct ItemJsonResponse<'a> {
// //     items: Vec<ProcessedItem<'a>>,
// //     count: usize,
// // }
//
// fn load_dataset() -> Vec<DatasetItem> {
//     let path = env::var("DATASET_PATH").unwrap_or_else(|_| "/data/dataset.json".to_string());
//     match std::fs::read_to_string(&path) {
//         Ok(data) => serde_json::from_str(&data).unwrap_or_default(),
//         Err(_) => Vec::new(),
//     }
// }
//
// static DATASET: OnceLock<Vec<DatasetItem>> = OnceLock::new();
//
// fn init_data(items: Vec<DatasetItem>) {
//     DATASET.set(items).ok().expect("dataset already initialized");
// }
//
// pub fn get_data() -> &'static [DatasetItem] {
//     DATASET.get().expect("dataset not initialized").as_slice()
// }
//
// fn main(){
//     init_data(load_dataset());
//     run_server();
// }
//
//
//
//
//
// WaterController! {
//     holder -> super::MainType,
//     shared -> super::SharedType,
//     name -> EntryController,
//     functions -> {
//
//
//          GET => baseline11 => bs11(cx) {
//             let a = cx.get_from_path_query("a")
//             .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);
//             let b = cx.get_from_path_query("b")
//             .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);
//
//             let res = a + b;
//             let mut sender = cx.sender();
//             sender.set_header_ef("Content-Type","text/plain");
//             let cl = crate::i64_len(res );
//             sender.set_header_ef("Content-Length",cl);
//             let  r = unsafe {cx.get_write_buffer()};
//              r.extend_from_slice(b"\r\n");
//              res.put_into(r);
//             // let date = httpdate::fmt_http_date(std::time::SystemTime::now());
//             // sender.set_header_ef("Date",date);
//            // _=sender.send_data_as_final_response(http::ResponseData::String(
//            //      res.to_string()
//            //  )).await;
//         }
//
//         GET => baseline2 => bss2(context) {
//             bs11(context).await
//         }
//
//
//
//         POST => json => js(context) {
//
//           let k  = context.get_from_path_query("k").map(|e|e.parse::<usize>().unwrap_or(1)).unwrap_or(1);
//           let body = match context.get_body_bytes_ef().await {
//             Some(Ok(bytes))=>{bytes}
//             _=>{
//                 _= context.send_status_code_as_final_response(crate::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
//                 return}
//         };
//         if body.len() > (1024 * 1024) { context.send_status_code_as_final_response(crate::HttpStatusCode::PAYLOAD_TOO_LARGE).await;return}
//         let Ok (mut json_value) = serde_json::from_slice::<crate::Value>(&body)
//         else {
//             _= context.send_status_code_as_final_response(crate::HttpStatusCode::BAD_REQUEST).await;
//             return
//         };
//
//         if k > 999_999_999 || !(json_value.is_object() || json_value.is_array()) {
//             _= context.send_status_code_as_final_response(crate::HttpStatusCode::BAD_REQUEST).await;
//             return
//         }
//         crate::reorder_arrays(&mut json_value,k);
//         let mut sender = context.sender();
//         // sender.set_header_ef("Content-Type","application/json");
//         _=sender.send_json(&json_value).await;
//
//         }
//
//
//
//
//         POST => baseline11 => bs11_post(context) async {
//              let a = context.get_from_path_query("a")
//             .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);
//             let b = context.get_from_path_query("b")
//             .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);
//
//             let  fr = a + b;
//              let body_bytes: &[u8] = match context.get_body_bytes_ef().await {
//                            Some(Ok(bytes)) => bytes,
//                            None => &[],   // this line fixes the test
//                            Some(Err(_)) => {
//                                _ = context.send_status_code_as_final_response(
//                                 http::status_code::HttpStatusCode::BAD_REQUEST).await;
//                                return
//                            }
//                        };
//
//             let b = unsafe{std::str::from_utf8_unchecked(body_bytes)}.parse::<i64>().unwrap_or(0);
//             let mut sender = context.sender();
//             sender.set_header_ef("Content-Type","text/plain");
//             let res = fr + b;
//             let cl = super::i64_len(res);
//             sender.set_header_ef("Content-Length",cl);
//             let wb = unsafe{context.get_write_buffer()};
//             wb.extend_from_slice(b"\r\n");
//             res.put_into(wb);
//         }
//
//
//        pipeline(context)async {
//           let mut sender = context.sender();
//             sender.set_header_ef("Content-Type","text/plain");
//          _= sender.send_str("Ok").await;
//        }
//
//
//
//
//        POST => echo => echo_body(context)[super::echo_body]
//
//
//         POST => parse => parse(context) {
//
//             let _body =
//             match context.get_body_full_bytes_encoded_or_original().await {
//                 Ok(Some(data))=>data,
//                 _=>{
//                     _= context.send_status_code_as_final_response(
//                         http::status_code::HttpStatusCode::BAD_REQUEST
//                     ).await;
//                     return
//                 }
//             };
//             let mut sender = context.sender();
//              sender.set_header_ef("Content-Type","application/octet-stream");
//             _=sender.send_data_as_final_response(
//                http::ResponseData::Str("ok")
//             ).await;
//         }
//
//
//
//         spec(context){
//             let mut sender =context.sender();
//             sender.set_header_ef("Content-Type","text/plain");
//             _= sender.send_str("Hello World").await;
//         }
//
//         HEAD => spec => spec_head(context){
//          let mut sender = context.sender();
//          sender.set_header_ef("Content-Type","text/plain");
//             _= sender.send_str("Hello World").await;
//         }
//         OPTIONS => spec => spec_options(context){
//             let mut sender = context.sender();
//             sender.set_header_ef("Allow","GET, HEAD, POST, OPTIONS");
//             _= sender.send_data_as_final_response(http::ResponseData::Slice(&[])).await;
//         }
//
//         POST => spec => spec_post(context)[super::echo_body]
//
//
//         GET => spec/headers => get_headers(context) [super::echo_headers]
//         POST => spec/headers => gpost_headers(context) [super::echo_headers]
//
//
//         GET => "async-db" => async_db(context){
//             let (min, max, limit) = crate::db::price_range(
//                 context.get_from_path_query("min").and_then(|v| v.parse().ok()),
//                 context.get_from_path_query("max").and_then(|v| v.parse().ok()),
//                 context.get_from_path_query("limit").and_then(|v| v.parse().ok()),
//             );
//             let shared = context.thread_shared_struct.clone().unwrap();
//             let Some(pool) = shared.pg_connection.as_ref() else {
//                 _= context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
//                 return
//             };
//             let rows  =
//             match crate::db::items_from(pool, min, max, limit).await {
//                 Some(data)=>{data}
//                 _=>{
//                     _= context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
//                     return
//                 }
//             };
//             let mut buffer = crate::buffers::DbItemsModels::with_capacity(rows.len());
//             // let items :Vec<crate::db::DbItem<'_>> = rows.iter().map(super::db::item)
//             // .collect();
//             // buffer.clear();
//             rows.iter().for_each(|r|{
//                 buffer.push(crate::db::item(r))
//             });
//
//             let db = crate::db::DbList{
//                 count:buffer.len(),
//                 items:buffer,
//             };
//
//             let mut json = crate::buffers::DbItemsBytes::new();
//             if sonic_rs::to_writer(crate::fortunes::BytesMuteWriter(&mut *json), &db).is_err() {
//                 _= context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
//                 return
//             }
//             let mut sender = context.sender();
//             sender.set_header_ef("Content-Type", "application/json");
//             _=sender.send_data_as_final_response(http::ResponseData::Slice(&json)).await;
//         }
//
//
//
//         fortunes(context){
//             let shared = context.thread_shared_struct.clone().unwrap();
//             let Some(pool) = shared.pg_connection.as_ref() else {
//                 context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
//                 return
//             };
//             let res =
//             match crate::fortunes::FortunesTemplate::get_fortunes(pool).await {
//                 Some(bytes) => {bytes}
//                 _=>{
//                     context.send_status_code_as_final_response(http::status_code::HttpStatusCode::INTERNAL_SERVER_ERROR).await;
//                     return }
//             };
//             let mut sender = context.sender();
//             sender.set_header_ef("Content-Type","text/html; charset=utf-8");
//             _=sender.send_data_as_final_response(http::ResponseData::Slice(&res)).await;
//         }
//
//         //
//         // GET => json/{count} => hj(context) {
//         //     // super::handle_json(context).await;
//         //     use super::*;
//         //      let data =  get_data();
//         // let count = count.parse::<usize>().unwrap_or(0).min(data.len());
//         // let m = context.get_from_path_query("m").map(|i| i.parse::<i64>().unwrap_or(1)).unwrap_or(1)
//         //     ;
//         //
//         //
//         // let ds:Vec<ProcessedItem> = (&data[..count])
//         // .iter().map(|r|
//         //     ProcessedItem {
//         //         id:r.id,
//         //
//         //         name: &r.name,
//         //         category: &r.category,
//         //         price: r.price,
//         //         quantity: r.quantity,
//         //         active: r.active,
//         //         tags: &r.tags,
//         //         rating: RatingOut { score: r.rating.score,
//         //             count: r.rating.count},
//         //         total: r.price * r.quantity * m
//         //     }
//         // ).collect();
//         //
//         // let res = ItemJsonResponse{
//         //         count:ds.len(),
//         //         items:ds,
//         //     };
//         //
//         // let tv = sonic_rs::to_vec(&res);
//         // if let Ok(mut tv) = tv {
//         //     let ac_enc = context.get_from_headers("Accept-Encoding")
//         //     .map(|r|r.contains("gzip")).unwrap_or(false);
//         //                 let mut sender = context.sender();
//         //
//         //  if ac_enc {
//         //     let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::new(1));
//         //      if enc.write_all(&tv).is_ok() && let Ok(comp) = enc.finish() {
//         //                 tv = comp;
//         //                 sender.set_header_ef("Content-Encoding", "gzip");
//         //                 sender.set_header_ef("Vary", "Accept-Encoding");
//         //        }
//         //  }
//         //      sender.set_header_ef("Content-Type","application/json");
//         //                 _= sender.send_data_as_final_response(
//         //                     http::ResponseData::Slice(tv.as_slice())
//         //                 ).await;
//         //             return;
//         // }
//         //
//         // _= context.send_status_code_as_final_response(
//         //     HttpStatusCode::BAD_REQUEST).await;
//         // }
//
//         GET => json/{count} => hj(context) {
//     use super::*;
//
//     let data = get_data();
//     let count = count.parse::<usize>().unwrap_or(0).min(data.len());
//     let m = context
//         .get_from_path_query("m")
//         .and_then(|v| v.parse::<i64>().ok())
//         .unwrap_or(1);
//     let accepts_gzip = context
//         .get_from_headers("Accept-Encoding")
//         .map(|v| v.contains("gzip"))
//         .unwrap_or(false);
//
//     let res = ItemJsonResponse {
//         items: Items { data: &data[..count], m },
//         count,
//     };
//
//     let mut json = buffers::DbItemsBytes::new();
//     if sonic_rs::to_writer(fortunes::BytesMuteWriter(&mut *json), &res).is_err() {
//         _ = context
//             .send_status_code_as_final_response(HttpStatusCode::INTERNAL_SERVER_ERROR)
//             .await;
//         return;
//     }
//
//     let mut gz = buffers::DbItemsBytes::new();
//     let compressed = accepts_gzip && gzip_into(&json, &mut gz);
//
//     let mut sender = context.sender();
//     sender.set_header_ef("Content-Type", "application/json");
//     // sender.set_header_ef("Vary", "Accept-Encoding");
//
//     let body: &[u8] = if compressed {
//         sender.set_header_ef("Content-Encoding", "gzip");
//         &gz
//     } else {
//         &json
//     };
//
//     _ = sender
//         .send_data_as_final_response(http::ResponseData::Slice(body))
//         .await;
// }
//
//         GET => delay/{id} => d(context){
//             let sec = id.parse::<u64>().unwrap_or(0);
//             if sec > 0 {
//                 tokio::time::sleep(std::time::Duration::from_millis(sec)).await;
//             }
//             let bytes = unsafe {
//                 std::slice::from_raw_parts(
//                     id.as_ptr(),
//                     id.len()
//                 )
//             };
//             let mut sender = context.sender();
//             sender.set_header_ef("Content-Type","text/plain");
//             _= sender.send_data_as_final_response(
//                 http::ResponseData::Slice(bytes)
//             ).await;
//         }
//
//
//         GET=> "static/{path}" => serv(context) [super::serve_files]
//
//     }
//
//     extra_code -> (..{
//         use integer_to_bytes::HumanInt;
//     })
// }
//
//
// thread_local! {
//     static GZIP: std::cell::RefCell<libdeflater::Compressor> = std::cell::RefCell::new(
//         libdeflater::Compressor::new(libdeflater::CompressionLvl::fastest()),
//     );
// }
//
// fn gzip_into(input: &[u8], out: &mut bytes::BytesMut) -> bool {
//     GZIP.with(|c| {
//         let mut c = c.borrow_mut();
//         out.resize(c.gzip_compress_bound(input.len()), 0);
//         match c.gzip_compress(input, &mut out[..]) {
//             Ok(n) => {
//                 out.truncate(n);
//                 true
//             }
//             Err(_) => false,
//         }
//     })
// }
//
// /// Serializes the items one by one, without collecting them into a `Vec`.
// pub struct Items<'a> {
//     data: &'a [DatasetItem],
//     m: i64,
// }
// #[derive(Serialize)]
// pub struct ItemJsonResponse<'a> {
//     items: Items<'a>,
//     count: usize,
// }
// impl Serialize for Items<'_> {
//     fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
//         s.collect_seq(self.data.iter().map(|r| ProcessedItem {
//             id: r.id,
//             name: &r.name,
//             category: &r.category,
//             price: r.price,
//             quantity: r.quantity,
//             active: r.active,
//             tags: &r.tags,
//             rating: RatingOut { score: r.rating.score, count: r.rating.count },
//             total: r.price.saturating_mul(r.quantity).saturating_mul(self.m),
//         }))
//     }
// }
//
// fn reorder_arrays(value: &mut Value, k: usize) {
//     match value {
//         Value::Array(items) => {
//             let len = items.len();
//             if len > 1 {
//                 // Reversing both parts gives the same order as reversing
//                 // the whole array and then rotating it right by k.
//                 let (left, right) = items.split_at_mut(k % len);
//                 left.reverse();
//                 right.reverse();
//             }
//             for item in items {
//                 reorder_arrays(item, k);
//             }
//         }
//         Value::Object(fields) => {
//             for field in fields.values_mut() {
//                 reorder_arrays(field, k);
//             }
//         }
//         // serde_json reads the integer -0 as -0.0. Whole numbers in this
//         // profile must round-trip as integers.
//         Value::Number(n) if n.is_f64() && n.as_f64() == Some(0.0) => *n = 0.into(),
//         _ => {}
//     }
// }
//
// #[inline(always)]
// fn i64_len(val: i64) -> usize {
//     let digits = val.unsigned_abs().checked_ilog10().map_or(1, |d| d as usize + 1);
//     digits + (val < 0) as usize // room for '-'
// }
//
// functions_builder!{
//
//
//
//
//     async fn serve_files(context)(path){
//         let full_path = format!("/data/static/{}",path);
//         if full_path.contains("../") {
//             _= context.send_status_code_as_final_response(
//                 HttpStatusCode::NOT_FOUND
//             ).await;
//             return
//         }
//          water_http::response!(context file -> &full_path
//         => |set| {
//            set.when_files_size_should_be_encoded(1024);
//          });
//     }
//
//
//     async fn handle_json_round(context) {
//
//
//         let k  = context.get_from_path_query("k").map(|e|e.parse::<usize>().unwrap_or(1)).unwrap_or(1);
//         let body = match context.get_body_bytes_ef().await {
//             Some(Ok(bytes))=>{bytes}
//             _=>{
//                 _= context.send_status_code_as_final_response(HttpStatusCode::INTERNAL_SERVER_ERROR).await;
//                 return}
//         };
//         if body.len() > (1024 * 1024) { context.send_status_code_as_final_response(HttpStatusCode::PAYLOAD_TOO_LARGE).await;return}
//         let Ok (mut json_value) = serde_json::from_slice::<Value>(&body)
//         else {
//             _= context.send_status_code_as_final_response(HttpStatusCode::BAD_REQUEST).await;
//             return
//         };
//
//         if k > 999_999_999 || !(json_value.is_object() || json_value.is_array()) {
//             _= context.send_status_code_as_final_response(HttpStatusCode::BAD_REQUEST).await;
//             return
//         }
//         reorder_arrays(&mut json_value,k);
//         let mut sender = context.sender();
//         // sender.set_header_ef("Content-Type","application/json");
//         _=sender.send_json(&json_value).await;
//     }
//
//     async fn echo_headers(context){
//         let mut out = String::new();
//         context.headers_for_each(|k,v|{
//         out.push_str(k);
//         out.push_str(": ");
//         out.push_str(unsafe{std::str::from_utf8_unchecked(v)});
//         out.push('\n');
//         });
//         let mut sender = context.sender();
//             sender.set_header_ef("Content-Type","text/plain");
//
//         _=sender.send_data_as_final_response(water_http::http::ResponseData::Slice(out.as_bytes())).await;
//     }
//
//     async fn echo_body(context){
//           use water_http::http;
//           use water_http::http::HttpSenderTrait;
//             let bytes: &[u8] = match context.get_body_bytes_ef().await {
//                            Some(Ok(bytes)) => bytes,
//                            None => &[],   // this line fixes the test
//                            Some(Err(_)) => {
//                                _ = context.send_status_code_as_final_response(
//                                 http::status_code::HttpStatusCode::BAD_REQUEST).await;
//                                return
//                            }
//                        };
//             let body = unsafe { std::slice::from_raw_parts(bytes.as_ptr(), bytes.len()) };
//             let mut sender = context.sender();
//             sender.set_header_ef("Content-Type","application/octet-stream");
//             _=sender.send_data_as_final_response(
//                http::ResponseData::Slice(&body)
//             ).await;
//     }
// }