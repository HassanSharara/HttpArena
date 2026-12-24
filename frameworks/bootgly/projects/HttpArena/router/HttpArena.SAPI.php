<?php

namespace HttpArena\router;


use const GET;
use const HEAD;
use const JSON_PRESERVE_ZERO_FRACTION;
use const JSON_THROW_ON_ERROR;
use const JSON_UNESCAPED_SLASHES;
use const JSON_UNESCAPED_UNICODE;
use const OPTIONS;
use const POST;
use function count;
use function file_get_contents;
use function function_exists;
use function implode;
use function is_array;
use function is_numeric;
use function is_object;
use function json_decode;
use function json_encode;
use function max;
use function min;
use function strcmp;
use function usort;
use Generator;
use JsonException;
use Throwable;

use Bootgly\WPI\Nodes\HTTP_Server_CLI\Request;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Response;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Router;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Router\Middlewares\Compression;
use Bootgly\WPI\Nodes\HTTP_Server_CLI\Router\Middlewares\Decompression;
use Bootgly\WPI\Nodes\WS_Server_CLI\Events;
use Bootgly\WPI\Nodes\WS_Server_CLI\Message;
use Bootgly\WPI\Nodes\WS_Server_CLI\Session;
use Bootgly\WPI\Nodes\WS_Server_CLI\Upgrade;
use Web\App\Statics;


// ! The 50-item dataset HttpArena mounts, read once per worker
$Dataset = json_decode((string) @file_get_contents('/data/dataset.json'), true);
$Dataset = is_array($Dataset) ? $Dataset : [];

// # Integer query parameter, with a default
$Integer = static function (Request $Request, string $name, int $default): int {
   $value = $Request->queries[$name] ?? null;

   return is_numeric($value) ? (int) $value : $default;
};

// # Dynamic JSON array reorder for POST /json?k=<k>:
//   reverse every array at every depth and rotate right by k mod n,
//   mutating decoded stdClass objects in place so empty objects ({}),
//   case-distinct keys, and numeric-string keys ("0", "1", "2") stay objects.
if (! function_exists(__NAMESPACE__ . '\reorderArray')) {
   /**
    * @param array<int, mixed> $List
    * @return array<int, mixed>
    */
   function reorderArray (array $List, int $k): array
   {
      $n = count($List);
      if ($n < 2) {
         if ($n === 1) {
            $value = $List[0];
            if (is_array($value)) {
               $List[0] = reorderArray($value, $k);
            }
            else if (is_object($value)) {
               reorderObject($value, $k);
            }
         }

         return $List;
      }

      $r = $k % $n;
      $Out = [];
      for ($i = $r - 1; $i >= 0; $i--) {
         $value = $List[$i];
         if (is_array($value)) {
            $Out[] = reorderArray($value, $k);
         }
         else if (is_object($value)) {
            reorderObject($value, $k);
            $Out[] = $value;
         }
         else {
            $Out[] = $value;
         }
      }
      for ($i = $n - 1; $i >= $r; $i--) {
         $value = $List[$i];
         if (is_array($value)) {
            $Out[] = reorderArray($value, $k);
         }
         else if (is_object($value)) {
            reorderObject($value, $k);
            $Out[] = $value;
         }
         else {
            $Out[] = $value;
         }
      }

      return $Out;
   }

   function reorderObject (object $Object, int $k): void
   {
      foreach ($Object as $key => $value) {
         if (is_array($value)) {
            $Object->{$key} = reorderArray($value, $k);
         }
         else if (is_object($value)) {
            reorderObject($value, $k);
         }
      }
   }
}

$Compression = new Compression;
$Decompression = new Decompression;

// ! The Web platform's static-file handler, jailed to `static/` (a link to the mounted /data/static):
//   precompressed sidecars (.br/.gz) + bounded per-worker LRU cache with per-request live disk validation (default revalidate: 0.0)
$Statics = new Statics(path: 'static', precompressed: true);

// ! The WebSocket endpoint `/ws` upgrades to, built before the workers fork: every message comes back
//   as it arrived (text or binary). `anonymous`: the benchmark clients carry no identity
$Echo = new Upgrade(anonymous: true);
// ! Return non-empty payloads so Packages::reading() gathers pipelined echoes into one write;
//   only empty messages go through send() (a returned '' sends nothing in WS Encoder_)
$Echo->on(Events::MessageReceived, static function (Session $Session, Message $Message): null|string {
   if ($Message->payload === '') {
      $Session->send('', $Message->binary);

      return null;
   }

   return $Message->payload;
});

return static function (Request $Request, Response $Response, Router $Router) use ($Dataset, $Integer, $Compression, $Decompression, $Statics, $Echo): Generator
{
   yield $Router->route('/pipeline', function (Request $Request, Response $Response) {
      return $Response->Plaintext->send('ok');
   }, GET);

   yield $Router->route('/baseline11', function (Request $Request, Response $Response) {
      $sum = 0;
      foreach ($Request->queries as $value) {
         $sum += (int) $value;
      }

      // ? POST adds the body (Content-Length or chunked)
      if ($Request->method === 'POST') {
         $sum += (int) $Request->input;
      }

      return $Response->Plaintext->send((string) $sum);
   }, [GET, POST]);

   // # baseline-h2 (:8443) and baseline-h2c (:8082)
   yield $Router->route('/baseline2', function (Request $Request, Response $Response) {
      $sum = 0;
      foreach ($Request->queries as $value) {
         $sum += (int) $value;
      }

      return $Response->Plaintext->send((string) $sum);
   }, GET);

   // # static-h2 (:8443) and static-tls (:8081): precompressed sidecars + bounded LRU cache validated against disk per request
   yield $Router->route('/static/:file*', $Statics, [GET, HEAD]);

   // # 8gbit (:8081): the body comes back verbatim, Content-Length or chunked
   yield $Router->route('/echo', function (Request $Request, Response $Response) {
      return $Response(headers: ['Content-Type' => 'application/octet-stream'], body: $Request->input);
   }, POST);

   // # Compliance suites (h1 on :8080, h2 on :8443 and :8082): the same listeners, parser and router
   yield $Router->route('/', function (Request $Request, Response $Response) {
      return $Response->Plaintext->send('ok');
   }, [GET, HEAD]);

   yield $Router->route('/spec', function (Request $Request, Response $Response) {
      // ? POST: the body comes back verbatim, Content-Length or chunked
      if ($Request->method === 'POST') {
         return $Response(headers: ['Content-Type' => 'application/octet-stream'], body: $Request->input);
      }
      // ? OPTIONS: the methods the route accepts
      if ($Request->method === 'OPTIONS') {
         return $Response(headers: ['Allow' => 'GET, HEAD, POST, OPTIONS'], body: '');
      }

      // : GET and HEAD (the server drops the body of a HEAD response)
      return $Response->Plaintext->send('spec ok');
   }, [GET, HEAD, POST, OPTIONS]);

   // # Every request header as the server stored it, one `Name: Value` line per value
   yield $Router->route('/spec/headers', function (Request $Request, Response $Response) {
      $lines = [];
      foreach ($Request->headers as $name => $values) {
         foreach ((array) $values as $value) {
            $lines[] = "{$name}: {$value}";
         }
      }

      return $Response->Plaintext->send(implode("\n", $lines));
   }, [GET, POST]);

   // # Dynamic JSON round-trip (:8080): parse arbitrary JSON document, reorder every array by k, re-serialize
   yield $Router->route('/json', static function (Request $Request, Response $Response) use ($Integer) {
      $k = max(0, $Integer($Request, 'k', 0));

      try {
         $Document = json_decode($Request->input, false, 512, JSON_THROW_ON_ERROR);
      }
      catch (JsonException) {
         return $Response(code: 400, body: 'Bad Request');
      }

      if (is_array($Document)) {
         $Document = reorderArray($Document, $k);
      }
      else if (is_object($Document)) {
         reorderObject($Document, $k);
      }
      else {
         return $Response(code: 400, body: 'Bad Request');
      }

      try {
         $encoded = json_encode(
            $Document,
            JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_PRESERVE_ZERO_FRACTION | JSON_THROW_ON_ERROR
         );
      }
      catch (JsonException) {
         return $Response(code: 400, body: 'Bad Request');
      }

      return $Response->JSON->send($encoded);
   }, POST);

   yield $Router->route('/json/:count<int>', function (Request $Request, Response $Response) use ($Dataset, $Integer) {
      $count = max(0, min(50, (int) $this->Params->count));
      $multiplier = $Integer($Request, 'm', 1);

      $Items = [];
      for ($i = 0; $i < $count; $i++) {
         $Item = $Dataset[$i];
         $Item['total'] = $Item['price'] * $Item['quantity'] * $multiplier;
         $Items[] = $Item;
      }

      return $Response->JSON->send(
         json_encode(['items' => $Items, 'count' => $count], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES)
      );
   }, GET, middlewares: [$Compression]);

   // # Async delay: the request sleeps on the worker's timers — the worker
   //   serves every other connection meanwhile — then echoes its parameter
   yield $Router->route('/delay/:ms<int>', function (Request $Request, Response $Response) {
      $ms = (int) $this->Params->ms;

      // ? A client-chosen sleep is clamped: a parked request keeps its connection
      if ($ms > 10_000) {
         return $Response(code: 400, body: 'Bad Request');
      }
      // ? Zero is a delay too, and needs no deferral
      if ($ms === 0) {
         return $Response->Plaintext->send('0');
      }

      return $Response->defer(static function (Response $Response) use ($ms): void {
         $Response->sleep($ms / 1000);

         $Response->Plaintext->send((string) $ms);
      });
   }, GET);

   yield $Router->route('/async-db', function (Request $Request, Response $Response) use ($Integer) {
      $min = $Integer($Request, 'min', 10);
      $max = $Integer($Request, 'max', 50);
      $limit = max(1, min(50, $Integer($Request, 'limit', 50)));

      return $Response->defer(function (Response $Response) use ($min, $max, $limit): void {
         try {
            $Result = $Response->Database->fetch(
               'SELECT id, name, category, price, quantity, active, tags, rating_score, rating_count'
               . ' FROM items WHERE price BETWEEN $1 AND $2 LIMIT $3',
               [$min, $max, $limit]
            );

            $Items = [];
            foreach ($Result->rows as $row) {
               $Items[] = [
                  'id' => (int) $row['id'],
                  'name' => $row['name'],
                  'category' => $row['category'],
                  'price' => (int) $row['price'],
                  'quantity' => (int) $row['quantity'],
                  'active' => $row['active'] === true || $row['active'] === 't',
                  'tags' => is_array($row['tags']) ? $row['tags'] : json_decode((string) $row['tags'], true),
                  'rating' => ['score' => (int) $row['rating_score'], 'count' => (int) $row['rating_count']],
               ];
            }

            $Response->JSON->send(
               json_encode(['items' => $Items, 'count' => count($Items)], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES)
            );
         }
         catch (Throwable $Throwable) {
            $Response(code: 500, body: $Throwable->getMessage());
         }
      });
   }, GET);

   yield $Router->route('/fortunes', function (Request $Request, Response $Response) {
      return $Response->defer(function (Response $Response): void {
         try {
            $Result = $Response->Database->fetch('SELECT id, message FROM fortune');

            $Fortunes = [];
            foreach ($Result->rows as $row) {
               $Fortunes[] = [
                  'id' => (int) $row['id'],
                  'message' => (string) $row['message'],
               ];
            }
            $Fortunes[] = [
               'id' => 0,
               'message' => 'Additional fortune added at request time.',
            ];

            usort($Fortunes, static fn (array $a, array $b): int => strcmp($a['message'], $b['message']));

            $Response->View->send('fortunes', ['fortunes' => $Fortunes]);
         }
         catch (Throwable $Throwable) {
            $Response(code: 500, body: $Throwable->getMessage());
         }
      });
   }, GET);

   // # echo-ws, echo-ws-pipeline and echo-ws-limited (:8080): the HTTP server's own port
   yield $Router->route('/ws', function (Request $Request, Response $Response) use ($Echo) {
      return $Response->upgrade($Echo);
   }, GET);

   // # Resilience parser-differential target: Decompression (gzip/deflate) + standard Request body parsers (JSON, form, multipart)
   yield $Router->route('/parse', function (Request $Request, Response $Response) {
      $count = count($Request->fields) + count($Request->files);
      $_ = $Request->input;

      return $Response->Plaintext->send((string) $count);
   }, POST, middlewares: [$Decompression]);

   yield $Router->route('/*', function (Request $Request, Response $Response) {
      return $Response(code: 404, body: 'Not Found');
   });
};
