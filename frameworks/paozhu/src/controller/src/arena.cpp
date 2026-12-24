#include "httppeer.h"
#include "static_mem_cache.hpp"
#include "http_mime.h"
#include "func.h"
#include "types/arena_json.h"
#include "json_reflect_headers.h"
#include "types/arena_json_view.h"

#include <asio/steady_timer.hpp>
#include <asio/this_coro.hpp>
#include <asio/use_awaitable.hpp>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <utility>
#include <vector>

namespace
{

std::vector<http::arena_item_t> load_dataset()
{
    // macOS 压测根目录只读：ARENA_DATASET 指路，缺省仍走容器内 /data 路径。
    const char *env = std::getenv("ARENA_DATASET");
    std::ifstream in(env && *env ? env : "/data/dataset.json", std::ios::binary);
    if (!in)
    {
        return {};
    }
    const std::string raw((std::istreambuf_iterator<char>(in)),
                          std::istreambuf_iterator<char>());
    std::vector<http::arena_item_t> items;
    http::json_decode(items, raw);
    return items;
}

// 全局一次解析 dataset.json，每个 worker 线程启动时拷贝一份独立副本。
// handler 内原地写 total（per-request，线程独占无竞争），指针直接入 rows。
static const std::vector<http::arena_item_t> &global_dataset()
{
    static const std::vector<http::arena_item_t> items = load_dataset();
    return items;
}

std::vector<http::arena_item_t> &dataset()
{
    thread_local std::vector<http::arena_item_t> items = global_dataset();
    return items;
}

long long body_number(const std::string &body)
{
    char buf[32];
    const std::size_t n = body.size() < sizeof(buf) - 1 ? body.size() : sizeof(buf) - 1;
    for (std::size_t i = 0; i < n; ++i)
    {
        buf[i] = body[i];
    }
    buf[n] = '\0';
    const char *p = buf;
    while (*p != '\0' && static_cast<unsigned char>(*p) <= ' ')
    {
        ++p;
    }
    char *end = nullptr;
    const long long value = std::strtoll(p, &end, 10);
    return end == p ? 0 : value;
}

// Raw (non-form, non-JSON) request bodies stay in peer->rawcontent while they
// fit in CONST_HTTP_RAW_POST_SIZE (2 MB, http_parse.cpp posttype 5); only larger
// ones are spilled to a temp file. Return the in-memory bytes when present,
// otherwise read the spilled file and unlink it right away. The benchmark's POST
// bodies are a few bytes, so the file branch is the >2 MB case.
std::string raw_body(const std::shared_ptr<http::httppeer> &peer)
{
    if (!peer->rawcontent.empty())
    {
        return peer->rawcontent;
    }
    const std::string path = peer->files["rawcontent"]["tempfile"].to_string();
    if (path.empty())
    {
        return {};
    }
    std::ifstream in(path, std::ios::binary);
    const std::string body((std::istreambuf_iterator<char>(in)),
                           std::istreambuf_iterator<char>());
    std::remove(path.c_str());
    return body;
}

}  // namespace

namespace http
{

//@urlpath(null,parse)
asio::awaitable<std::string> arena_parse(std::shared_ptr<httppeer> peer)
{
    peer->status(200);
    peer->type("text/plain");
    peer->output = "ok";
    co_return "";
}

//@urlpath(null,pipeline)
asio::awaitable<std::string> arena_pipeline(std::shared_ptr<httppeer> peer)
{
    peer->type("text/plain");
    peer->output = "ok";
    co_return "";
}

//@urlpath(null,echo)
asio::awaitable<std::string> arena_echo(std::shared_ptr<httppeer> peer)
{
    // Echo the raw request body byte-for-byte (8gbit profile). raw_body covers
    // both the in-memory fast path and the >2MB spilled file; chunked framing is
    // decoded by the parser into rawcontent. An empty body echoes as 200 empty.
    peer->type("application/octet-stream");
    peer->output = raw_body(peer);
    co_return "";
}

// HttpArena protocol-compliance route (h1/h2 suites).
// GET/HEAD: fixed text body >= 5 bytes (h2spec skips a flow-control test below 5).
// POST: byte-for-byte raw body echo, through the same parser API as /echo.
// OPTIONS: 200 with Allow; the core closes the connection if a body was sent
// rather than leave unread bytes that could be parsed as a second request.
//@urlpath(null,spec)
asio::awaitable<std::string> arena_spec(std::shared_ptr<httppeer> peer)
{
    peer->status(200);
    if (peer->method == static_cast<unsigned char>(HEAD_METHOD::HEAD) ||
        peer->method == static_cast<unsigned char>(HEAD_METHOD::GET))
    {
        peer->type("text/plain");
        peer->output = "spec ok";
    }
    else if (peer->method == static_cast<unsigned char>(HEAD_METHOD::POST))
    {
        peer->type("application/octet-stream");
        peer->output = raw_body(peer);
    }
    else if (peer->method == static_cast<unsigned char>(HEAD_METHOD::OPTIONS))
    {
        peer->set_header("Allow", "GET, HEAD, POST, OPTIONS");
        peer->type("text/plain");
        peer->output.clear();
    }
    co_return "";
}

// Header echo: one `Name: Value` line per received header, in any order/case.
// Read the body even though it is discarded, so POST bodies go through the
// normal parser path and any >2MB spilled temp file is cleaned up.
//@urlpath(null,spec/headers)
asio::awaitable<std::string> arena_spec_headers(std::shared_ptr<httppeer> peer)
{
    raw_body(peer);
    peer->status(200);
    peer->type("text/plain");
    std::string out;
    for (const auto &kv : peer->header)
    {
        out += kv.first;
        out += ": ";
        out += kv.second;
        out.push_back('\n');
    }
    peer->output = std::move(out);
    co_return "";
}

//@urlpath(null,baseline11)
asio::awaitable<std::string> arena_baseline11(std::shared_ptr<httppeer> peer)
{
    // get is parsed from the querystring at request time; sum every value.
    // is_object() guards as_object(), which would otherwise allocate on NIL.
    long long sum = 0;
    if (peer->get.is_object())
    {
        for (const auto &kv : peer->get.as_object())
        {
            sum += kv.second.to_int();
        }
    }
    if (peer->method == POST)
    {
        sum += body_number(raw_body(peer));
    }
    peer->type("text/plain");
    peer->output = std::to_string(sum);
    co_return "";
}

//@urlpath(null,baseline2)
asio::awaitable<std::string> arena_baseline2(std::shared_ptr<httppeer> peer)
{
    long long sum = 0;
    if (peer->get.is_object())
    {
        for (const auto &kv : peer->get.as_object())
        {
            sum += kv.second.to_int();
        }
    }
    peer->type("text/plain");
    peer->output = std::to_string(sum);
    co_return "";
}
// Reverse every array in the document and rotate each right by k places.
// Arrays of <2 elements stay unchanged. Objects keep their key order (free).
void rotate_arrays_recursive(obj_val &v, long long k)
{
    if (v.is_array())
    {
        auto &arr = v.as_array();
        const std::size_t n = arr.size();
        if (n >= 2)
        {
            // 与 ntex 完全同算法：split_at(k%n) + 左右两段各自 reverse
            const std::size_t shift = static_cast<std::size_t>(k % static_cast<long long>(n));
            std::reverse(arr.begin(), arr.begin() + shift);
            std::reverse(arr.begin() + shift, arr.end());
        }
        for (auto &elem : arr)
            rotate_arrays_recursive(elem, k);
    }
    else if (v.is_object())
    {
        auto &obj = v.as_object();
        for (auto &kv : obj)
            rotate_arrays_recursive(kv.second, k);
    }
    else if (v.is_double_zero())
    {
        // 0.0 / -0.0 → 整数 0，保持最小表示
        v = 0LL;
    }
}

// Unified /json route handling both HttpArena round-trip and techempower dataset.
// paozhu_pre strips /:count from json/:count, so both registrations collapse to
// the same /json key; keep one handler and dispatch by method + path.
//
//   POST /json?k=<k>  → HttpArena round-trip: framework auto-parses body into
//                        peer->json, reverse every array at every depth, rotate
//                        each right by k, serialize back.
//   GET  /json/<count>?m=<m>  → techempower: slice the static dataset by count
//                        (pathinfos[1]), compute total = price * qty * m.
//@urlpath(null,json)
asio::awaitable<std::string> arena_json(std::shared_ptr<httppeer> peer)
{
    // ── Dispatch by path: no count segment → HttpArena round-trip ────
    if (peer->pathinfos.size() == 1)
    {
        // Framework 不再自动 parse json，handler 自己从 raw content 解析。
        // Framework skips json parse; handler does from raw body.
        if (peer->rawcontent.empty())
        {
            peer->status(400);
            peer->type("application/json");
            peer->output = "{}";
            co_return "";
        }
        const long long k = peer->get["k"].to_int();

       
        try { peer->json.from_json(peer->rawcontent); }
        catch (...)
        {
            peer->status(400);
            peer->type("application/json");
            peer->output = "{}";
            co_return "";
        }

        // 根节点必须是 object 或 array（HttpArena /json 契约）
        if (!peer->json.is_object() && !peer->json.is_array())
        {
            peer->status(400);
            peer->type("application/json");
            peer->output = "{}";
            co_return "";
        }

        rotate_arrays_recursive(peer->json, k);

        peer->type("application/json");
        peer->output.clear();
        peer->output.reserve(peer->rawcontent.size());
        peer->json.to_json_uncode(peer->output);
        co_return "";
    }

    // ── GET (or other): techempower dataset by count from path segment ───
    auto &items = dataset();
    // pathinfos = ["json", "50"] for GET /json/50; segment [1] holds the count.
    long long count = 0;
    if (peer->pathinfos.size() >= 2)
    {
        const std::string_view seg = peer->pathinfos[1];
        for (char c : seg)
        {
            if (c < '0' || c > '9')
            {
                count = 0;
                break;
            }
            count = count * 10 + (c - '0');
        }
    }
    const obj_val &g           = peer->get;
    const long long multiplier = g["m"].is_null() ? 1 : g["m"].to_int();

    peer->type("application/json");
    if (items.empty() || count < 1 || count > static_cast<long long>(items.size()))
    {
        peer->status(400);
        peer->output = "{}";
        co_return "";
    }

    // thread-local response struct: each worker thread owns its own copy,
    // pointers point directly into thread_local dataset items.
    thread_local http::arena_response_out_t rows;
    rows.items.clear();
    rows.items.reserve(static_cast<std::size_t>(count));
    rows.count = static_cast<int>(count);
    for (long long i = 0; i < count; ++i)
    {
        auto &b = items[static_cast<std::size_t>(i)];
        b.total = static_cast<long long>(b.price) * b.quantity * multiplier;
        rows.items.emplace_back(&b);
    }

    // 压缩交给框架动态收口（http1loop / http2_compress_output）：
    // br 走 PAOZHU_BROTLI_DYNAMIC_QUALITY 档，gzip 走 Z_DEFAULT_COMPRESSION，
    // content_type 已在 application/json 白名单内，>100 字节自动压并置 peer->compress。
    http::json_encode(peer->output, rows, false);

    co_return "";
}

//@urlpath(null,delay/:ms)
asio::awaitable<std::string> arena_delay(std::shared_ptr<httppeer> peer)
{
    // /delay/:ms — 直接 obj_val::to_int()，不用先 to_string 再 strtoll。
    long long ms = peer->get["ms"].to_int();
    if (ms < 0) ms = 0;
    if (ms > 5000) ms = 5000;

    // One timer per request, suspended on the coroutine's own executor. The
    // async profile holds 32K connections, so a blocking sleep here would
    // exhaust the io threads long before the first response is written.
    if (ms > 0)
    {
        auto executor       = co_await asio::this_coro::executor;
        asio::steady_timer timer(executor);
        timer.expires_after(std::chrono::milliseconds(ms));
        co_await timer.async_wait(asio::use_awaitable);
    }

    peer->type("text/plain");
    peer->output = peer->get["ms"].to_string();
    co_return "";
}

// 目录预压缩入口：硬编码 /data/static（与 server.conf wwwpath 对齐），
// 递归扫描源旁 .br/.gz 优先、没有则进程内现压 gzip + brotli，
// 结果只落 temp/statichtml L2，不挂 L1 内存缓存。
// 典型用法：部署后手动 POST /try_compressed，把静态资源 L2 先铺好再放流量。
// Pre-compress /data/static: prefer source-side siblings, compress in-process
// as fallback. Results land only in L2 disk cache, no L1 memory.
//@urlpath(null,try_compressed)
asio::awaitable<std::string> arena_try_compressed(std::shared_ptr<httppeer> peer)
{
    peer->type("text/plain");
    // see frameworks/actix/src/main.rs L401
    const std::size_t n = http::try_compressed("/data/static");
    peer->output = "try_compressed /data/static files=" + std::to_string(n);
    co_return "";
}

}  // namespace http
