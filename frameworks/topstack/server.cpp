#include "picohttpparser.h"
#include "yyjson.h"
#include <bit>
#include <charconv>
#include <cstring>
#include <memory>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <queue>
#include <string_view>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <topstack/parallel.hpp>
#include <topstack/queue.hpp>
#include <topstack/scratch.hpp>
#include <topstack/slot_pool.hpp>
#include <unistd.h>
using namespace std;
using namespace std::chrono;
using Clock = steady_clock;
using SV = string_view;
namespace ts = topstack;

static int checked(int r) {
  if (r < 0) {
    perror("server");
    exit(1);
  }
  return r;
}
#include "buffer.hpp"
#include "reactor.hpp"
#include "tls.hpp"
static bool same(SV a, SV b) {
  return a.size() == b.size() && !strncasecmp(a.data(), b.data(), a.size());
}
template <class T> bool number(SV s, T &v) {
  if (s.empty())
    return false;
  auto [p, e] = from_chars(s.begin(), s.end(), v);
  return e == errc() && p == s.end();
}
static SV param(SV q, SV key) {
  while (!q.empty()) {
    auto t = q.find('&');
    auto pair = q.substr(0, t);
    if (pair.starts_with(key))
      return pair.substr(key.size());
    if (t == SV::npos)
      break;
    q.remove_prefix(t + 1);
  }
  return {};
}

// Both documents and the writer's temporary storage die together. The only
// bytes retained by an asynchronous send are in the connection's own buffer.
static void *allocate(void *ctx, size_t n) {
  return static_cast<ts::Scratch *>(ctx)->alloc(n);
}
static void *grow(void *ctx, void *old, size_t before, size_t after) {
  auto p = allocate(ctx, after);
  if (p && old)
    memcpy(p, old, min(before, after));
  return p;
}
static yyjson_mut_val *transform(yyjson_mut_doc *d, yyjson_val *v, unsigned k,
                                 unsigned depth = 0) {
  if (depth > 64)
    return nullptr;
  size_t i, n;
  yyjson_val *key, *elem;
  if (yyjson_is_arr(v)) {
    auto a = yyjson_mut_arr(d);
    yyjson_arr_foreach(v, i, n, elem) {
      if (!yyjson_mut_arr_prepend(a, transform(d, elem, k, depth + 1)))
        return nullptr;
    }
    if (n > 1)
      yyjson_mut_arr_rotate(a, (n - k % n) % n);
    return a;
  }
  if (yyjson_is_obj(v)) {
    auto o = yyjson_mut_obj(d);
    yyjson_obj_foreach(v, i, n, key, elem) {
      if (!yyjson_mut_obj_add(o, yyjson_val_mut_copy(d, key),
                              transform(d, elem, k, depth + 1)))
        return nullptr;
    }
    return o;
  }
  return yyjson_val_mut_copy(d, v);
}
struct Connection {
  int fd = -1;
  bool closing = false, dead = false;
  unsigned interest = EPOLLIN;
  Clock::time_point due{};
  Bytes<128> input;
  Bytes<96> output;
  SSL *tls = nullptr;
  size_t sent = 0;
  void respond(SV body, bool json = false, SV status = "200 OK",
               bool binary = false) {
    output.clear();
    output += "HTTP/1.1 ";
    output += status;
    output += binary ? "\r\nContent-Type: application/octet-stream"
              : json ? "\r\nContent-Type: application/json"
                     : "\r\nContent-Type: text/plain";
    if (closing)
      output += "\r\nConnection: close";
    output += "\r\nContent-Length: ";
    char buf[32];
    output += SV(buf, to_chars(buf, buf + sizeof buf, body.size()).ptr);
    output += "\r\n\r\n";
    output += body;
  }
  void integer(long long value) {
    char buf[32];
    respond(SV(buf, to_chars(buf, buf + sizeof buf, value).ptr));
  }
  void listItems(SV count, SV multiplier) {
    unsigned limit, m;
    auto source = yyjson_doc_get_root(dataset);
    if (!number(count, limit) || !number(multiplier, m) ||
        limit > yyjson_arr_size(source))
      return bad();
    ts::Scratch scratch;
    yyjson_alc alloc{allocate, grow, [](void *, void *) {}, &scratch};
    auto d = yyjson_mut_doc_new(&alloc);
    if (!d)
      return bad();
    auto obj = yyjson_mut_obj(d), items = yyjson_mut_arr(d);
    if (!obj || !items || !yyjson_mut_obj_add_val(d, obj, "items", items) ||
        !yyjson_mut_obj_add_uint(d, obj, "count", limit))
      return bad();
    yyjson_mut_doc_set_root(d, obj);
    size_t i, n;
    yyjson_val *src;
    yyjson_arr_foreach(source, i, n, src) {
      if (i == limit)
        break;
      auto price = yyjson_get_uint(yyjson_obj_get(src, "price"));
      auto qty = yyjson_get_uint(yyjson_obj_get(src, "quantity"));
      uint64_t total;
      auto item = yyjson_val_mut_copy(d, src);
      if (!item || __builtin_mul_overflow(price, qty, &total) ||
          __builtin_mul_overflow(total, m, &total) ||
          !yyjson_mut_obj_add_uint(d, item, "total", total) ||
          !yyjson_mut_arr_append(items, item))
        return bad();
    }
    size_t length;
    auto data = yyjson_mut_write_opts(d, 0, &alloc, &length, nullptr);
    if (!data)
      return bad();
    respond({data, length}, true);
  }
  void bad() {
    closing = true;
    respond("bad request", false, "400 Bad Request");
  }
  void route(SV method, SV target, SV body) {
    auto sep = target.find('?');
    auto path = target.substr(0, sep);
    auto q = sep == SV::npos ? SV{} : target.substr(sep + 1);
    if (method == "POST" && path == "/echo")
      return respond(body, false, "200 OK", true);
    if (method == "GET" && path.starts_with("/json/"))
      return listItems(path.substr(6), param(q, "m="));
    if (path == "/baseline11" && (method == "GET" || method == "POST")) {
      long long a, b, c = 0, sum;
      if (!number(param(q, "a="), a) || !number(param(q, "b="), b) ||
          (method == "POST" && !number(body, c)) ||
          __builtin_add_overflow(a, b, &sum) ||
          __builtin_add_overflow(sum, c, &sum))
        return bad();
      return integer(sum);
    }
    if (method == "GET" && path.starts_with("/delay/")) {
      unsigned ms;
      if (!number(path.substr(7), ms))
        return bad();
      if (ms)
        due = Clock::now() + milliseconds(ms);
      return integer(ms);
    }
    if (method == "POST" && path == "/json") {
      unsigned k;
      if (!number(param(q, "k="), k) || k > 999999999 || body.empty())
        return bad();
      ts::Scratch scratch;
      yyjson_alc alc{allocate, grow, [](void *, void *) {}, &scratch};
      auto in = yyjson_read_opts(const_cast<char *>(body.data()), body.size(),
                                 0, &alc, nullptr);
      if (!in)
        return bad();
      auto d = yyjson_mut_doc_new(&alc);
      if (!d)
        return bad();
      auto root = transform(d, yyjson_doc_get_root(in), k);
      if (!root)
        return bad();
      yyjson_mut_doc_set_root(d, root);
      size_t n;
      auto data = yyjson_mut_write_opts(d, 0, &alc, &n, nullptr);
      if (!data)
        return bad();
      return respond({data, n}, true);
    }
    respond("missing", false, "404 Not Found");
  }
  // Consume exactly one message. Leave incomplete bytes untouched.
  void parse() {
    phr_header headers[96];
    size_t count = 96, ml, tl;
    const char *m, *t;
    int version;
    int h = phr_parse_request(input.data(), input.size(), &m, &ml, &t, &tl,
                              &version, headers, &count, 0);
    if (h == -2 && input.size() < 32768)
      return;
    if (h < 0 || h > 32768 || version != 1)
      return bad();
    size_t len = 0;
    bool chunk = false, haslen = false, closeAfter = false;
    for (size_t i = 0; i < count; i++) {
      auto &x = headers[i];
      if (!x.name)
        return bad();
      SV name(x.name, x.name_len), val(x.value, x.value_len);
      if (same(name, "Content-Length")) {
        if (haslen || !number(val, len) || len > 1048576)
          return bad();
        haslen = true;
      } else if (same(name, "Transfer-Encoding")) {
        if (chunk || !same(val, "chunked"))
          return bad();
        chunk = true;
      } else if (same(name, "Connection") && same(val, "close"))
        closeAfter = true;
    }
    SV body = SV(input).substr(h);
    size_t used = h + len;
    ts::Scratch frame;
    if (chunk) {
      if (haslen)
        return bad();
      auto decoded = static_cast<char *>(frame.alloc(body.size() + 1));
      if (!decoded)
        return bad();
      memcpy(decoded, body.data(), body.size());
      phr_chunked_decoder decoder{};
      decoder.consume_trailer = 1;
      len = body.size();
      auto remaining = phr_decode_chunked(&decoder, decoded, &len);
      if (remaining == -2)
        return;
      if (remaining < 0 || len > 1048576)
        return bad();
      used = input.size() - remaining;
      body = SV(decoded, len);
    } else if (body.size() < len)
      return;
    closing = closeAfter;
    route({m, ml}, {t, tl}, body.substr(0, len));
    input.consume(used);
  }
  void blocked(int rc, unsigned normal) {
    if (tls) {
      int error = SSL_get_error(tls, rc);
      if (error == SSL_ERROR_WANT_READ) {
        interest = EPOLLIN;
        return;
      }
      if (error == SSL_ERROR_WANT_WRITE) {
        interest = EPOLLOUT;
        return;
      }
    } else if (rc < 0 && (errno == EAGAIN || errno == EINTR)) {
      interest = normal;
      return;
    }
    dead = true;
  }
  void service(unsigned events) {
    if (events & (EPOLLERR | EPOLLHUP)) {
      dead = true;
      return;
    }
    bool readNow = output.empty();
    for (;;) {
      if (readNow) {
        char buf[16384];
        if (tls)
          ERR_clear_error();
        int n =
            tls ? SSL_read(tls, buf, sizeof buf) : recv(fd, buf, sizeof buf, 0);
        if (n <= 0)
          return blocked(n, EPOLLIN);
        input.append(buf, n);
        readNow = false;
        if (input.size() > 2097152)
          bad();
      }
      if (output.empty()) {
        interest = EPOLLIN;
        if (!input.empty())
          parse();
        if (due != Clock::time_point{})
          return;
        if (output.empty()) {
          if (tls && SSL_pending(tls) > 0) {
            readNow = true;
            continue;
          }
          return;
        }
      }
      const char *ptr = output.data() + sent;
      int len = output.size() - sent;
      if (tls)
        ERR_clear_error();
      int n = tls ? SSL_write(tls, ptr, len) : send(fd, ptr, len, MSG_NOSIGNAL);
      if (n <= 0)
        return blocked(n, EPOLLOUT);
      sent += n;
      if (sent < output.size()) {
        interest = EPOLLOUT;
        return;
      }
      if (closing) {
        dead = true;
        return;
      }
      sent = 0;
      output.clear();
    }
  }
};
int listener(int port = 8080) {
  int fd = checked(socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK, 0)), on = 1;
  for (int opt : {SO_REUSEADDR, SO_REUSEPORT})
    checked(setsockopt(fd, SOL_SOCKET, opt, &on, sizeof on));
  checked(setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof on));
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_port = htons(port);
  checked(bind(fd, (sockaddr *)&addr, sizeof addr));
  checked(listen(fd, 8192));
  return fd;
}
struct Inbox {
  ts::Queue<int> sockets{8192};
  int wake = checked(eventfd(0, EFD_NONBLOCK));
};
struct Ready {
  unsigned index, events, previous;
};
static bool useRing = false, pin = true;
static int cpuList[CPU_SETSIZE];
void run(int worker, bool batch, Inbox *inbox = nullptr) {
  if (pin) {
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(cpuList[worker], &set);
    checked(sched_setaffinity(0, sizeof set, &set));
  }
  Reactor io(useRing);
  int source = inbox ? inbox->wake : listener(), secure = listener(8081);
  constexpr unsigned acceptKey = ~0u, secureKey = acceptKey - 1;
  io.watch(source, acceptKey, EPOLLIN);
  io.watch(secure, secureKey, EPOLLIN);
  Blocks pool;
  ts::SlotPool<int> ids;
  ts::GrowBuf<Connection> clients;
  using Alarm = pair<Clock::time_point, unsigned>;
  priority_queue<Alarm, vector<Alarm>, greater<Alarm>> timers;
  auto add = [&](int fd, bool encrypted = false) {
    size_t id = ids.make_index(fd);
    if (id >= secureKey || (id == clients.size() && !clients.push())) {
      if (id < secureKey)
        ids.free_index(id);
      close(fd);
      return;
    }
    auto &c = clients[id];
    c.fd = fd;
    // A team can migrate work between threads. Only single-owner loops borrow
    // blocks.
    if (!batch || inbox)
      c.input.pool = c.output.pool = &pool;
    if (encrypted) {
      c.tls = SSL_new(context);
      if (!c.tls || SSL_set_fd(c.tls, fd) != 1) {
        SSL_free(c.tls);
        close(fd);
        c = Connection{};
        ids.free_index(id);
        return;
      }
      SSL_set_accept_state(c.tls);
    }
    io.watch(fd, id, EPOLLIN);
  };
  epoll_event events[2048];
  Ready work[4096];
  while (true) {
    int timeout =
        timers.empty()
            ? -1
            : int(clamp<long long>(
                  ceil<milliseconds>(timers.top().first - Clock::now()).count(),
                  0, 60000));
    int count = io.wait(events, 2048, timeout);
    if (count < 0 && errno == EINTR)
      continue;
    checked(count);
    size_t n = 0;
    for (int j = 0; j < count; j++) {
      unsigned id = events[j].data.u32;
      if (id < secureKey) {
        work[n++] = {id, events[j].events, clients[id].interest};
        continue;
      }
      int active = id == secureKey ? secure : source;
      if (inbox && id == acceptKey) {
        eventfd_t value;
        eventfd_read(source, &value);
        int fd;
        while (inbox->sockets.try_pop(fd))
          add(fd);
      } else
        for (int k = 0; k < 256; k++) {
          int fd = accept4(active, nullptr, nullptr, SOCK_NONBLOCK);
          if (fd < 0)
            break;
          add(fd, id == secureKey);
        }
      if (io.oneshot)
        io.watch(active, id, EPOLLIN);
    }
    auto now = Clock::now();
    while (n < 4096 && !timers.empty() && timers.top().first <= now) {
      unsigned id = timers.top().second;
      timers.pop();
      clients[id].due = {};
      work[n++] = {id, EPOLLOUT, 0};
    }
    // Every socket is either registered or parked in the timer heap.
    // Structural changes wait for all owners to finish the current batch.
    if (batch)
      ts::update_all(
          clients, n,
          [&](size_t i, ts::Changes<unsigned> &change) {
            change(work[i].index, work[i].events);
          },
          [](Connection &c, unsigned mask) { c.service(mask); });
    else
      for (size_t i = 0; i < n; i++)
        clients[work[i].index].service(work[i].events);
    for (size_t i = 0; i < n; i++) {
      auto [id, mask, prev] = work[i];
      auto &c = clients[id];
      if (c.dead) {
        if (c.tls) {
          SSL_shutdown(c.tls);
          SSL_free(c.tls);
        }
        c.input.release();
        c.output.release();
        close(c.fd);
        c = Connection{};
        ids.free_index(id);
      } else if (c.due != Clock::time_point{}) {
        if (prev)
          io.park(c.fd);
        timers.emplace(c.due, id);
      } else if (io.oneshot || prev != c.interest)
        io.watch(c.fd, id, c.interest, prev ? EPOLL_CTL_MOD : EPOLL_CTL_ADD);
    }
  }
}
int main(int argc, char **argv) {
  cpu_set_t cpus;
  checked(sched_getaffinity(0, sizeof cpus, &cpus));
  int n = argc > 2 ? atoi(argv[2]) : CPU_COUNT(&cpus);
  if (n < 1 || n > 256 || n > CPU_COUNT(&cpus))
    return 2;
  int at = 0;
  for (int i = 0; i < CPU_SETSIZE; ++i)
    if (CPU_ISSET(i, &cpus))
      cpuList[at++] = i;
  SV mode = argc > 1 ? argv[1] : "local";
  SV backend = argc > 3 ? argv[3] : "epoll";
  if (backend != "epoll" && backend != "uring")
    return 2;
  useRing = backend == "uring";
  pin = argc <= 4 || SV(argv[4]) != "unpinned";
  if (mode == "update")
    pin = false;
  initTLS();
  if (mode == "update") {
    ts::set_parallel_threads(n);
    run(0, true);
  } else if (mode == "direct") {
    for (int i = 1; i < n; i++)
      thread(run, i, false, nullptr).detach();
    run(0, false);
  } else if (mode == "queue" || mode == "local") {
    if (mode == "local")
      ts::set_parallel_threads(1);
    int fd = listener();
    auto boxes = make_unique<Inbox[]>(n);
    for (int i = 0; i < n; i++)
      thread(run, i, mode == "local", &boxes[i]).detach();
    int ep = checked(epoll_create1(0));
    epoll_event e{};
    e.events = EPOLLIN;
    checked(epoll_ctl(ep, EPOLL_CTL_ADD, fd, &e));
    unsigned next = 0;
    while (true) {
      if (epoll_wait(ep, &e, 1, -1) < 0 && errno == EINTR)
        continue;
      for (;;) {
        int client = accept4(fd, nullptr, nullptr, SOCK_NONBLOCK);
        if (client < 0)
          break;
        auto &box = boxes[next++ % n];
        if (!box.sockets.try_push(client)) {
          close(client);
          continue;
        }
        while (eventfd_write(box.wake, 1) < 0 && errno == EINTR) {
        }
      }
    }
  } else
    return 2;
}
