-module(roadrunner_httparena_app).
-behaviour(application).

-export([start/2, stop/1]).

%% Takes the place of the roadrunner entry's module of the same name when
%% `build.sh` builds the image: one listener, with HTTP/3. The routes,
%% their handlers and everything else are that entry's.
start(_StartType, _StartArgs) ->
    {ok, SupPid} = roadrunner_httparena_sup:start_link(),
    ok = roadrunner_httparena_dataset:load(),
    ok = roadrunner_httparena_cache:new(),
    _ = roadrunner_httparena_db:start_pool(),
    {ok, _} = roadrunner:start_listener(httparena_h3, #{
        port => 8443,
        routes => roadrunner_httparena_handler:routes(),
        tls => [{certfile, "/certs/server.crt"}, {keyfile, "/certs/server.key"}],
        %% HTTP/3 on UDP. HTTP/2 and HTTP/1.1 share the port number on TCP,
        %% where clients learn of HTTP/3 from their `Alt-Svc`.
        protocols => [http2, http1, http3]
    }),
    {ok, SupPid}.

stop(_State) ->
    ok.
