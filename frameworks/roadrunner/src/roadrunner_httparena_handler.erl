-module(roadrunner_httparena_handler).
-behaviour(roadrunner_handler).

-export([routes/0]).
-export([handle/1]).

-spec routes() -> [roadrunner_router:route()].
%% Each route's state names the endpoint it serves, so the handler
%% dispatches on what the router already matched. `roadrunner_static`
%% serves the precompressed `.br` / `.gz` siblings on disk itself (and
%% sends files with `sendfile`, which the compress middleware passes
%% through), so the static route needs no compress middleware.
routes() ->
    [
        {~"/baseline11", ?MODULE, baseline},
        {~"/baseline2", ?MODULE, baseline},
        {~"/pipeline", ?MODULE, pipeline},
        {~"/delay/:ms", ?MODULE, delay},
        #{
            path => ~"/json/:count",
            handler => ?MODULE,
            state => json,
            middlewares => [roadrunner_compress]
        },
        #{path => ~"/json", handler => ?MODULE, state => json_reorder, methods => [~"POST"]},
        {~"/echo", ?MODULE, echo},
        %% The resilience suite's parser attacks post here. Inflating,
        %% decoding or splitting a body costs far more memory than the
        %% body, so the route has a ceiling of its own, sized the way
        %% roadrunner's resource-limits guide says ("A ceiling per
        %% route"): requests at once times the memory of one must fit the
        %% memory the route may use. The costliest request here holds
        %% about 13.6 MB (a gzip body inflated up to the 10 MB cap), so
        %% 16 at once take about 218 MB of a 4 GiB box. A request over
        %% the ceiling is answered 503 (on HTTP/1.1 before its body is
        %% read).
        #{
            path => ~"/parse",
            handler => ?MODULE,
            state => parse,
            methods => [~"POST"],
            max_concurrent_requests => 16
        },
        {~"/async-db", ?MODULE, async_db},
        #{
            path => ~"/fortunes",
            handler => ?MODULE,
            state => fortunes,
            middlewares => [roadrunner_compress]
        },
        {~"/ws", ?MODULE, ws},
        %% The protocol-compliance suites (Http11Probe, h2spec) run
        %% against these.
        {~"/spec", ?MODULE, spec},
        {~"/spec/headers", ?MODULE, spec_headers},
        #{
            path => ~"/static/*path",
            handler => roadrunner_static,
            state => #{dir => static_dir()}
        },
        %% production-stack: the edge verifies the JWT on every `/api/*`
        %% call and forwards the user as `X-User-Id`, so nothing here
        %% reads a token.
        {~"/public/baseline", ?MODULE, baseline},
        #{
            path => ~"/public/json/:count",
            handler => ?MODULE,
            state => json,
            middlewares => [roadrunner_compress]
        },
        #{path => ~"/api/items/:id", handler => ?MODULE, state => item_get, methods => [~"GET"]},
        #{
            path => ~"/api/items/:id",
            handler => ?MODULE,
            state => item_update,
            methods => [~"POST"]
        },
        #{path => ~"/api/me", handler => ?MODULE, state => me, methods => [~"GET"]}
    ].

static_dir() ->
    case os:getenv("STATIC_DIR") of
        false -> ~"/data/static";
        D -> iolist_to_binary(D)
    end.

-spec handle(roadrunner_req:request()) -> roadrunner_handler:result().
handle(Req) ->
    handle_route(roadrunner_req:state(Req), Req).

handle_route(baseline, Req) ->
    baseline(Req);
handle_route(pipeline, Req) ->
    {roadrunner_resp:text(200, ~"ok"), Req};
handle_route(delay, Req) ->
    delay_endpoint(Req);
handle_route(json, Req) ->
    json_endpoint(Req);
handle_route(json_reorder, Req) ->
    json_reorder_endpoint(Req);
handle_route(echo, Req) ->
    echo_endpoint(Req);
handle_route(parse, Req) ->
    parse_endpoint(Req);
handle_route(async_db, Req) ->
    async_db_endpoint(Req);
handle_route(fortunes, Req) ->
    fortunes_endpoint(Req);
handle_route(spec, Req) ->
    spec_endpoint(roadrunner_req:method(Req), Req);
handle_route(spec_headers, Req) ->
    spec_headers_endpoint(Req);
handle_route(ws, Req) ->
    {{websocket, roadrunner_httparena_ws, undefined}, Req};
handle_route(item_get, Req) ->
    item_get_endpoint(Req);
handle_route(item_update, Req) ->
    item_update_endpoint(Req);
handle_route(me, Req) ->
    me_endpoint(Req).

%% Cache-aside reads: a fresh cached row answers without Postgres, a
%% miss reads the row and keeps it for the profile's TTL (1 s for items,
%% 30 s for users). The row is cached, not the response: it is encoded
%% on every request.
item_get_endpoint(Req) ->
    Id = binding_int(~"id", Req, 0),
    cached_json({item, Id}, 1000, fun() -> load_item(Id) end, Req).

me_endpoint(Req) ->
    case roadrunner_req:header(~"x-user-id", Req) of
        undefined ->
            {roadrunner_resp:unauthorized(), Req};
        UserId ->
            Id = bin_int(UserId, 0),
            cached_json({user, Id}, 30000, fun() -> load_user(Id) end, Req)
    end.

cached_json(Key, TtlMs, Load, Req) ->
    case roadrunner_httparena_cache:fetch(Key, TtlMs, Load) of
        {hit, Value} -> {roadrunner_resp:json(200, [{~"x-cache", ~"HIT"}], Value), Req};
        {miss, Value} -> {roadrunner_resp:json(200, [{~"x-cache", ~"MISS"}], Value), Req};
        not_found -> {roadrunner_resp:not_found(), Req}
    end.

load_item(Id) ->
    case roadrunner_httparena_db:query(item_by_id, [Id]) of
        {ok, _Cols, [Row]} -> {ok, roadrunner_httparena_items:row_to_json(Row)};
        {ok, _Cols, []} -> not_found
    end.

load_user(Id) ->
    case roadrunner_httparena_db:query(user_by_id, [Id]) of
        {ok, _Cols, [{Id, Name, Email, Plan}]} ->
            {ok, #{~"id" => Id, ~"name" => Name, ~"email" => Email, ~"plan" => Plan}};
        {ok, _Cols, []} ->
            not_found
    end.

%% Write path: update the row, then drop the cached copy so the next
%% read misses and reloads it from Postgres.
item_update_endpoint(Req) ->
    Id = binding_int(~"id", Req, 0),
    {ok, Body, Req2} = roadrunner_req:read_body(Req),
    case json:decode(iolist_to_binary(Body)) of
        #{~"name" := Name, ~"price" := Price, ~"quantity" := Qty} when
            is_binary(Name), is_integer(Price), is_integer(Qty)
        ->
            case roadrunner_httparena_db:query(item_update, [Name, Price, Qty, Id]) of
                {ok, 0} ->
                    {roadrunner_resp:not_found(), Req2};
                {ok, _Updated} ->
                    ok = roadrunner_httparena_cache:delete({item, Id}),
                    {roadrunner_resp:no_content(), Req2}
            end;
        _ ->
            {roadrunner_resp:bad_request(), Req2}
    end.

%% roadrunner_resp has no octet-stream builder, so the response is given
%% as the documented `{Status, Headers, Body}`. Roadrunner frames it.
echo_endpoint(Req) ->
    {ok, Body, Req2} = roadrunner_req:read_body(Req),
    {{200, [{~"content-type", ~"application/octet-stream"}], Body}, Req2}.

%% The body is inflated per its `Content-Encoding` (roadrunner does not
%% decode request bodies itself), at most the default
%% `max_content_length` of it, then parsed with what its `Content-Type`
%% names: `json:decode/1`, `roadrunner_qs:parse/2` into a map, or
%% `roadrunner_multipart:parse/2`. Anything else is only buffered. The
%% form and multipart parsers keep their default caps on pairs and parts.
-define(MAX_INFLATED, 10485760).

parse_endpoint(Req) ->
    {ok, Body, Req2} = roadrunner_req:read_body(Req),
    Status =
        maybe
            {ok, Data} ?= decode_body(roadrunner_req:header(~"content-encoding", Req2), Body),
            ok ?= parse_body(roadrunner_req:header(~"content-type", Req2), Data),
            200
        end,
    {roadrunner_resp:status(Status), Req2}.

decode_body(undefined, Body) ->
    {ok, iolist_to_binary(Body)};
decode_body(Coding, Body) ->
    case media_token(Coding) of
        ~"identity" -> {ok, iolist_to_binary(Body)};
        ~"gzip" -> inflate(31, Body);
        ~"x-gzip" -> inflate(31, Body);
        ~"deflate" -> inflate(15, Body);
        _ -> 415
    end.

%% Window bits 31 read a gzip stream, 15 a zlib one (RFC 9110 §8.4.1.2).
%% Inflating stops as soon as the output passes the cap.
inflate(WindowBits, Body) ->
    Z = zlib:open(),
    try
        ok = zlib:inflateInit(Z, WindowBits),
        inflate_loop(zlib:safeInflate(Z, Body), Z, 0, [])
    catch
        error:_ -> 400
    after
        zlib:close(Z)
    end.

inflate_loop({Status, Out}, Z, Total0, Acc) ->
    case Total0 + iolist_size(Out) of
        Total when Total > ?MAX_INFLATED ->
            413;
        Total when Status =:= continue ->
            inflate_loop(zlib:safeInflate(Z, []), Z, Total, [Acc, Out]);
        _Total ->
            ok = zlib:inflateEnd(Z),
            {ok, iolist_to_binary([Acc, Out])}
    end.

parse_body(undefined, _Data) ->
    ok;
parse_body(ContentType, Data) ->
    parse_as(media_token(ContentType), ContentType, Data).

parse_as(~"application/json", _ContentType, Data) ->
    try json:decode(Data) of
        _Term -> ok
    catch
        error:_ -> 400
    end;
parse_as(~"application/x-www-form-urlencoded", _ContentType, Data) ->
    case roadrunner_qs:parse(Data, #{}) of
        {ok, Pairs} ->
            _ = maps:from_list(Pairs),
            ok;
        {error, too_many_pairs} ->
            400
    end;
parse_as(~"multipart/form-data", ContentType, Data) ->
    maybe
        {ok, Boundary} ?= roadrunner_multipart:boundary(ContentType),
        {ok, _Parts} ?= roadrunner_multipart:parse(Data, Boundary),
        ok
    else
        {error, _} -> 400
    end;
parse_as(_Other, _ContentType, _Data) ->
    ok.

%% A header value's first token (before any `;` parameters), lowercased.
media_token(Value) ->
    [Token | _] = binary:split(Value, ~";"),
    string:lowercase(string:trim(Token)).

async_db_endpoint(Req) ->
    Qs = roadrunner_req:parse_qs(Req),
    Min = qs_int_from(~"min", Qs, 10),
    Max = qs_int_from(~"max", Qs, 50),
    Limit = clamp(qs_int_from(~"limit", Qs, 50), 1, 50),
    %% `disconnected`: the chosen worker has no connection, as Postgres could
    %% not be reached or is being reached again. The empty list is for that
    %% alone. Any other error crashes the request, and roadrunner answers it
    %% with a 500.
    Rows =
        case roadrunner_httparena_db:query(async_db, [Min, Max, Limit]) of
            {ok, _Cols, Found} -> Found;
            {error, disconnected} -> []
        end,
    {Items, Count} =
        lists:mapfoldl(
            fun(R, N) -> {roadrunner_httparena_items:row_to_json(R), N + 1} end, 0, Rows
        ),
    Body = #{~"count" => Count, ~"items" => Items},
    {roadrunner_resp:json(200, Body), Req}.

clamp(N, Lo, _Hi) when N < Lo -> Lo;
clamp(N, _Lo, Hi) when N > Hi -> Hi;
clamp(N, _Lo, _Hi) -> N.

fortunes_endpoint(Req) ->
    {ok, _Cols, Rows} = roadrunner_httparena_db:query(fortunes, []),
    Runtime = {0, ~"Additional fortune added at request time."},
    Sorted = lists:keysort(2, [Runtime | Rows]),
    Page = roadrunner_httparena_fortunes:render(#{fortunes => Sorted}),
    {roadrunner_resp:html(200, arizona_render:render_to_iolist(Page)), Req}.

baseline(Req) ->
    Qs = roadrunner_req:parse_qs(Req),
    A = qs_int_from(~"a", Qs, 0),
    B = qs_int_from(~"b", Qs, 0),
    {BodyN, Req2} =
        case roadrunner_req:method(Req) of
            ~"POST" ->
                {ok, Body, ReqR} = roadrunner_req:read_body(Req),
                {body_int(Body), ReqR};
            _ ->
                {0, Req}
        end,
    {roadrunner_resp:text(200, integer_to_binary(A + B + BodyN)), Req2}.

%% Async-delay endpoint: read the per-request delay from the path, wait
%% idiomatically (each pending request is its own lightweight process,
%% so the wait suspends only this connection), and answer the parsed
%% number as the body.
delay_endpoint(Req) ->
    #{~"ms" := MsBin} = roadrunner_req:bindings(Req),
    ok = timer:sleep(binary_to_integer(MsBin)),
    {roadrunner_resp:text(200, MsBin), Req}.

json_endpoint(Req) ->
    Count = binding_int(~"count", Req, 0),
    M = qs_int(~"m", Req, 1),
    All = roadrunner_httparena_dataset:items(),
    Items = lists:sublist(All, max(0, Count)),
    {Processed, ItemCount} =
        lists:mapfoldl(fun(I, N) -> {add_total(I, M), N + 1} end, 0, Items),
    Body = #{~"items" => Processed, ~"count" => ItemCount},
    {roadrunner_resp:json(200, Body), Req}.

add_total(#{~"price" := Price, ~"quantity" := Qty} = Item, M) ->
    Item#{~"total" => Price * Qty * M}.

%% Any JSON document in, every array of it reversed and rotated, and the
%% document back out. `binary:copy/1` gives the document its own copy of
%% every key and string: without it `json` hands out parts of the body.
json_reorder_endpoint(Req) ->
    K = qs_int(~"k", Req, 0),
    {ok, Body, Req2} = roadrunner_req:read_body(Req),
    try json:decode(iolist_to_binary(Body), ok, #{string => fun binary:copy/1}) of
        {Document, ok, <<>>} -> {roadrunner_resp:json(200, reorder(Document, K)), Req2};
        {_Document, ok, _Trailing} -> {roadrunner_resp:bad_request(), Req2}
    catch
        error:_ -> {roadrunner_resp:bad_request(), Req2}
    end.

%% Every array, at every depth: reversed, then its last `K rem Length`
%% elements moved to the front.
reorder(#{} = Object, K) ->
    #{Key => reorder(Value, K) || Key := Value <- Object};
reorder([_ | _] = Array, K) ->
    Reversed = lists:reverse([reorder(Value, K) || Value <- Array]),
    Length = length(Reversed),
    {Front, Back} = lists:split(Length - K rem Length, Reversed),
    Back ++ Front;
reorder(Value, _K) ->
    Value.

binding_int(Key, Req, Default) ->
    case roadrunner_req:bindings(Req) of
        #{Key := V} when is_binary(V) -> bin_int(V, Default);
        _ -> Default
    end.

qs_int(Key, Req, Default) ->
    qs_int_from(Key, roadrunner_req:parse_qs(Req), Default).

qs_int_from(Key, Qs, Default) ->
    case lists:keyfind(Key, 1, Qs) of
        {Key, V} when is_binary(V) -> bin_int(V, Default);
        _ -> Default
    end.

%% Parse the leading (optionally signed) digits — the shape
%% `string:to_integer/1` accepted — without the unicode list
%% round-trip the string module pays per call.
bin_int(<<$-, Rest/binary>>, Default) ->
    case leading_digits(Rest, 0, false) of
        {ok, N} -> -N;
        error -> Default
    end;
bin_int(Bin, Default) ->
    case leading_digits(Bin, 0, false) of
        {ok, N} -> N;
        error -> Default
    end.

leading_digits(<<D, Rest/binary>>, Acc, _Any) when D >= $0, D =< $9 ->
    leading_digits(Rest, Acc * 10 + (D - $0), true);
leading_digits(_Rest, _Acc, false) ->
    error;
leading_digits(_Rest, Acc, true) ->
    {ok, Acc}.

%% A chunked or split-delivery body arrives as iodata (a list of
%% chunks), not one binary — flatten before parsing.
body_int(Body) ->
    bin_int(iolist_to_binary(Body), 0).

%% GET and HEAD share one response (roadrunner drops the body on HEAD),
%% OPTIONS lists the methods, POST echoes the body like /echo.
spec_endpoint(~"POST", Req) ->
    echo_endpoint(Req);
spec_endpoint(~"OPTIONS", Req) ->
    {ok, _Body, Req2} = roadrunner_req:read_body(Req),
    {{200, [{~"allow", ~"GET, HEAD, POST, OPTIONS"}], ~""}, Req2};
spec_endpoint(_Method, Req) ->
    {roadrunner_resp:text(200, ~"spec ok"), Req}.

%% Every request header as received, one `Name: Value` line each.
spec_headers_endpoint(Req) ->
    {ok, _Body, Req2} = roadrunner_req:read_body(Req),
    Lines = [[Name, ~": ", Value, ~"\n"] || {Name, Value} <- roadrunner_req:headers(Req2)],
    {roadrunner_resp:text(200, Lines), Req2}.
