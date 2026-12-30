import 'package:dox_core/dox_core.dart';
import 'package:httparena_dox/app/http/controllers/baseline.controller.dart';
import 'package:httparena_dox/app/http/controllers/database.controller.dart';
import 'package:httparena_dox/app/http/controllers/json.controller.dart';
import 'package:httparena_dox/app/http/controllers/spec.controller.dart';
import 'package:httparena_dox/app/http/controllers/websocket.controller.dart';

class ApiRouter extends Router {
  ApiRouter(this.baseline, this.json, this.database, this.webSocket, this.spec);

  final BaselineController baseline;
  final JsonController json;
  final DatabaseController database;
  final WebSocketController webSocket;
  final SpecController spec;

  @override
  void register() {
    Route.get('/baseline11', baseline.querySum);
    Route.post('/baseline11', baseline.sum);
    Route.get('/baseline2', baseline.querySum);
    Route.post('/echo', baseline.echo);
    Route.post('/parse', baseline.parse);
    Route.get('/pipeline', baseline.pipeline);
    Route.get('/delay/{ms}', baseline.delay);
    Route.get('/json/{count}', json.items);
    Route.post('/json', json.reorder);
    Route.get('/async-db', database.items);
    Route.get('/fortunes', database.fortunes);
    /// [] = same host only. A client with no Origin header (like the
    /// load generators) still connects.
    Route.websocket('/ws', webSocket.echo, allowedOrigins: <String>[]);

    /// For the h1 and h2 compliance suites. POST echoes the body.
    Route.get('/spec', spec.index);
    Route.options('/spec', spec.options);
    Route.post('/spec', baseline.echo);
    Route.get('/spec/headers', spec.headers);
    Route.post('/spec/headers', spec.headers);

    /// The files that the runner mounts, read from the disk per request.
    /// A client that accepts br or gzip gets the `.br` or `.gz` file.
    Route.staticFiles('/static', '/data/static', precompressed: true);
  }
}
