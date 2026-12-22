//                              _       _
//                           __| | ___ | |__   __ _
//                          / _` |/ _ \| '_ \ / _` |
//                         | (_| | (_) | |_) | (_| |
//                          \__,_|\___/|_.__/ \__,_|
//
//                              Apache License
//                        Version 2.0, January 2004
//                     http://www.apache.org/licenses/LICENSE-2.0
//
// Copyright 2025 martianLabs
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
// implied. See the License for the specific language governing
// permissions and limitations under the License.

#include <algorithm>
#include <array>
#include <charconv>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <future>
#include <iostream>
#include <iterator>
#include <limits>
#include <map>
#include <memory>
#include <span>
#include <string>
#include <string_view>
#include <system_error>
#include <thread>
#include <utility>
#include <vector>

#if defined(__linux__)
#include <sched.h>
#endif

#ifndef DOBA_HTTPARENA_FULL
#define DOBA_HTTPARENA_FULL 1
#endif

#if DOBA_HTTPARENA_FULL
#include <libdeflate.h>

#include <glaze/glaze.hpp>

#include "https_server.h"
#include "protocol/http/v11/static_file_server.h"
#include "transport/tls.h"
#endif

#include "common/reader.h"
#include "common/task.h"
#include "http_server.h"
#include "protocol/http/common/helpers.h"

using martianlabs::doba::http_server;
using namespace martianlabs::doba::protocol::http::v11;

namespace {
namespace common = martianlabs::doba::common;
using martianlabs::doba::protocol::http::helpers;

#if DOBA_HTTPARENA_FULL
#ifndef DOBA_HTTPARENA_GZIP_LEVEL
#define DOBA_HTTPARENA_GZIP_LEVEL 1
#endif
static_assert(DOBA_HTTPARENA_GZIP_LEVEL >= 1 &&
              DOBA_HTTPARENA_GZIP_LEVEL <= 12);

// Store extension fields as parsed values, never as cached JSON fragments.
using json_fields = std::map<std::string, glz::generic_u64, std::less<>>;

// +===========================================================================+
// | [>] dataset_rating                                             ( struct ) |
// +---------------------------------------------------------------------------+
struct dataset_rating {
  std::int64_t score{}, count{};
  json_fields extra;
  // +=========================================================================+
  // | [>] glaze                                                    ( struct ) |
  // +-------------------------------------------------------------------------+
  struct glaze {
    using T = dataset_rating;
    static constexpr auto value =
        glz::object("score", &T::score, "count", &T::count);
    static constexpr auto unknown_read = &T::extra;
    static constexpr auto unknown_write = &T::extra;
  };
};

// +===========================================================================+
// | [>] dataset_item                                               ( struct ) |
// +---------------------------------------------------------------------------+
struct dataset_item {
  std::int64_t id{};
  std::string name, category;
  std::int64_t price{}, quantity{};
  bool active{};
  std::vector<std::string> tags;
  dataset_rating rating;
  json_fields extra;
  // +=========================================================================+
  // | [>] glaze                                                    ( struct ) |
  // +-------------------------------------------------------------------------+
  struct glaze {
    using T = dataset_item;
    static constexpr auto value =
        glz::object("id", &T::id, "name", &T::name, "category", &T::category,
                    "price", &T::price, "quantity", &T::quantity, "active",
                    &T::active, "tags", &T::tags, "rating", &T::rating);
    static constexpr auto unknown_read = &T::extra;
    static constexpr auto unknown_write = &T::extra;
  };
};

// +===========================================================================+
// | [>] processed_item                                             ( struct ) |
// +---------------------------------------------------------------------------+
struct processed_item {
  std::int64_t id{};
  std::string_view name, category;
  std::int64_t price{}, quantity{};
  bool active{};
  std::span<const std::string> tags;
  const dataset_rating* rating{};
  std::int64_t total{};
  const json_fields* extra{};
  // +=========================================================================+
  // | [>] extensions                                               ( public ) |
  // +-------------------------------------------------------------------------+
  const json_fields& extensions() const { return *extra; }
  // +=========================================================================+
  // | [>] glaze                                                    ( struct ) |
  // +-------------------------------------------------------------------------+
  struct glaze {
    using T = processed_item;
    static constexpr auto value = glz::object(
        "id", &T::id, "name", &T::name, "category", &T::category, "price",
        &T::price, "quantity", &T::quantity, "active", &T::active, "tags",
        &T::tags, "rating", &T::rating, "total", &T::total);
    static constexpr auto unknown_write = &T::extensions;
  };
};

// +===========================================================================+
// | [>] json_payload                                               ( struct ) |
// +---------------------------------------------------------------------------+
struct json_payload {
  std::span<const processed_item> items;
  std::uint64_t count{};
};

// /////////////////////////////////////////////////////////////////////////////
// +---------------------------------------------------------------------------+
// | [>] gzip_context                                               ( struct ) |
// +---------------------------------------------------------------------------+
// | Reuse libdeflate and buffers per worker. Compress each response afresh;   |
// | never cache JSON or compressed output.                                    |
// +---------------------------------------------------------------------------+
// /////////////////////////////////////////////////////////////////////////////
struct gzip_context {
  // +=========================================================================+
  // | [>] ATTRIBUTEs                                               ( public ) |
  // +-------------------------------------------------------------------------+
  libdeflate_compressor* compressor{
      libdeflate_alloc_compressor(DOBA_HTTPARENA_GZIP_LEVEL)};
  std::string output;

  // +=========================================================================+
  // | [>] CONSTRUCTORs/DESTRUCTORs                                 ( public ) |
  // +-------------------------------------------------------------------------+
  gzip_context() = default;
  gzip_context(const gzip_context&) = delete;
  gzip_context& operator=(const gzip_context&) = delete;
  ~gzip_context() {
    if (compressor) libdeflate_free_compressor(compressor);
  }

  // +=========================================================================+
  // | [>] compress                                                 ( public ) |
  // +-------------------------------------------------------------------------+
  bool compress(std::string_view input) {
    if (!compressor) return false;
    std::size_t written = 0;
    output.resize_and_overwrite(
        libdeflate_gzip_compress_bound(compressor, input.size()),
        [&](char* bytes, std::size_t capacity) {
          written = libdeflate_gzip_compress(compressor, input.data(),
                                             input.size(), bytes, capacity);
          return written;
        });
    return written != 0;
  }
};

// /////////////////////////////////////////////////////////////////////////////
// +---------------------------------------------------------------------------+
// | [>] encoding_weights                                         ( function ) |
// +---------------------------------------------------------------------------+
// /////////////////////////////////////////////////////////////////////////////
bool encoding_weights(std::string_view value, std::array<int, 4>& quality) {
  constexpr std::array<std::string_view, 4> names = {"br", "gzip", "identity",
                                                     "*"};
  return helpers::for_each_list_element(
      value, [&quality, &names](std::string_view element) {
        helpers::ows_trim(element);
        const auto coding = helpers::consume_token(element);
        if (coding.empty()) return false;
        auto weight = element.substr(coding.size());
        helpers::ows_trim(weight);
        int q = 1000;
        if (!weight.empty()) {
          if (!helpers::consume_weight(weight)) return false;
          const auto number = weight.substr(weight.find('=') + 1);
          q = (number.front() - '0') * 1000;
          int scale = 100;
          for (std::size_t digit = 2; digit < number.size(); ++digit) {
            q += (number[digit] - '0') * scale;
            scale /= 10;
          }
        }
        for (std::size_t j = 0; j < names.size(); ++j) {
          if (helpers::iequals(coding, names[j])) {
            // A duplicate must not undo a q=0 rejection.
            quality[j] = quality[j] < 0 ? q : std::min(quality[j], q);
            break;
          }
        }
        return true;
      });
}

// /////////////////////////////////////////////////////////////////////////////
// +---------------------------------------------------------------------------+
// | [>] parse_integer                                            ( function ) |
// +---------------------------------------------------------------------------+
// /////////////////////////////////////////////////////////////////////////////
#endif
bool parse_integer(std::string_view source, std::int64_t& value) {
  if (source.empty()) return false;
  const char* first = source.data();
  const char* last = first + source.size();
  const auto [end, error] = std::from_chars(first, last, value);
  return error == std::errc() && end == last;
}

// /////////////////////////////////////////////////////////////////////////////
// +---------------------------------------------------------------------------+
// | [>] checked_add                                              ( function ) |
// +---------------------------------------------------------------------------+
// /////////////////////////////////////////////////////////////////////////////
bool checked_add(std::int64_t a, std::int64_t b, std::int64_t& result) {
  if ((b > 0 && a > std::numeric_limits<std::int64_t>::max() - b) ||
      (b < 0 && a < std::numeric_limits<std::int64_t>::min() - b))
    return false;
  result = a + b;
  return true;
}

#if DOBA_HTTPARENA_FULL
// +===========================================================================+
// | [>] checked_multiply                                         ( function ) |
// +---------------------------------------------------------------------------+
bool checked_multiply(std::int64_t a, std::int64_t b, std::int64_t& result) {
  constexpr auto low = std::numeric_limits<std::int64_t>::min();
  constexpr auto high = std::numeric_limits<std::int64_t>::max();
  if ((a > 0 && ((b > 0 && a > high / b) || (b < 0 && b < low / a))) ||
      (a < 0 && ((b > 0 && a < low / b) || (b < 0 && a < high / b))))
    return false;
  result = a * b;
  return true;
}
#endif

// /////////////////////////////////////////////////////////////////////////////
// +---------------------------------------------------------------------------+
// | [>] read_query_sum                                           ( function ) |
// +---------------------------------------------------------------------------+
// /////////////////////////////////////////////////////////////////////////////
bool read_query_sum(const request& req, std::int64_t& value) {
  const auto a = req.get_query_parameter("a");
  const auto b = req.get_query_parameter("b");
  std::int64_t a_value = 0;
  std::int64_t b_value = 0;
  if (!a || !b || !parse_integer(a->second, a_value) ||
      !parse_integer(b->second, b_value)) {
    return false;
  }
  return checked_add(a_value, b_value, value);
}

// /////////////////////////////////////////////////////////////////////////////
// +---------------------------------------------------------------------------+
// | [>] read_body_integer                                        ( function ) |
// +---------------------------------------------------------------------------+
// | Use the same reader for Content-Length and chunked bodies.                |
// +---------------------------------------------------------------------------+
// /////////////////////////////////////////////////////////////////////////////
bool read_body_integer(const request& req, std::int64_t& value) {
  if (!req.has_body_reader()) return false;
  std::array<std::byte, 64> buffer{};
  std::size_t used = 0;
  for (;;) {
    const auto state =
        req.get_body_reader()->read(std::span(buffer).subspan(used));
    if (state.has_error) return false;
    used += state.produced;
    if (state.complete) break;
    if (!state.produced || used == buffer.size()) return false;
  }
  return parse_integer(
      std::string_view(reinterpret_cast<const char*>(buffer.data()), used),
      value);
}
}  // namespace

// /////////////////////////////////////////////////////////////////////////////
// +---------------------------------------------------------------------------+
// | [>] main                                                  ( entry-point ) |
// +---------------------------------------------------------------------------+
// | Serve the HttpArena routes over TCP and TLS.                              |
// +---------------------------------------------------------------------------+
// /////////////////////////////////////////////////////////////////////////////
int main() {
  std::size_t workers =
      std::max<std::size_t>(1, std::thread::hardware_concurrency());
#if defined(__linux__)
  cpu_set_t available;
  CPU_ZERO(&available);
  if (::sched_getaffinity(0, sizeof(available), &available) != 0) {
    std::cerr << "unable to read CPU affinity\n";
    return 1;
  }
  workers = std::max<std::size_t>(1, CPU_COUNT(&available));
  // Docker puts this container's cgroup at the controller root.
  constexpr std::array<const char*, 3> quota_paths = {
      "/sys/fs/cgroup/cpu.max", "/sys/fs/cgroup/cpu/cpu.cfs_quota_us",
      "/sys/fs/cgroup/cpu,cpuacct/cpu.cfs_quota_us"};
  for (std::size_t i = 0; i < quota_paths.size(); ++i) {
    std::ifstream quota_file(quota_paths[i]);
    if (!quota_file) continue;
    std::string quota_text;
    quota_file >> quota_text;
    if (quota_text == "max" || quota_text == "-1") break;
    std::uint64_t quota = 0;
    std::uint64_t period = 0;
    const auto [end, error] = std::from_chars(
        quota_text.data(), quota_text.data() + quota_text.size(), quota);
    if (i == 0) {
      quota_file >> period;
    } else {
      std::ifstream period_file(
          std::filesystem::path(quota_paths[i]).parent_path() /
          "cpu.cfs_period_us");
      period_file >> period;
    }
    if (error != std::errc() || end != quota_text.data() + quota_text.size() ||
        !quota || !period) {
      std::cerr << "invalid CPU quota\n";
      return 1;
    }
    // Like Fulmine, use whole CPU cores, with at least one worker.
    const auto quota_workers = std::max<std::uint64_t>(1, quota / period);
    workers = static_cast<std::size_t>(
        std::min<std::uint64_t>(workers, quota_workers));
    break;
  }
#endif
  if (const char* configured = std::getenv("WORKERS")) {
    const std::string_view text(configured);
    std::size_t requested = 0;
    const auto [end, error] =
        std::from_chars(text.data(), text.data() + text.size(), requested);
    if (error != std::errc() || end != text.data() + text.size() ||
        requested == 0) {
      std::cerr << "WORKERS must be a positive integer\n";
      return 1;
    }
    workers = requested;
  }
  std::string port = "8080";
  if (const char* configured = std::getenv("PORT")) {
    std::int64_t requested = 0;
    if (!parse_integer(configured, requested) || requested < 1 ||
        requested > 65535) {
      std::cerr << "PORT must be an integer from 1 to 65535\n";
      return 1;
    }
    port = std::to_string(requested);
  }
#if DOBA_HTTPARENA_FULL
  const char* dataset_path = std::getenv("DATASET_PATH");
  std::ifstream dataset_file(dataset_path ? dataset_path
                                          : "/data/dataset.json");
  if (!dataset_file) {
    std::cerr << "unable to open dataset\n";
    return 1;
  }
  const std::string dataset_text(std::istreambuf_iterator<char>{dataset_file},
                                 std::istreambuf_iterator<char>{});
  std::vector<dataset_item> dataset;
  const auto dataset_error = glz::read<glz::opts{
      .error_on_unknown_keys = false, .error_on_missing_keys = true}>(
      dataset, dataset_text);
  if (dataset_error) {
    std::cerr << "invalid dataset: "
              << glz::format_error(dataset_error, dataset_text) << '\n';
    return 1;
  }
  for (const auto& item : dataset) {
    if (item.extra.contains("total")) {
      std::cerr << "invalid dataset: total is a computed response field\n";
      return 1;
    }
  }
#endif
  // Leave headroom above CON-1M: Linux partitions admission among workers,
  // and SO_REUSEPORT need not distribute connections evenly. This is a limit,
  // not a preallocation; keep the library's other memory/buffering defaults.
  constexpr std::size_t max_connections = 2'000'000;
  policies http_configuration;
  http_server<> http_server({.worker_count = workers,
                             .max_connections = max_connections,
                             .ip = "0.0.0.0",
                             .port = port},
                            http_configuration);
  http_server.add_route("GET", "/pipeline", [](const request&, response& res) {
    res.ok_200();
    res.add_header("Content-Type", "text/plain").set_body("ok");
  });
  // Compliance uses the same listener, parser and body/header APIs as every
  // benchmark route. Do not give /spec a stricter parsing policy.
  const auto spec_get = [](const request&, response& res) {
    res.ok_200().add_header("Content-Type", "text/plain").set_body("spec ok");
  };
  http_server.add_route("GET", "/spec", spec_get);
  http_server.add_route("HEAD", "/spec", spec_get);
  const auto discard_body = [](const request& req) {
    if (!req.has_body_reader()) return true;
    std::array<std::byte, 4096> buffer{};
    for (;;) {
      const auto state = req.get_body_reader()->read(buffer);
      if (state.has_error || (!state.complete && !state.produced)) return false;
      if (state.complete) return true;
    }
  };
  http_server.add_route(
      "OPTIONS", "/spec", [discard_body](const request& req, response& res) {
        if (!discard_body(req)) {
          res.bad_request_400();
          return;
        }
        res.ok_200().add_header("Allow", "GET, HEAD, POST, OPTIONS");
      });
  const auto echo_body = [](const request& req, response& res) {
    res.ok_200()
        .add_header("Content-Type", "application/octet-stream")
        .set_body(req.get_body_reader());
  };
  http_server.add_route("POST", "/spec", echo_body);
  // Resilience's body/framing attacks use /echo on the plaintext listener.
  http_server.add_route("POST", "/echo", echo_body);
  http_server.add_route("GET", "/", spec_get);
  const auto echo_headers = [discard_body](const request& req, response& res) {
    if (!discard_body(req)) {
      res.bad_request_400();
      return;
    }
    std::string body;
    for (std::size_t index = 0; index < req.get_headers_length(); ++index) {
      const auto header = req.get_header(index);
      body.append(header.first)
          .append(": ")
          .append(header.second)
          .push_back('\n');
    }
    res.ok_200().add_header("Content-Type", "text/plain").set_body(body);
  };
  http_server.add_route("GET", "/spec/headers", echo_headers);
  http_server.add_route("POST", "/spec/headers", echo_headers);
  // Parse every value; HttpArena changes them to catch canned replies.
  const auto baseline_get = [](const request& req, response& res) {
    res.ok_200();
    std::int64_t value = 0;
    if (!read_query_sum(req, value)) {
      res.bad_request_400();
      res.set_body("invalid request");
      return;
    }
    res.add_header("Content-Type", "text/plain")
        .set_body(std::to_string(value));
  };
  http_server.add_route("GET", "/baseline11", baseline_get);
  http_server.add_route("POST", "/baseline11",
                        [](const request& req, response& res) {
                          res.ok_200();
                          std::int64_t value = 0;
                          std::int64_t body_value = 0;
                          if (!read_query_sum(req, value) ||
                              !read_body_integer(req, body_value) ||
                              !checked_add(value, body_value, value)) {
                            res.bad_request_400();
                            res.set_body("invalid request");
                            return;
                          }
                          res.add_header("Content-Type", "text/plain")
                              .set_body(std::to_string(value));
                        });
  http_server.add_route(
      "GET", "/delay/:ms",
      [](const request&, response& res,
         std::string_view milliseconds) -> martianlabs::doba::common::task<> {
        std::int64_t delay = 0;
        if (!parse_integer(milliseconds, delay) || delay < 0 || delay > 60000) {
          res.bad_request_400().set_body("invalid delay");
          co_return;
        }
        co_await martianlabs::doba::common::sleep_for(
            std::chrono::milliseconds(delay));
        res.ok_200()
            .add_header("Content-Type", "text/plain")
            .set_body(std::to_string(delay));
      });
#if DOBA_HTTPARENA_FULL
  auto json_handler = [&dataset](const request& req, response& res,
                                 std::uint64_t requested_count) {
    res.ok_200();
    std::int64_t multiplier = 1;
    const auto m = req.get_query_parameter("m");
    if (m && !parse_integer(m->second, multiplier)) {
      res.bad_request_400();
      res.set_body("invalid multiplier");
      return;
    }
    res.add_header("Vary", "Accept-Encoding");
    std::array<int, 4> quality = {-1, -1, -1, -1};
    for (std::size_t i = 0; i < req.get_headers_length(); ++i) {
      const auto header = req.get_header(i);
      if (helpers::iequals(header.first, "Accept-Encoding") &&
          !encoding_weights(header.second, quality)) {
        res.bad_request_400();
        return;
      }
    }
    // RFC 9110 S12.5.3: explicit codings override the wildcard.
    if (quality[1] < 0) quality[1] = std::max(0, quality[3]);
    if (quality[2] < 0) quality[2] = quality[3] == 0 ? 0 : 1;
    if (quality[1] == 0 && quality[2] == 0) {
      res.not_acceptable_406();
      return;
    }
    const bool gzip = quality[1] > 0 && quality[1] >= quality[2];
    const auto count = std::min<std::uint64_t>(requested_count, dataset.size());
    thread_local std::vector<processed_item> items;
    thread_local std::string body;
    items.resize(static_cast<std::size_t>(count));
    for (std::size_t i = 0; i < items.size(); ++i) {
      const auto& item = dataset[i];
      std::int64_t total = 0;
      if (!checked_multiply(item.price, item.quantity, total) ||
          !checked_multiply(total, multiplier, total)) {
        res.bad_request_400().set_body("total overflow");
        return;
      }
      items[i] = {item.id,       item.name,   item.category, item.price,
                  item.quantity, item.active, item.tags,     &item.rating,
                  total,         &item.extra};
    }
    body.clear();
    if (glz::write_json(json_payload{items, count}, body)) {
      res.internal_server_error_500();
      return;
    }
    res.add_header("Content-Type", "application/json");
    if (gzip) {
      thread_local gzip_context compressor;
      if (!compressor.compress(body)) {
        res.internal_server_error_500();
        return;
      }
      res.add_header("Content-Encoding", "gzip");
      res.set_body(compressor.output);
    } else {
      res.set_body(body);
    }
  };
  http_server.add_route("GET", "/json/:count", json_handler);
  martianlabs::doba::transport::tls_policies tls_configuration;
  tls_configuration.worker_count = workers;
  tls_configuration.max_connections = max_connections;
  tls_configuration.ip = "0.0.0.0";
  tls_configuration.port = "8081";
  if (const char* configured = std::getenv("TLS_PORT")) {
    std::int64_t requested = 0;
    if (!parse_integer(configured, requested) || requested < 1 ||
        requested > 65535) {
      std::cerr << "TLS_PORT must be an integer from 1 to 65535\n";
      return 1;
    }
    tls_configuration.port = std::to_string(requested);
  }
  const char* certificate = std::getenv("TLS_CERT");
  const char* private_key = std::getenv("TLS_KEY");
  tls_configuration.certificate_file =
      certificate ? certificate : "/certs/server.crt";
  tls_configuration.private_key_file =
      private_key ? private_key : "/certs/server.key";
  martianlabs::doba::https_server<> tls_server(tls_configuration,
                                               http_configuration);
  tls_server.add_route("GET", "/baseline11", baseline_get);
  tls_server.add_route("GET", "/json/:count", json_handler);
  // Let static_file_server validate and select files, including compressed
  // siblings. Share one cache budget across workers; do not preload files.
  const common::cache_policies cache_configuration;
  static_file_policies static_configuration;
  static_configuration.precompressed = true;
  static_configuration.cache =
      std::make_shared<static_file_cache>(cache_configuration);
  const char* static_path = std::getenv("STATIC_DIR");
  const std::filesystem::path static_root =
      static_path ? static_path : "/data/static";
  tls_server.add_controller<static_file_server>("/static", static_root,
                                                static_configuration);
  tls_server.add_route("POST", "/echo", echo_body);
#endif
  http_server.start();
#if DOBA_HTTPARENA_FULL
  tls_server.start();
  std::cerr << "workers per listener: " << workers << "; HTTP port: " << port
            << "; TLS port: " << tls_configuration.port
            << "; JSON: Glaze 9.1.0; gzip: libdeflate "
            << LIBDEFLATE_VERSION_STRING << " level "
            << DOBA_HTTPARENA_GZIP_LEVEL << '\n';
#else
  std::cerr << "workers per listener: " << workers << "; HTTP port: " << port
            << "; TCP qualification build (not the full HttpArena image)\n";
#endif
  // The harness stops this process.
  std::promise<void> shutdown;
  shutdown.get_future().wait();
  return 0;
}
