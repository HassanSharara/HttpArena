//! `/fortunes`: the rows plus one added per request, sorted by message in
//! byte order and rendered through toxi-template.

use std::sync::Arc;

use toxi_core::*;
use toxi_template::{Context, TemplateEngine};

use crate::db::{fortune_rows, Db};

const RUNTIME_MESSAGE: &str = "Additional fortune added at request time.";

#[derive(Clone)]
pub struct Templates(Arc<TemplateEngine>);

impl Templates {
    pub fn load() -> Self {
        let mut engine = TemplateEngine::new();
        engine
            .add_template("fortunes.html", include_str!("../templates/fortunes.html"))
            .expect("fortunes template parses");
        Templates(Arc::new(engine))
    }
}

#[derive(serde::Serialize)]
struct Fortune<'a> {
    id: i32,
    message: &'a str,
}

pub async fn fortunes(State(db): State<Db>, State(t): State<Templates>) -> Result<Response> {
    let rows = fortune_rows(&db).await?;
    let mut list: Vec<Fortune<'_>> = rows
        .iter()
        .map(|r| Fortune { id: r.get(0), message: r.get(1) })
        .collect();
    list.push(Fortune { id: 0, message: RUNTIME_MESSAGE });
    list.sort_unstable_by(|a, b| a.message.cmp(b.message));

    let mut ctx = Context::new();
    ctx.set("fortunes", &list);
    let page = t
        .0
        .render("fortunes.html", &ctx)
        .map_err(|e| Error::InternalServerError(e.to_string()))?;

    let res = http::Response::builder()
        .header(http::header::CONTENT_TYPE, "text/html; charset=utf-8")
        .body(toxi_core::types::Body::from(page))
        .map_err(|e| Error::InternalServerError(e.to_string()))?;
    Ok(Response::new(res))
}
