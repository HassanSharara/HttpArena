pub mod db;
mod fortunes;
pub mod buffers;

use std::env;
use std::io::Read;
use std::pin::Pin;
use std::rc::Rc;
use bytes::Buf;
use water_http::{functions_builder, InitControllersRoot, RunServer, WaterController};
use water_http::http::HttpSenderTrait;
use water_http::server::ServerConfigurations;
use mimalloc::MiMalloc;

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

    // let buffer = buffers::FortunesModels::new();

    println!("start listening on port 8080 while workers count {cpu_nums}");
    let mut conf = ServerConfigurations::bind("0.0.0.0",8080);

    //
    // let cert_path = env::var("TLS_CERT").unwrap_or("/certs/server.crt".to_string());
    // let key_path = env::var("TLS_KEY").unwrap_or("/certs/server.key".to_string());
    // conf.set_tls_certificate(
    //     &cert_path,
    //     &key_path,
    //     None
    // );

    #[cfg(feature = "json_plaintext")]
    {
        conf.worker_threads_count = cpu_nums * 2 ;
    }
    #[cfg(not(feature = "json_plaintext"))]
    {
        conf.worker_threads_count = cpu_nums * 1 ;
    }
    //
    const BFS:usize = 1024 * 4;
    conf.max_cached_buffers_count = 100;
    conf.default_write_buffer_size = BFS;
    conf.default_write_buffer_size = BFS;
    conf.max_buffer_size_for_cache = BFS ;
    // db::set_workers(conf.worker_threads_count);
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

fn main(){
    run_server();
}

// fn shared_factory()->Pin<Box<dyn Future<Output=SharedType>>>{
//     Box::pin(async {
//
//         // const URL:&'static str = "postgres://postgres:root@localhost:5432/techmpower";
//         const URL:&'static str = "postgres://benchmarkdbuser:benchmarkdbpass@tfb-database/hello_world";
//         let  mut pool = DbConnectionPool{
//             connections:Vec::with_capacity( 1
//             ),
//             next:0.into(),
//             // rt:tokio::runtime::Builder::new_multi_thread().enable_all().worker_threads(cpu_nums).build().unwrap()
//         };
//         pool.fill_pool(URL, 1).await;
//         Rc::new(ThreadSharedStruct{
//             pg_connection:pool
//         })
//     })
// }



WaterController! {
    holder -> super::MainType,
    shared -> super::SharedType,
    name -> EntryController,
    functions -> {


         GET => baseline11 => bs11(cx) {
            let a = cx.get_from_path_query("a")
            .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);
            let b = cx.get_from_path_query("b")
            .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);

            let res = a + b;
            let mut sender = cx.sender();
            sender.set_header_ef("Content-Type","text/plain");
            // let date = httpdate::fmt_http_date(std::time::SystemTime::now());
            // sender.set_header_ef("Date",date);
           _=sender.send_data_as_final_response(http::ResponseData::String(
                res.to_string()
            )).await;
        }

        GET => baseline2 => bss2(context) {
            bs11(context).await
        }

        POST => baseline2=> bs2_post(context) {
            let a = context.get_from_path_query("a")
            .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);
            let b = context.get_from_path_query("b")
            .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);

            let res = a + b;
            let body = unsafe{
                std::str::from_utf8_unchecked(
                    context.get_body_full_bytes().await
            .unwrap_or(None).map(|s|s.as_slice())
            .unwrap_or(&[])
                )
            }.parse::<i64>().unwrap_or(0);
             let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            // let date = httpdate::fmt_http_date(std::time::SystemTime::now());
            // sender.set_header_ef("Date",date);
           _=sender.send_data_as_final_response(http::ResponseData::String(
               ( res + body ).to_string()
            )).await;
        }


        POST => baseline11 => bs11_post(context) async {
             let a = context.get_from_path_query("a")
            .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);
            let b = context.get_from_path_query("b")
            .map(|q| q.parse::<i64>().unwrap_or(0)).unwrap_or(0);

            let  fr = a + b;

            let mut getter = context.getter();
            let res = getter.get_body_by_mechanism(ParsingBodyMechanism::JustBytes)
            .await;

                let b = unsafe{
                std::str::from_utf8_unchecked(
                    context.get_body_full_bytes().await
            .unwrap_or(None).map(|s|s.as_slice())
            .unwrap_or(&[])
                )
            }.parse::<i64>().unwrap_or(0);


            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            // let date = httpdate::fmt_http_date(std::time::SystemTime::now());
            // sender.set_header_ef("Date",date);
           _=sender.send_data_as_final_response(http::ResponseData::String(
               ( fr + b ).to_string()
            )).await;
        }


       pipeline(context)async {
          let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
         _=sender.send_str("Ok").await;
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
            _= sender.send_str("ok").await;
        }

        HEAD => spec => spec_head(context){
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");
            _= sender.send_str("ok").await;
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
            let (min, max, limit) = crate::db::price_range(
                context.get_from_path_query("min").and_then(|v| v.parse().ok()),
                context.get_from_path_query("max").and_then(|v| v.parse().ok()),
                context.get_from_path_query("limit").and_then(|v| v.parse().ok()),
            );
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
            // let items :Vec<crate::db::DbItem<'_>> = rows.iter().map(super::db::item)
            // .collect();
            // buffer.clear();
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

    }
}

functions_builder!{

    async fn echo_headers(context){
        let mut out = String::new();
        context.headers_for_each(|k,v|{
        out.push_str(k);
        out.push_str(": ");
        out.push_str(unsafe{std::str::from_utf8_unchecked(v)});
        out.push('\n');
        });
        let mut sender = context.sender();
            sender.set_header_ef("Content-Type","text/plain");

        _=sender.send_data_as_final_response(water_http::http::ResponseData::Slice(out.as_bytes())).await;
    }

    async fn echo_body(context){
          use water_http::http;
          use water_http::http::HttpSenderTrait;

           _ =
            match context.get_body_full_bytes().await {
                Ok(Some(bytes)) => {bytes}
                _=>{
                    _= context.send_status_code_as_final_response(
                        http::status_code::HttpStatusCode::BAD_REQUEST
                    ).await;
                    return
                }
            };
            let body = context.body_bytes_holder.take().unwrap();
            let mut sender = context.sender();
            sender.set_header_ef("Content-Type","application/octet-stream");
            _=sender.send_data_as_final_response(
               http::ResponseData::Slice(&body)
            ).await;
    }
}