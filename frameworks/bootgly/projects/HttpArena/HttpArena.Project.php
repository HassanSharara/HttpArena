<?php

namespace HttpArena;


use function is_readable;
use function max;
use function shell_exec;

use Bootgly\API\Endpoints\Server\Modes;
use Bootgly\API\Projects\Project;
use Bootgly\WPI\Modules\HTTP\Protocols;
use Bootgly\WPI\Nodes\HTTP_Server_CLI;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Configs as ServerConfigs;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Configs\Listener;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Events;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Response\Configs as ResponseConfigs;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Response\Resources\Database;


return new Project(
   name: 'HttpArena',
   description: 'Bootgly HTTP Server CLI entry of the HttpArena benchmark',
   version: '1.0.0',
   author: 'Bootgly',
   exportable: false,

   boot: function (array $arguments = [], array $options = []): void {
      // ! The certificate pair HttpArena mounts for the TLS profiles
      $certificate = '/certs/server.crt';
      $key = '/certs/server.key';

      // # Additional listeners served under the same master and worker pool:
      //   :8082 cleartext h2c-only, plus :8081 HTTPS HTTP/1.1-only and :8443 HTTPS Auto when certs are mounted
      $Listeners = [
         new Listener(
            port: 8082,
            protocols: Protocols::HTTP2
         ),
      ];
      if (is_readable($certificate) && is_readable($key)) {
         $TLS = [
            'local_cert' => $certificate,
            'local_pk' => $key,
            'verify_peer' => false,
         ];

         $Listeners[] = new Listener(
            port: 8081,
            secure: $TLS + ['alpn_protocols' => 'http/1.1'],
            protocols: Protocols::HTTP1
         );
         $Listeners[] = new Listener(
            port: 8443,
            secure: $TLS,
            protocols: Protocols::Auto
         );
      }

      // # `start -f` keeps the server in the foreground, as a container needs
      $Server = new HTTP_Server_CLI(isset($options['f']) ? Modes::Foreground : Modes::Daemon);

      $Server
         ->configure(
            new ServerConfigs(
               host: '0.0.0.0',
               port: 8080,
               // # One worker per available core, shared across every listener
               workers: max(1, (int) shell_exec('nproc')),
               protocols: Protocols::Auto,
               // # Lift the 10k/worker default so Poll::$capacity tracks RLIMIT_NOFILE
               //   across CON-1M / uneven-con, and keep held sockets alive
               //   past the CON-1M step ramp and 20s uneven-con quiet window
               maxConnections: 0,
               connectionIdleTimeout: 120,
               Listeners: $Listeners
            ),
            new ResponseConfigs(
               Resources: ['Database' => Database::provide(__DIR__ . '/configs/')]
            )
         )
         ->on(Events::RequestReceived, require __DIR__ . '/router/HttpArena.SAPI.php')
         ->start();
   }
);
