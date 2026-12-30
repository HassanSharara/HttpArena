#include "endpoints.hpp"

#include <isa-l/igzip_lib.h>
#include "yyjson.h"

#include <cstdlib>
#include <memory>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace arena
{
namespace
{
using Document = std::unique_ptr<yyjson_doc, decltype(&yyjson_doc_free)>;
using Output = std::unique_ptr<yyjson_mut_doc, decltype(&yyjson_mut_doc_free)>;

template <class T>
T checked(T result)
{
    if (!result)
    {
        throw std::bad_alloc();
    }
    return result;
}

std::string gzip(std::string_view json);

std::string serialize(yyjson_mut_doc* doc, bool compress = false)
{
    std::size_t size;
    std::unique_ptr<char, decltype(&std::free)> bytes(checked(yyjson_mut_write(doc, 0, &size)), std::free);
    return compress ? gzip({bytes.get(), size}) : std::string(bytes.get(), size);
}

// POST transforms every nested array. The input document owns strings until serialization.
yyjson_mut_val* transform(yyjson_mut_doc* doc, yyjson_val* value, unsigned rotation, unsigned depth)
{
    if (depth > 64)
    {
        throw std::length_error("JSON nesting");
    }
    std::size_t i, n;
    yyjson_val* item;
    if (yyjson_is_arr(value))
    {
        auto* result = checked(yyjson_mut_arr(doc));
        yyjson_arr_foreach(value, i, n, item)
        {
            auto* element = transform(doc, item, rotation, depth + 1);
            checked(yyjson_mut_arr_prepend(result, element));
        }
        // Prepending reverses the array. yyjson rotates left by the given index.
        if (n > 1 && rotation % n)
        {
            checked(yyjson_mut_arr_rotate(result, n - rotation % n));
        }
        return result;
    }
    if (yyjson_is_obj(value))
    {
        auto* result = checked(yyjson_mut_obj(doc));
        yyjson_val* key;
        yyjson_obj_foreach(value, i, n, key, item)
        {
            auto* name = checked(yyjson_mut_strn(doc, yyjson_get_str(key), yyjson_get_len(key)));
            checked(yyjson_mut_obj_add(result, name, transform(doc, item, rotation, depth + 1)));
        }
        return result;
    }
    if (yyjson_is_str(value))
    {
        return checked(yyjson_mut_strn(doc, yyjson_get_str(value), yyjson_get_len(value)));
    }
    return checked(yyjson_val_mut_copy(doc, value));
}

http::response round_trip(const http::request& request)
{
    auto k = parameter(request.target, "k");
    if (!k || *k < 0 || *k > 999'999'999)
    {
        return http::text("Invalid rotation", 400);
    }
    Document input(yyjson_read(request.body.data(), request.body.size(), 0), yyjson_doc_free);
    auto* root = yyjson_doc_get_root(input.get());
    if (!root || (!yyjson_is_obj(root) && !yyjson_is_arr(root)))
    {
        return http::text("Invalid JSON", 400);
    }
    Output out(checked(yyjson_mut_doc_new(nullptr)), yyjson_mut_doc_free);
    yyjson_mut_doc_set_val_pool_size(out.get(), yyjson_doc_get_val_count(input.get()));
    try
    {
        yyjson_mut_doc_set_root(out.get(), transform(out.get(), root, *k, 0));
    }
    catch (const std::length_error&)
    {
        return http::text("JSON nesting limit exceeded", 400);
    }
    return http::json(serialize(out.get()));
}

std::string gzip(std::string_view json)
{
    if (json.size() > 0x7fff'ffffu)
    {
        throw std::length_error("gzip input too large");
    }
    // One stream per calling thread, reinitialised for every response.
    static thread_local auto stream = std::make_unique<isal_zstream>();
    isal_deflate_stateless_init(stream.get());
    // Include the gzip wrapper and room for stored DEFLATE blocks.
    std::string body(json.size() + 64 + json.size() / 4096, '\0');
    stream->next_in = const_cast<std::uint8_t*>(reinterpret_cast<const std::uint8_t*>(json.data()));
    stream->avail_in = static_cast<std::uint32_t>(json.size());
    stream->next_out = reinterpret_cast<std::uint8_t*>(body.data());
    stream->avail_out = static_cast<std::uint32_t>(body.size());
    static thread_local auto buffer = std::make_unique_for_overwrite<std::uint8_t[]>(ISAL_DEF_LVL2_DEFAULT);
    stream->level = 2;
    stream->level_buf = buffer.get();
    stream->level_buf_size = ISAL_DEF_LVL2_DEFAULT;
    stream->end_of_stream = 1;
    stream->gzip_flag = IGZIP_GZIP;
    if (isal_deflate_stateless(stream.get()) != COMP_OK)
    {
        throw std::runtime_error("gzip failed");
    }
    body.resize(stream->total_out);
    return body;
}

class Dataset
{
    struct Row
    {
        yyjson_mut_val* object;
        yyjson_mut_val* total;
        std::uint64_t price, quantity;
    };

    Output data{checked(yyjson_mut_doc_new(nullptr)), yyjson_mut_doc_free};
    std::vector<Row> rows;
    yyjson_mut_val* selection{};
    yyjson_mut_val* selected{};

public:
    Dataset()
    {
        static const Document input{yyjson_read_file("/data/dataset.json", 0, nullptr, nullptr), yyjson_doc_free};
        auto* source = yyjson_doc_get_root(input.get());
        if (!yyjson_is_arr(source))
        {
            throw std::runtime_error("Cannot read /data/dataset.json");
        }
        auto* doc = data.get();
        auto* root = checked(yyjson_mut_obj(doc));
        selection = checked(yyjson_mut_obj_add_arr(doc, root, "items"));
        selected = checked(yyjson_mut_uint(doc, 0));
        checked(yyjson_mut_obj_add_val(doc, root, "count", selected));
        yyjson_mut_doc_set_root(doc, root);
        std::size_t i, n;
        yyjson_val* row;
        yyjson_arr_foreach(source, i, n, row)
        {
            auto* price = yyjson_obj_get(row, "price");
            auto* quantity = yyjson_obj_get(row, "quantity");
            if (!yyjson_is_uint(price) || !yyjson_is_uint(quantity))
            {
                throw std::runtime_error("Invalid price or quantity");
            }
            auto* object = checked(yyjson_val_mut_copy(doc, row));
            auto* total = checked(yyjson_mut_uint(doc, 0));
            checked(yyjson_mut_obj_add_val(doc, object, "total", total));
            rows.push_back({object, total, yyjson_get_uint(price), yyjson_get_uint(quantity)});
        }
    }

    // Each worker has its own in-memory dataset. The synchronous handler
    // computes every total, rebuilds the selection and serializes it on each call.
    http::response items(const http::request& request)
    {
        auto count = integer(request.path_param("count"));
        auto m = parameter(request.target, "m");
        if (!count || *count < 0 || static_cast<std::size_t>(*count) > rows.size() || !m || *m < 0)
        {
            return http::text("Invalid count or multiplier", 400);
        }

        checked(yyjson_mut_arr_clear(selection));
        checked(yyjson_mut_set_uint(selected, *count));
        for (int i = 0; i < *count; ++i)
        {
            const auto& row = rows[i];
            std::uint64_t total;
            if (__builtin_mul_overflow(row.price, row.quantity, &total)
                || __builtin_mul_overflow(total, static_cast<unsigned>(*m), &total))
            {
                return http::text("Total out of range", 400);
            }
            checked(yyjson_mut_set_uint(row.total, total));
            checked(yyjson_mut_arr_append(selection, row.object));
        }
        const bool compress = quality(request.headers.get("accept-encoding"), "gzip") > 0;
        auto response = http::json(serialize(data.get(), compress));
        response.headers.push_back({"vary", "Accept-Encoding"});
        if (compress)
        {
            response.headers.push_back({"content-encoding", "gzip"});
        }
        return response;
    }
};
} // namespace

static Dataset& dataset()
{
    thread_local Dataset data;
    return data;
}

void initialize_json()
{
    (void)dataset();
}

void add_json_routes(http::app& app)
{
    app.post("/json", round_trip);
    app.get("/json/:count", [](const http::request& request) { return dataset().items(request); });
}
} // namespace arena
