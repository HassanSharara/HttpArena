#include "endpoints.hpp"
#include "benchmark.pb.h"

#include <arpa/inet.h>
#include <cstring>
#include <utility>

namespace arena {
http::response get_sum(const http::request& request) {
    if (!request.headers.get("content-type").starts_with("application/grpc"))
        return http::text("Expected application/grpc", 415);

    // gRPC unary envelope: an identity flag and a network-order message size.
    const auto& body = request.body;
    benchmark::SumRequest input;
    std::uint32_t size = 0;
    if (body.size() >= 5) std::memcpy(&size, body.data() + 1, sizeof(size));
    if (body.size() < 5 || body.front() != 0 || ntohl(size) != body.size() - 5 ||
        !input.ParseFromArray(body.data() + 5, static_cast<int>(body.size() - 5))) {
        return {.content_type = "application/grpc", .trailers = {{"grpc-status", "3"}}};
    }
    benchmark::SumReply reply;
    reply.set_result(static_cast<std::int32_t>(std::int64_t(input.a()) + input.b()));
    const auto length = reply.ByteSizeLong();
    std::string payload(5 + length, '\0');
    size = htonl(static_cast<std::uint32_t>(length));
    std::memcpy(payload.data() + 1, &size, sizeof(size));
    if (!reply.SerializeToArray(payload.data() + 5, static_cast<int>(length)))
        return {.content_type = "application/grpc", .trailers = {{"grpc-status", "13"}}};
    return {.body = std::move(payload), .content_type = "application/grpc", .trailers = {{"grpc-status", "0"}}};
}
} // namespace arena
