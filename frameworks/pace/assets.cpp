#include "endpoints.hpp"

#include <pace/gateway/services.hpp>

#include <strings.h>
#include <string>
#include <utility>

namespace arena {
namespace {
std::string_view trim(std::string_view text) {
    auto start = text.find_first_not_of(" \t");
    if (start == text.npos) return {};
    return text.substr(start, text.find_last_not_of(" \t") - start + 1);
}

std::string_view media_type(std::string_view path) {
    if (path.ends_with(".js")) return "text/javascript";
    if (path.ends_with(".css")) return "text/css";
    if (path.ends_with(".html")) return "text/html";
    if (path.ends_with(".svg")) return "image/svg+xml";
    if (path.ends_with(".json")) return "application/json";
    return {};
}
} // namespace

double quality(std::string_view encodings, std::string_view coding) {
    double wildcard = 0;
    while (!encodings.empty()) {
        auto end = encodings.find(',');
        auto entry = encodings.substr(0, end);
        auto semi = entry.find(';');
        auto name = trim(entry.substr(0, semi));
        double q = 1;
        if (semi != entry.npos) {
            auto parameter = trim(entry.substr(semi + 1));
            if (!parameter.starts_with("q=") && !parameter.starts_with("Q=")) return 0;
            parameter.remove_prefix(2);
            auto last = parameter.data() + parameter.size();
            auto [p, ec] = std::from_chars(parameter.data(), last, q);
            if (ec != std::errc{} || p != last || !(q >= 0 && q <= 1)) q = 0;
        }
        if (name.size() == coding.size() && strncasecmp(name.data(), coding.data(), name.size()) == 0)
            return q;
        if (name == "*") wildcard = q;
        if (end == encodings.npos) break;
        encodings.remove_prefix(end + 1);
    }
    return wildcard;
}

// Keep all file access, range handling and validators in PACE. The mounted
// directory includes precompressed siblings for text assets. PACE checks the
// current file identity on each cache hit.
pace::task<http::response> asset(http::request request) {
    static const pace::gateway::static_files files(
        "/static", "/data/static",
        {.cache = {.max_bytes = 32 * 1024 * 1024, .max_entries = 256}, .revalidate = true,
         .share_cached_body = true});
    auto path = std::string_view(request.target).substr(0, request.target.find('?'));
    auto type = media_type(path);
    bool webp = path.ends_with(".webp");
    if (!type.empty() && request.headers.get("range").empty()) {
        auto accepted = request.headers.get("accept-encoding");
        auto br = quality(accepted, "br");
        auto gz = quality(accepted, "gzip");
        if (br > 0 || gz > 0) {
            auto variant = request;
            variant.target.insert(path.size(), br >= gz ? ".br" : ".gz");
            auto result = co_await files(std::move(variant));
            if (result.status == 200 || result.status == 304) {
                result.content_type = type;
                result.headers.push_back({"content-encoding", br >= gz ? "br" : "gzip"});
                result.headers.push_back({"vary", "Accept-Encoding"});
                co_return result;
            }
        }
    }
    auto result = co_await files(std::move(request));
    if (webp && result.status == 200) result.content_type = "image/webp";
    if (!type.empty()) result.headers.push_back({"vary", "Accept-Encoding"});
    co_return result;
}
} // namespace arena
