module main

import db.pg
import os
import vix

// injected_fortune is the row fortunes appends at request time, which is how the
// profile tells a rendered page from a cached one.
const injected_fortune = 'Additional fortune added at request time.'

struct Fortune {
	id      i64
	message string
}

// connect_db opens the pool once, before the server starts. A database that is
// not there is reported and not fatal: `/fortunes` answers 503 and the rest of
// the app is still benchmarkable.
fn (mut s State) connect_db() {
	url := os.getenv_opt('DATABASE_URL') or { '' }
	if url == '' {
		eprintln('http_arena: DATABASE_URL is not set; /fortunes answers 503')
		return
	}
	requested := env_int('DATABASE_MAX_CONN', 16)
	size := if requested < 1 {
		16
	} else if requested > 256 {
		256
	} else {
		requested
	}
	// `max_idle_conns` equals `max_open_conns` on purpose: the pool's default of two
	// idle connections closes and re-handshakes every other release, which is a
	// connect per request under this load.
	s.db = pg.connect_with_conninfo(url, pg.PoolConfig{
		max_open_conns: size
		max_idle_conns: size
	}) or {
		eprintln('http_arena: no database at ${url}: ${err.msg()}; /fortunes answers 503')
		return
	}
}

fn fortunes_route(state &State) vix.Handler {
	return fn [state] (mut c vix.Ctx) ! {
		if isnil(state.db) {
			c.resp.status(503)
			c.resp.text('no database')
			return
		}
		mut db := state.db
		rows := db.exec_param_many('SELECT id, message FROM fortune', []) or {
			c.resp.status(500)
			c.resp.text('the query failed')
			return
		}
		mut fortunes := []Fortune{cap: rows.len + 1}
		for row in rows {
			fortunes << Fortune{
				id:      nn(row.vals[0]).i64()
				message: nn(row.vals[1])
			}
		}
		fortunes << Fortune{
			id:      0
			message: injected_fortune
		}
		fortunes.sort_with_compare(fn (a &Fortune, b &Fortune) int {
			return compare_strings(a.message, b.message)
		})
		c.resp.body_buf.clear()
		render_fortunes(mut c.resp.body_buf, fortunes)
		c.resp.body = vix.Bytes{}
		c.resp.content_type = 'text/html; charset=utf-8'
	}
}

fn render_fortunes(mut out []u8, fortunes []Fortune) {
	out << '<!doctype html><html><head><meta charset="utf-8"><title>Fortunes</title></head><body><table><tr><th>id</th><th>message</th></tr>'.bytes()
	for f in fortunes {
		out << '<tr><td>'.bytes()
		append_decimal(mut out, f.id)
		out << '</td><td>'.bytes()
		out << vix.html_escape(f.message).bytes()
		out << '</td></tr>'.bytes()
	}
	out << '</table></body></html>'.bytes()
}

fn append_decimal(mut out []u8, n i64) {
	mut v := u64(n)
	if n < 0 {
		out << `-`
		v = u64(-(n + 1)) + 1
	}
	if v == 0 {
		out << `0`
		return
	}
	mut buf := [20]u8{}
	mut i := buf.len
	for v > 0 {
		i--
		buf[i] = u8(`0` + v % 10)
		v /= 10
	}
	out << buf[i..]
}

// nn reads a column that the driver may hand over as NULL, which is `''` here
// because none of the columns these queries read is nullable.
@[inline]
fn nn(v ?string) string {
	return v or { '' }
}
