module main

import vix
import vix.jsondoc

// reorder reverses every array at every depth and rotates it right by `k` mod its
// length, which is each side of the cut reversed in place.
fn reorder(mut v jsondoc.Value, k i64) {
	match v.kind() {
		.array {
			n := v.len()
			for i in 0 .. n {
				mut item := v.at(i)
				reorder(mut item, k)
			}
			if n > 1 {
				mut r := int(k % i64(n))
				if r < 0 {
					r += n
				}
				reverse(mut v, 0, r)
				reverse(mut v, r, n)
			}
		}
		.object {
			n := v.len()
			for i in 0 .. n {
				mut item := v.value(i)
				reorder(mut item, k)
			}
		}
		else {}
	}
}

// reverse reverses items `from .. to` of the array `v`.
fn reverse(mut v jsondoc.Value, from int, to int) {
	mut i := from
	mut j := to - 1
	for i < j {
		v.swap(i, j)
		i++
		j--
	}
}

// json_route_post answers `POST /json?k=<k>`: the document comes back with every
// array reversed and rotated right by `k`. A body that is not JSON is a 400,
// which is what the arena's strictness suite expects.
fn json_route_post(mut c vix.Ctx) ! {
	k := i64(c.req.query_int('k') or { 0 })
	body := c.req.body_str() or { '' }
	// A view of the body's bytes, not a copy: the parser reads it once and copies
	// every string and number into the document, so the body outlives the call.
	src := unsafe { body.str.vbytes(body.len) }
	mut doc := jsondoc.parse(src) or {
		c.resp.status(400)
		c.resp.text('the body is not a JSON document')
		return
	}
	mut root := doc.root()
	reorder(mut root, k)
	c.resp.text(doc.encode())
	c.resp.set_header(.content_type, content_type_json)!
}
