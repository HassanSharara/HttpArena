module main

import os
import strconv
import time
import vix
import vix.hub
import vix.internal.bytes as vbytes

// max_delay_ms is the ceiling on GET /delay/{ms}; a request above it is a
// client error instead of a timer held for days.
const max_delay_ms = 60_000

// DelayAttach is a detached connection waiting for its loop to attach it.
struct DelayAttach {
	conn hub.Conn
	ms   int
}

// DelayShard is the per-loop state of the async profile. Every field is touched
// only by the loop thread after the application starts, so no lock is needed.
struct DelayShard {
mut:
	loop     &hub.Hub = unsafe { nil }
	items    []DelayAttach
	off      int
	queued   bool
	wake     fn (mut hub.Hub) = unsafe { nil }
	sessions map[u64]&DelaySession
	out      []u8
}

// DelaySession is one detached connection and the delays it has queued. The
// queue preserves the order of pipelined requests.
struct DelaySession {
mut:
	client &hub.Client = unsafe { nil }
	buf    []u8
	queue  []int
	armed  bool
}

// append_int_digits writes the decimal form of a non-negative integer into
// `out` without allocating.
fn append_int_digits(mut out []u8, value int) {
	if value == 0 {
		out << u8(`0`)
		return
	}
	mut digits := [10]u8{}
	mut n := 0
	mut v := value
	for v > 0 {
		digits[n] = u8(int(`0`) + v % 10)
		v /= 10
		n++
	}
	for i := n - 1; i >= 0; i-- {
		out << digits[i]
	}
}

// append_delay writes the HTTP/1.1 answer for `ms` into `out`, header and body,
// without allocating once the buffer has grown.
fn append_delay(mut out []u8, ms int) {
	mut len := 1
	mut rest := ms
	for rest >= 10 {
		rest /= 10
		len++
	}
	vbytes.push_string(mut out, 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: ')
	append_int_digits(mut out, len)
	vbytes.push_string(mut out, '\r\n\r\n')
	append_int_digits(mut out, ms)
}

// delay_fire answers one pending request and re-arms the timer for the next
// queued delay, if the client pipelined another.
fn delay_fire(mut h hub.Hub, id u64) {
	state := unsafe { &State(h.user_data()) }
	shard := state.shards[voidptr(h)] or { return }
	mut s := unsafe { &DelayShard(shard) }
	s.fire(mut h, id)
}

fn delay_on_data(mut cl hub.Client, data []u8) {
	shard := unsafe { &DelayShard(cl.data) }
	shard.on_data(mut cl, data)
}

fn delay_on_close(mut cl hub.Client) {
	shard := unsafe { &DelayShard(cl.data) }
	shard.sessions.delete(cl.id)
}

// delay_feed appends bytes to the connection buffer and queues every complete
// request in it.
fn (mut s DelaySession) feed(data []u8) ! {
	s.buf << data
	for {
		end := head_end(s.buf) or { break }
		ms := request_delay(s.buf[..end])!
		s.buf.delete_many(0, end)
		s.queue << ms
	}
}

// head_end returns the offset just past the empty line that ends the request
// head, or none while the head is incomplete.
fn head_end(buf []u8) ?int {
	if buf.len < 4 {
		return none
	}
	for i in 0 .. buf.len - 3 {
		if buf[i] == `\r` && buf[i + 1] == `\n` && buf[i + 2] == `\r` && buf[i + 3] == `\n` {
			return i + 4
		}
	}
	return none
}

// request_delay parses the `ms` path parameter out of the request line without
// building a string for it.
fn request_delay(head []u8) !int {
	mut line_end := 0
	for line_end < head.len && head[line_end] != `\r` && head[line_end] != `\n` {
		line_end++
	}
	if line_end <= 11 || head[0] != `G` || head[1] != `E` || head[2] != `T`
		|| head[3] != ` ` || head[4] != `/` || head[5] != `d` || head[6] != `e`
		|| head[7] != `l` || head[8] != `a` || head[9] != `y` || head[10] != `/` {
		return error('unexpected request line')
	}
	mut ms := 0
	mut i := 11
	if i >= line_end || head[i] == ` ` {
		return error('the delay is not an integer')
	}
	for i < line_end && head[i] != ` ` {
		c := head[i]
		if c < `0` || c > `9` {
			return error('the delay is not an integer')
		}
		ms = ms * 10 + int(c - `0`)
		if ms > max_delay_ms {
			return error('the delay is out of range')
		}
		i++
	}
	return ms
}

// enqueue hands a detached connection to its loop. The handler runs on the
// connection's own loop, so the post needs no self-pipe wake; one post drains
// every connection queued since the last turn.
fn (mut s DelayShard) enqueue(mut target hub.Hub, conn hub.Conn, ms int) {
	s.items << DelayAttach{
		conn: conn
		ms:   ms
	}
	if !s.queued {
		s.queued = true
		target.post_from_loop(s.wake)
	}
}

// drain attaches every connection queued since the last wake.
fn (mut s DelayShard) drain(mut h hub.Hub) {
	s.queued = false
	for {
		if s.off >= s.items.len {
			s.items.clear()
			s.off = 0
			break
		}
		item := s.items[s.off]
		s.off++
		mut conn := item.conn
		s.attach(mut h, mut conn, item.ms)
	}
}

fn (mut s DelayShard) attach(mut h hub.Hub, mut conn hub.Conn, ms int) {
	client := h.attach(conn, hub.Handler{
		data:     voidptr(s)
		on_data:  delay_on_data
		on_close: delay_on_close
	}) or {
		conn.close() or {}
		return
	}
	s.sessions[client.id] = &DelaySession{
		client: client
		queue:  [ms]
		armed:  true
	}
	h.add_timer(client.id, h.now() + hub.duration_ns(time.Duration(ms) * time.millisecond), delay_fire)
}

fn (mut s DelayShard) on_data(mut cl hub.Client, data []u8) {
	mut sess := s.sessions[cl.id] or { return }
	sess.feed(data) or {
		cl.close()
		return
	}
	if sess.armed || sess.queue.len == 0 {
		return
	}
	sess.armed = true
	mut loop := unsafe { &hub.Hub(s.loop) }
	loop.add_timer(cl.id, loop.now() + hub.duration_ns(time.Duration(sess.queue[0]) * time.millisecond), delay_fire)
}

fn (mut s DelayShard) fire(mut h hub.Hub, id u64) {
	mut sess := s.sessions[id] or { return }
	sess.armed = false
	if sess.queue.len == 0 {
		return
	}
	ms := sess.queue[0]
	sess.queue.delete(0)
	s.out.clear()
	append_delay(mut s.out, ms)
	sess.client.write_loop(s.out) or {
		sess.client.close_loop()
		return
	}
	if sess.queue.len > 0 {
		sess.armed = true
		h.add_timer(id, h.now() + hub.duration_ns(time.Duration(sess.queue[0]) * time.millisecond), delay_fire)
	}
}

// delay_route detaches the connection and hands it to its serving loop; the
// request's wait is a timer, not a blocked worker.
fn delay_route(state &State) vix.Handler {
	return fn [state] (mut c vix.Ctx) ! {
		ms := int(c.req.param_i32('ms') or {
			c.resp.status(400)
			c.resp.text('the delay is not an integer')
			return
		})
		if ms < 0 || ms > max_delay_ms {
			c.resp.status(400)
			c.resp.text('the delay is out of range')
			return
		}
		mut conn := c.detach()!
		if conn is hub.Conn {
			mut hub_conn := conn as hub.Conn
			loop_ptr := c.serving_loop()
			mut target := unsafe { &hub.Hub(loop_ptr) }
			shard := state.shards[loop_ptr] or {
				hub_conn.close() or {}
				return
			}
			mut s := unsafe { &DelayShard(shard) }
			s.enqueue(mut target, hub_conn, ms)
		} else {
			mut out := []u8{}
			append_delay(mut out, ms)
			conn.write(out) or {}
			conn.close() or {}
		}
	}
}

// new_delay_shards creates one shard per loop before the server starts. The
// worker count must be the final one, because `App.run` replaces the pool's
// loops when the configured count differs from the ones created with `App.hub`.
fn new_delay_shards(mut state State) {
	for i in 0 .. state.loop.workers() {
		if l := state.loop.loop_at(i) {
			mut shard := &DelayShard{
				loop:     l
				sessions: map[u64]&DelaySession{}
			}
			shard.wake = fn [shard] (mut h hub.Hub) {
				shard.drain(mut h)
			}
			state.shards[voidptr(l)] = shard
		}
	}
}

// env_workers resolves the worker count the same way the app options do, so the
// hub pool is created with the count `App.run` keeps.
fn env_workers() int {
	raw := os.getenv_opt('WORKERS') or { os.getenv_opt('VIX_WORKERS') or { '' } }
	if raw == '' {
		return 0
	}
	return int(strconv.parse_int(raw, 10, 32) or { 0 })
}
