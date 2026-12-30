#include <pace/websocket/tunneled.hpp>
#include "endpoints.hpp"

#include <array>
#include <chrono>
#include <iostream>
#include <span>
#include <stdexcept>
#include <string>
#include <utility>

#include <sched.h>

namespace arena
{
namespace ws = pace::websocket;

static http::response sum(const http::request& request)
{
    auto a = parameter(request.target, "a");
    auto b = parameter(request.target, "b");
    auto c = request.method == "POST" ? integer(request.body) : std::optional<int>(0);
    if (!a || !b || !c)
    {
        return http::text("Invalid summand", 400);
    }
    return {.body = std::to_string(std::int64_t(*a) + *b + *c), .content_type = "text/plain"};
}

static pace::task<http::response> delay(const http::request& request)
{
    auto ms = integer(request.path_param("ms"));
    if (!ms || *ms < 0 || *ms > 60000)
    {
        co_return http::text("Invalid delay", 400);
    }
    if (*ms != 0)
    {
        co_await pace::sleep_for(std::chrono::milliseconds(*ms));
    }
    co_return http::response{.body = std::to_string(*ms), .content_type = "text/plain"};
}

static pace::task<void> echo_ws(ws::tunneled_stream& stream)
{
    std::array<ws::message, 16> slots;
    while (auto count = co_await stream.receive_batch(slots))
    {
        co_await stream.send_batch(std::span(slots).first(count));
    }
}

static void make_routes(http::app& app)
{
    app.get("/baseline11", sum);
    app.post("/baseline11", sum);
    app.get("/baseline2", sum);
    app.get("/delay/:ms", delay);
    app.post(
        "/echo",
        [](http::request request)
        { return http::response{.body = std::move(request.body), .content_type = "application/octet-stream"}; }
    );
    app.get("/ws", ws::accept_handler(echo_ws));
    app.post("/benchmark.BenchmarkService/GetSum", get_sum);
    app.get("/static/*", asset);
    app.head("/static/*", asset);
    add_json_routes(app);
}

std::array<int, CPU_SETSIZE> allowed{};

void prepare_worker(std::size_t index)
{
    cpu_set_t mask;
    CPU_ZERO(&mask);
    CPU_SET(allowed.at(index), &mask);
    if (sched_setaffinity(0, sizeof(mask), &mask) != 0)
    {
        throw std::runtime_error("sched_setaffinity failed");
    }
    initialize_json();
}

void run()
{
    cpu_set_t cpus;
    if (sched_getaffinity(0, sizeof(cpus), &cpus) != 0)
    {
        throw std::runtime_error("sched_getaffinity failed");
    }
    std::size_t workers = 0;
    for (int cpu = 0; cpu < CPU_SETSIZE; ++cpu)
    {
        if (CPU_ISSET(cpu, &cpus))
        {
            allowed[workers++] = cpu;
        }
    }

    http::app app;
    make_routes(app);
    constexpr std::size_t keep_alive = 10'000'000;
    http::listen_options plain;
    plain.tcp.backlog = 8192;
    plain.family = http::listen_family::ipv4;
    plain.http1.bounds.max_requests_per_connection = keep_alive;
    plain.http2.bounds.max_requests_per_connection = keep_alive;
    plain.rebalance_http1 = true;
    app.listen({"0.0.0.0", 8080}, plain);
    app.listen({"0.0.0.0", 8082}, plain);

    app.certificate("/certs/server.crt", "/certs/server.key");
    http::tls_listen_options secure;
    secure.tcp = plain.tcp;
    secure.family = plain.family;
    secure.http1 = plain.http1;
    secure.http2 = plain.http2;
    app.listen_tls({"0.0.0.0", 8081}, secure);
    auto& h3 = secure.http3.emplace();
    h3.alt_svc_max_age.reset();
    h3.balance_initial = true;
    auto& limits = h3.server.bounds;
    limits.max_requests_per_connection = keep_alive;
    limits.max_concurrent_streams = limits.max_concurrent_handlers = h3.transport.initial_max_streams_bidi;
    app.listen_tls({"0.0.0.0", 8443}, secure);
    app.run({.workers = workers, .on_worker_start = prepare_worker});
}
} // namespace arena

int main()
{
    try
    {
        arena::run();
    }
    catch (const std::exception& e)
    {
        std::cerr << "PACE: " << e.what() << '\n';
        return 1;
    }
}
