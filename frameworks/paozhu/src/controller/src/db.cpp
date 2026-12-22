#include "httppeer.h"
#include "json_reflect_headers.h"
#include "orm_query.h"
#include "func.h"
#include "types/arena_json.h"
#include "viewsrc.h"
#include "db.h"

#include <algorithm>
#include <memory>
#include <mutex>
#include <string>
#include <string_view>
#include <vector>

namespace
{
    const std::string PG_DB_TAG = "pg";

    // 全局额外行消息：static constexpr string_view，零运行期开销，直接指向只读段
    // Global extra-row message: static constexpr string_view, zero runtime cost, points directly to rodata
    static constexpr std::string_view FORTUNES_EXTRA_MSG = "Additional fortune added at request time.";

    // 列序版：整行落地按成员下标取列，别名和列名都不参与匹配，写这条 SQL 时唯一要保证的是
    // "列的顺序 == arena_db_item_t 的成员顺序"。
    const std::string SQL_ITEMS_BY_PRICE_AT =
        "SELECT id,name,category,price,quantity,active,tags,rating_score,rating_count "
        "FROM items WHERE price BETWEEN $1 AND $2 LIMIT $3";
    const std::string SQL_FORTUNES = "SELECT id,message FROM fortune";

    // 只缓存线程私有的 tag 解析结果；不缓存 db_conn，也不缓存其中的查询连接。
    // 每个协程帧仍创建独立的 db_conn，per_ioc_thread_num=2 时不存在共享请求状态。
    struct pg_db_binding
    {
        std::string dbtag;
        std::shared_ptr<orm::orm_conn_pool> conn_obj;
        orm::DB_TYPE db_type = orm::DB_TYPE::POSTGRESQL;
        bool ready = false;
    };

    void bind_cached_pg(orm::db_conn &link)
    {
        thread_local pg_db_binding binding;
        if (binding.ready)
        {
            link.dbtag   = binding.dbtag;
            link.conn_obj = binding.conn_obj;
            link.db_type  = binding.db_type;
            return;
        }

        link.select_db(PG_DB_TAG);
        if (link.conn_obj && link.db_type == orm::DB_TYPE::POSTGRESQL)
        {
            binding.dbtag    = link.dbtag;
            binding.conn_obj = link.conn_obj;
            binding.db_type  = link.db_type;
            binding.ready    = true;
        }
    }

    std::unique_ptr<orm::db_conn> make_pg_conn()
    {
        auto link = std::make_unique<orm::db_conn>();
        bind_cached_pg(*link);
        return link;
    }

    void respond_db_error(const std::shared_ptr<http::httppeer> &peer, std::string_view message)
    {
        peer->type("text/plain; charset=utf-8");
        peer->status(503);
        peer->output = std::string(message);
    }

    class params_pool
    {
      public:
        std::vector<http::obj_val> &acquire()
        {
            std::lock_guard lock(mutex_);
            if (free_.empty())
            {
                all_.push_back(std::make_unique<std::vector<http::obj_val>>());
                free_.push_back(all_.back().get());
            }
            std::vector<http::obj_val> *p = free_.back();
            free_.pop_back();
            return *p;
        }
        void release(std::vector<http::obj_val> &v) noexcept
        {
            v.clear();
            std::lock_guard lock(mutex_);
            free_.push_back(&v);
        }

      private:
        std::mutex mutex_;
        std::vector<std::unique_ptr<std::vector<http::obj_val>>> all_;
        std::vector<std::vector<http::obj_val> *> free_;
    };

    params_pool &request_params()
    {
        static params_pool pool;
        return pool;
    }

    class params_guard
    {
      public:
        // 成员声明顺序与初始化顺序一致（params 在前），避免 -Wreorder。
        explicit params_guard(params_pool &pool) : params(pool.acquire()), pool_(pool) {}
        ~params_guard() { pool_.release(params); }
        params_guard(const params_guard &)            = delete;
        params_guard &operator=(const params_guard &) = delete;

        std::vector<http::obj_val> &params;

      private:
        params_pool &pool_;
    };

}  // namespace

namespace http
{

//@urlpath(null,async-db)
asio::awaitable<std::string> async_db_rowfill(std::shared_ptr<httppeer> peer)
{
    peer->type("application/json");

    const obj_val &g = peer->get;
    const long long min_price = g["min"].is_null() ? 10 : g["min"].to_int();
    const long long max_price = g["max"].is_null() ? 50 : g["max"].to_int();
    long long limit           = g["limit"].is_null() ? 50 : g["limit"].to_int();
    if (limit < 1) limit = 1;
    if (limit > 50) limit = 50;

    params_guard leased_params(request_params());
    std::vector<http::obj_val> &params = leased_params.params;
    params.emplace_back(min_price);
    params.emplace_back(max_price);
    params.emplace_back(limit);

    try
    {
        auto link = make_pg_conn();

        http::arena_db_response_t resp;
        //利用结构体编译前生成能力，顺便生成数据库结果解析行能力，抗衡C++编译器缺陷，对齐其它语言
        co_await link->pramas_query_to_results_at(SQL_ITEMS_BY_PRICE_AT, params, resp.items);
        if (link->iserror || !link->error_msg.empty())
        {
            respond_db_error(peer, "database query failed");
            co_return "";
        }

        resp.count   = static_cast<int>(resp.items.size());
        peer->output.clear();
        peer->output.reserve(32 + resp.items.size() * 192);
        http::json_encode(peer->output, resp);
    }
    catch (const std::exception &)
    {
        respond_db_error(peer, "database query failed");
        co_return "";
    }

    co_return "";
}

//@urlpath(null,fortunes)
asio::awaitable<std::string> fortunes(std::shared_ptr<httppeer> peer)
{
    peer->type("text/html; charset=utf-8");

    try
    {
        auto link = make_pg_conn();
        orm::pg_wire_result rs;
        orm::pg_prepared_weak_ptr used;

        co_await link->async_query_prepared_wire_all(SQL_FORTUNES, {}, {}, rs, used);
        if (link->iserror || !link->error_msg.empty())
        {
            respond_db_error(peer, "database query failed");
            co_return "";
        }
        static constexpr std::array<std::uint32_t, 2> oids = {23, 25};
        if (rs.col_names.size() != 2 || rs.col_oids.size() != 2 || rs.col_formats.size() != 2 ||
            rs.col_names[0] != "id" || rs.col_names[1] != "message" ||
            !std::equal(rs.col_oids.begin(), rs.col_oids.end(), oids.begin()) ||
            (rs.col_formats[0] != 0 && rs.col_formats[0] != 1) || rs.col_formats[1] != 0 ||
            rs.row_count() == 0)
        {
            respond_db_error(peer, "database query failed: schema or empty fortune");
            co_return "";
        }

        // thread_local fortune_view 容器（纯指针，无堆内存，安全跨协程复用）
        // thread_local fortune_view vector (pointer-only, no heap — safe across coroutines)
        thread_local std::vector<http::fortune_view> rows;
        rows.clear();
        rows.reserve(rs.row_count() + 1);
        std::vector<orm::col_value_variant> row;
        std::vector<std::string> row_backing;
        for (std::size_t i = 0; i < rs.row_count(); ++i)
        {
            const std::int64_t *id      = nullptr;
            const std::string_view *message = nullptr;
            if (rs.decode_row(i, row, row_backing) && row.size() == 2)
            {
                id      = std::get_if<std::int64_t>(&row[0]);
                message = std::get_if<std::string_view>(&row[1]);
            }
            if (!id || !message)
            {
                respond_db_error(peer, "database query failed: fortune row");
                co_return "";
            }
            rows.push_back(http::fortune_view{*id, *message});
        }

        // 加额外行（message 指向只读段 FORTUNES_EXTRA_MSG，静态生命周期）
        // Extra row: message points to rodata FORTUNES_EXTRA_MSG, static lifetime
        rows.push_back(http::fortune_view{0, FORTUNES_EXTRA_MSG});

        // string_view sort：比较/swap 全是指针级，零深拷贝
        // string_view sort: all compares and swaps stay pointer-level, zero deep copies
        std::sort(rows.begin(), rows.end(), [](const http::fortune_view &a, const http::fortune_view &b) {
            return a.message < b.message;
        });

        http::view::techempower::fortunes(peer->output, rows);
    }
    catch (const std::exception &)
    {
        respond_db_error(peer, "database query failed");
        co_return "";
    }
    co_return "";
}
}  // namespace http
