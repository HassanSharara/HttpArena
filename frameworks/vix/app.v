module main

import db.pg
import json2
import os
import strconv
import strings
import vix
import vix.hub
import vix.middleware.gzip
import vix.plugin.ws
import vix.viper

const content_type_json = 'application/json'
const default_addr = '0.0.0.0:8080'
const default_dataset = 'data/dataset.json'
// default_body_buffer_max is above the largest body the profiles return (the
// 24.5 KiB fortunes page) so the GC build reuses its buffer; smaller values drop
// and rebuild it on every request.
const default_body_buffer_max = 32768

// Rating and DatasetItem are the shape of `data/dataset.json`, the 50 items the
// `json-comp` profile asks for. The file is HttpArena's, so the answers can be
// compared with its own validator.
struct Rating {
	score i64
	count i64
}

struct DatasetItem {
	id       i64
	name     string
	category string
	price    i64
	quantity i64
	active   bool
	tags     []string
	rating   Rating
}

// DatasetOut is one item of the `json-comp` answer, with `total` added for the
// request's multiplier.
struct DatasetOut {
	id       i64
	name     string
	category string
	price    i64
	quantity i64
	active   bool
	tags     []string
	rating   Rating
	total    i64
}

struct DatasetResp {
	items []DatasetOut
	count int
}

// State is the application state. `dataset` is written once before the server
// starts and read by every worker without a lock; `loop` is the hub loop, and
// `db` is a pool that is thread-safe by itself.
@[heap]
struct State {
mut:
	loop    &hub.Hub = unsafe { nil }
	db      &pg.DB   = unsafe { nil }
	dataset []DatasetItem
}

fn env_int(name string, fallback int) int {
	raw := os.getenv_opt(name) or { return fallback }
	return int(strconv.parse_int(raw, 10, 32) or { fallback })
}

// baseline answers `a + b`, which is the whole of the profile's work.
fn baseline(mut c vix.Ctx) ! {
	a := i64(c.req.query_int('a') or { 0 })
	b := i64(c.req.query_int('b') or { 0 })
	c.resp.text((a + b).str())
}

// spec_get answers the compliance probe's GET /spec and HEAD /spec.
fn spec_get(mut c vix.Ctx) ! {
	c.resp.text('spec ok')
}

// spec_options answers OPTIONS /spec with the allowed methods.
fn spec_options(mut c vix.Ctx) ! {
	_ := c.req.body_str()!
	c.resp.set_header(.allow, 'GET, HEAD, POST, OPTIONS')!
}

// spec_post echoes the request body byte for byte.
fn spec_post(mut c vix.Ctx) ! {
	body := c.req.body_str()!
	c.resp.set_header(.content_type, 'application/octet-stream')!
	c.resp.text(body)
}

// spec_headers echoes the request headers, one per line.
fn spec_headers(mut c vix.Ctx) ! {
	_ := c.req.body_str()!
	mut sb := strings.new_builder(128)
	for h in c.req.headers() {
		sb.write_string(h.key)
		sb.write_string(': ')
		sb.write_string(h.value)
		sb.write_string('\n')
	}
	c.resp.text(sb.str())
}

// pipeline is the route the manual's `-p 16` command drives. The current profile
// table of the arena no longer runs it, but it is the only profile that measures
// HTTP/1.1 pipelining, so the route stays and `run.sh` can drive it.
fn pipeline(mut c vix.Ctx) ! {
	c.resp.text('ok')
}

// baseline_post adds the body to the query sum. The body arrives decoded whether
// it was sent with `Content-Length` or chunked, so the two templates share this
// handler.
fn baseline_post(mut c vix.Ctx) ! {
	body := c.req.body_str() or { '' }
	n := strconv.parse_int(body.trim_space(), 10, 64) or {
		c.resp.status(400)
		c.resp.text('the body is not an integer')
		return
	}
	a := i64(c.req.query_int('a') or { 0 })
	b := i64(c.req.query_int('b') or { 0 })
	c.resp.text((a + b + n).str())
}

// json_items is the `json-comp` answer: the first `count` items of the dataset
// with `total` computed from the request's multiplier. The body is serialized
// from the current items on every request, never cached.
fn (s &State) json_items(count int, m i64) DatasetResp {
	mut items := []DatasetOut{cap: count}
	for i in 0 .. count {
		it := s.dataset[i]
		items << DatasetOut{
			id:       it.id
			name:     it.name
			category: it.category
			price:    it.price
			quantity: it.quantity
			active:   it.active
			tags:     it.tags
			rating:   it.rating
			total:    it.price * it.quantity * m
		}
	}
	return DatasetResp{
		items: items
		count: count
	}
}

// json_route answers the `json-comp` profile. The body is serialized with the
// framework's `Response.json` on every request; the gzip middleware installed on
// the route compresses it when the client accepts gzip.
fn json_route(state &State) vix.Handler {
	return fn [state] (mut c vix.Ctx) ! {
		n := c.req.param_int('count') or { 0 }
		mut m := i64(c.req.query_int('m') or { 0 })
		if m == 0 {
			m = 1
		}
		count := if n < 0 {
			0
		} else if n > state.dataset.len {
			state.dataset.len
		} else {
			n
		}
		c.resp.json(state.json_items(count, m))
	}
}

// ws_route is the `echo-ws` family: every text frame goes back unchanged, which
// is what gcannon's `--ws` counts. The socket runs on the hub, not on a worker.
fn ws_route(state &State) vix.Handler {
	return ws.new(state.loop, ws.WsHandler{
		on_message: fn (mut w ws.Ws, msg ws.WsMessage) {
			if msg.text {
				w.write_text_bytes(msg.data) or {}
			} else {
				w.write_binary(msg.data) or {}
			}
		}
	})
}

fn load_dataset(path string) ![]DatasetItem {
	raw := os.read_file(path)!
	return json2.decode[[]DatasetItem](raw)!
}

fn build() !&vix.App {
	dataset_path := os.getenv_opt('DATASET') or { default_dataset }
	dataset := load_dataset(dataset_path) or {
		return error('http_arena: cannot read the dataset at ${dataset_path}: ${err}')
	}
	mut state := &State{
		dataset: dataset
	}
	mut app := vix.new(state)
	state.loop = app.hub()!
	state.connect_db()
	app.routes(fn [state] (mut r vix.Router) ! {
		r.get('/baseline11', baseline)!
		r.post('/baseline11', baseline_post)!
		r.get('/spec', spec_get)!
		r.head('/spec', spec_get)!
		r.options('/spec', spec_options)!
		r.post('/spec', spec_post)!
		r.get('/spec/headers', spec_headers)!
		r.post('/spec/headers', spec_headers)!
		r.get('/pipeline', pipeline)!
		gz := gzip.new()
		r.group('/json', fn [state, gz] (mut g vix.Group) ! {
			g.use(gz)
			g.get('/{count}', json_route(state))!
		})!
		r.post('/json', json_route_post)!
		r.get('/fortunes', fortunes_route(state))!
		r.get('/ws', ws_route(state))!
	})!
	return app
}

fn main() {
	mut app := build() or {
		eprintln(err.msg())
		exit(1)
	}
	addr := os.getenv_opt('ADDR') or { default_addr }
	workers := env_int('WORKERS', 0)
	max_conns := env_int('MAX_CONNS', 0)
	read_buffer := env_int('READ_BUFFER', 0)
	body_buffer_max := env_int('BODY_BUFFER_MAX', default_body_buffer_max)
	app.configure(addr: addr, workers: workers, body_buffer_max: body_buffer_max)
	app.run(viper.new(max_conns: max_conns, read_buffer: read_buffer)) or {
		eprintln(err.msg())
		exit(1)
	}
}
