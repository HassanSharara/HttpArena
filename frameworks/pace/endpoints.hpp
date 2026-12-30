#pragma once

#include <pace/http/app.hpp>

#include <charconv>
#include <cstdint>
#include <optional>
#include <string_view>

namespace arena
{
namespace http = pace::http;

inline std::optional<int> integer(std::string_view value)
{
    if (value.empty())
    {
        return {};
    }
    int number;
    auto end = value.data() + value.size();
    auto [p, ec] = std::from_chars(value.data(), end, number);
    if (ec != std::errc{} || p != end)
    {
        return {};
    }
    return number;
}

inline std::optional<int> parameter(std::string_view target, std::string_view key)
{
    auto pos = target.find('?');
    while (pos != target.npos)
    {
        target.remove_prefix(pos + 1);
        pos = target.find('&');
        auto pair = target.substr(0, pos);
        auto eq = pair.find('=');
        if (eq != pair.npos && pair.substr(0, eq) == key)
        {
            return integer(pair.substr(eq + 1));
        }
    }
    return {};
}

double quality(std::string_view encodings, std::string_view coding);
pace::task<http::response> asset(http::request request);
void initialize_json();
void add_json_routes(http::app& app);
http::response get_sum(const http::request& request);
} // namespace arena
