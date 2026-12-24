/// The limits, repeats and error translation of the backend's HTTP client.
///
/// Anything about time runs on the fake clock with a scripted server; the
/// real sockets are local ones, and no result there depends on their speed.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:battuta/core/services/backend_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _host = 'http://backend.test';

/// A server whose answers the test decides.
class _Scripted extends http.BaseClient {
  _Scripted([this.answer]);

  /// Without it nothing ever answers.
  Future<http.StreamedResponse> Function(http.BaseRequest request, int n)?
  answer;

  final sent = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sent.add(request);
    return answer?.call(request, sent.length) ??
        Completer<http.StreamedResponse>().future;
  }
}

/// How a request ended, if it did.
class _Outcome {
  _Outcome(Future<http.StreamedResponse> response) {
    response.then(
      (r) async {
        status = r.statusCode;
        try {
          body = utf8.decode(await r.stream.toBytes());
        } catch (e) {
          error = e;
        }
      },
      onError: (Object e) {
        error = e;
      },
    );
  }

  int? status;
  String? body;
  Object? error;

  bool get done => status != null || error != null;
}

http.StreamedResponse _ok([String body = '[]']) =>
    http.StreamedResponse(Stream.value(utf8.encode(body)), 200);

TypeMatcher<NoConnectionException> _lost({required bool timedOut}) =>
    isA<NoConnectionException>().having(
      (e) => e.timedOut,
      'timedOut',
      timedOut,
    );

http.Request _request(String method, String path) =>
    http.Request(method, Uri.parse('$_host$path'));

/// A client on real sockets that waits a long time unless told otherwise.
BackendHttpClient _real({
  BackendLimits limits = const BackendLimits(
    retryDelay: Duration.zero,
    retryWindow: Duration(minutes: 1),
  ),
  HttpClient? io,
}) {
  final client = BackendHttpClient(
    inner: IOClient(io ?? backendIoHttpClient()),
    limits: limits,
  );
  addTearDown(client.close);
  return client;
}

Future<HttpServer> _server(void Function(HttpRequest request) handle) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen(handle, onError: (_) {});
  return server;
}

Uri _at(HttpServer server, String path) =>
    Uri.parse('http://127.0.0.1:${server.port}$path');

int _int(Socket socket, int level, int option) {
  final raw = socket.getRawOption(RawSocketOption(level, option, Uint8List(4)));
  return ByteData.sublistView(raw).getInt32(0, Endian.host);
}

void main() {
  // The test binding answers every request itself; these sockets are real.
  setUp(() => HttpOverrides.global = null);

  group('limits', () {
    const limits = BackendLimits();
    final rows = <(String, String, Duration, int)>[
      ('GET', '/rest/v1/songs', limits.read, 1),
      ('HEAD', '/rest/v1/songs', limits.read, 1),
      ('POST', '/rest/v1/rpc/my_organizations', limits.read, 1),
      ('POST', '/auth/v1/token', limits.token, 1),
      ('POST', '/auth/v1/logout', limits.authWrite, 1),
      ('PUT', '/auth/v1/user', limits.authWrite, 1),
      ('POST', '/storage/v1/object/avatars/a.jpg', limits.storageWrite, 1),
      ('DELETE', '/storage/v1/object/avatars', limits.storageWrite, 1),
    ];
    for (final (method, path, limit, tries) in rows) {
      testWidgets('$method $path is given up after ${limit.inSeconds} s', (
        tester,
      ) async {
        final server = _Scripted();
        final client = BackendHttpClient(inner: server);
        final outcome = _Outcome(client.send(_request(method, path)));

        await tester.pump(limit - const Duration(milliseconds: 1));
        expect(outcome.done, isFalse);
        await tester.pump(const Duration(milliseconds: 1));
        expect(outcome.error, _lost(timedOut: true));
        // A timeout is never repeated.
        await tester.pump(const Duration(minutes: 1));
        expect(server.sent, hasLength(tries));
      });
    }

    for (final (method, path) in [
      ('POST', '/rest/v1/songs'),
      ('PATCH', '/rest/v1/songs'),
      ('DELETE', '/rest/v1/songs'),
      ('POST', '/rest/v1/rpc/move_version'),
    ]) {
      testWidgets('$method $path has no limit on its answer', (tester) async {
        final answer = Completer<http.StreamedResponse>();
        final server = _Scripted((_, _) => answer.future);
        final client = BackendHttpClient(inner: server);
        final outcome = _Outcome(client.send(_request(method, path)));

        await tester.pump(const Duration(hours: 1));
        expect(outcome.done, isFalse);
        answer.complete(_ok());
        await tester.pump();
        expect(outcome.status, 200);
        expect(server.sent, hasLength(1));
      });
    }

    testWidgets('an answer slower in total than the limit succeeds', (
      tester,
    ) async {
      final chunks = StreamController<List<int>>();
      final server = _Scripted(
        (_, _) async => http.StreamedResponse(chunks.stream, 200),
      );
      final client = BackendHttpClient(inner: server);
      final request = _request('GET', '/rest/v1/songs');
      http.StreamedResponse? response;
      unawaited(client.send(request).then((r) => response = r));

      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 14));
        chunks.add(utf8.encode('$i'));
      }
      expect(response, isNull);
      unawaited(chunks.close());
      await tester.pump();
      expect(response!.request, same(request));
      expect(await response!.stream.bytesToString(), '01234');
    });

    testWidgets('a read that stops mid-answer fails and is not repeated', (
      tester,
    ) async {
      final chunks = StreamController<List<int>>();
      final server = _Scripted(
        (_, _) async => http.StreamedResponse(chunks.stream, 200),
      );
      final client = BackendHttpClient(inner: server);
      final outcome = _Outcome(client.send(_request('GET', '/rest/v1/songs')));
      await tester.pump();
      chunks.add(utf8.encode('['));
      await tester.pump(const Duration(seconds: 15));
      expect(outcome.error, _lost(timedOut: true));
      await tester.pump(const Duration(minutes: 1));
      expect(server.sent, hasLength(1));
    });
  });

  group('repeats', () {
    Future<http.StreamedResponse> drop(http.BaseRequest _, int _) async =>
        throw const SocketException('Connection refused');

    testWidgets('a lost GET is sent once more, after half a second', (
      tester,
    ) async {
      final server = _Scripted(drop);
      final client = BackendHttpClient(inner: server);
      final outcome = _Outcome(client.send(_request('GET', '/rest/v1/songs')));
      await tester.pump(const Duration(milliseconds: 499));
      expect(server.sent, hasLength(1));
      expect(outcome.done, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(server.sent, hasLength(2));
      expect(server.sent[1], isNot(same(server.sent[0])));
      expect(outcome.error, _lost(timedOut: false));
    });

    for (final (method, path) in [
      ('POST', '/rest/v1/songs'),
      ('POST', '/rest/v1/rpc/my_organizations'),
      ('POST', '/auth/v1/token'),
      ('POST', '/storage/v1/object/avatars/a.jpg'),
    ]) {
      testWidgets('a lost $method $path is sent once', (tester) async {
        final server = _Scripted(drop);
        final client = BackendHttpClient(inner: server);
        final outcome = _Outcome(client.send(_request(method, path)));
        await tester.pump(const Duration(minutes: 1));
        expect(outcome.error, _lost(timedOut: false));
        expect(server.sent, hasLength(1));
      });
    }

    testWidgets('a read that failed late is not repeated', (tester) async {
      final answer = Completer<http.StreamedResponse>();
      final server = _Scripted((_, _) => answer.future);
      final client = BackendHttpClient(inner: server);
      final outcome = _Outcome(client.send(_request('GET', '/rest/v1/songs')));
      await tester.pump(const Duration(seconds: 3));
      answer.completeError(const SocketException('Connection reset'));
      await tester.pump(const Duration(minutes: 1));
      expect(outcome.error, _lost(timedOut: false));
      expect(server.sent, hasLength(1));
    });

    testWidgets('a read cut after its first byte is not repeated', (
      tester,
    ) async {
      final server = _Scripted(
        (_, _) async => http.StreamedResponse(
          Stream.error(http.ClientException('Connection closed')),
          200,
        ),
      );
      final client = BackendHttpClient(inner: server);
      final outcome = _Outcome(client.send(_request('GET', '/rest/v1/songs')));
      await tester.pump(const Duration(minutes: 1));
      expect(outcome.error, _lost(timedOut: false));
      expect(server.sent, hasLength(1));
    });
  });

  group('errors', () {
    for (final (name, error, timedOut) in <(String, Object, bool)>[
      ('a refused connection', const SocketException('refused'), false),
      (
        'a connection timeout',
        const SocketException('HTTP connection timed out after 8s'),
        true,
      ),
      (
        'a connection the system gave up on',
        const SocketException('x', osError: OSError('timeout', 60)),
        true,
      ),
      ('a failed handshake', const HandshakeException('bad'), false),
      ('a broken request', const HttpException('closed'), false),
      ('a client error', http.ClientException('closed'), false),
    ]) {
      testWidgets('$name is "no connection", also for a write', (tester) async {
        final server = _Scripted((_, _) async => throw error);
        final client = BackendHttpClient(inner: server);
        for (final path in ['/rest/v1/songs', '/auth/v1/token']) {
          final outcome = _Outcome(client.send(_request('POST', path)));
          await tester.pump();
          expect(outcome.error, _lost(timedOut: timedOut));
        }
      });
    }

    testWidgets('a write whose answer is cut is "no connection"', (
      tester,
    ) async {
      final server = _Scripted(
        (_, _) async => http.StreamedResponse(
          Stream.error(const SocketException('reset')),
          201,
        ),
      );
      final client = BackendHttpClient(inner: server);
      final outcome = _Outcome(client.send(_request('POST', '/rest/v1/songs')));
      await tester.pump();
      expect(outcome.error, _lost(timedOut: false));
    });

    test('the caller\'s own abort passes through unchanged', () async {
      final arrived = Completer<void>();
      final server = await _server((_) => arrived.complete());
      final abort = Completer<void>();
      final expectation = expectLater(
        _real().send(
          http.AbortableRequest(
            'GET',
            _at(server, '/rest/v1/songs'),
            abortTrigger: abort.future,
          ),
        ),
        throwsA(
          allOf(
            isA<http.RequestAbortedException>(),
            isNot(isA<NoConnectionException>()),
          ),
        ),
      );
      await arrived.future;
      abort.complete();
      await expectation;
    });
  });

  group('on real sockets', () {
    test('a dropped connection: a read 2 tries, a write 1', () async {
      var connections = 0;
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((socket) {
        connections++;
        socket.destroy();
      });
      final client = _real();
      final url = Uri.parse('http://127.0.0.1:${server.port}/rest/v1/songs');

      await expectLater(client.get(url), throwsA(_lost(timedOut: false)));
      expect(connections, 2);
      await expectLater(
        client.post(url, body: '{}'),
        throwsA(_lost(timedOut: false)),
      );
      expect(connections, 3);
    });

    test('a connection that is never made times out at once', () async {
      // Accepts TCP and never answers the TLS handshake.
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final open = <Socket>[];
      addTearDown(() async {
        for (final socket in open) {
          socket.destroy();
        }
        await server.close();
      });
      server.listen(open.add);
      final client = _real(
        io: backendIoHttpClient(
          connectionTimeout: const Duration(milliseconds: 300),
        ),
      );

      await expectLater(
        client.post(
          Uri.parse('https://127.0.0.1:${server.port}/rest/v1/songs'),
        ),
        throwsA(_lost(timedOut: true)),
      );
    });

    test('a server that never answers is given up on', () async {
      final server = await _server((_) {});
      final client = _real(
        limits: const BackendLimits(read: Duration(milliseconds: 300)),
      );
      await expectLater(
        client.get(_at(server, '/rest/v1/songs')),
        throwsA(_lost(timedOut: true)),
      );
    });

    test('a write answered after the read limit arrives once', () async {
      var writes = 0;
      final held = Completer<HttpRequest>();
      final server = await _server((request) {
        if (request.method != 'POST') return;
        writes++;
        held.complete(request);
      });
      final client = _real(
        limits: const BackendLimits(read: Duration(milliseconds: 500)),
      );

      var done = false;
      final write = client
          .post(_at(server, '/rest/v1/songs'), body: '{"a":1}')
          .whenComplete(() => done = true);
      final request = await held.future;
      // A read sent after it has already been given up.
      await expectLater(
        client.get(_at(server, '/rest/v1/songs')),
        throwsA(_lost(timedOut: true)),
      );
      expect(done, isFalse);
      request.response.statusCode = 201;
      await request.response.close();
      expect((await write).statusCode, 201);
      expect(writes, 1);
    });

    test('an upload keeps its body and its boundary', () async {
      String? type;
      var body = '';
      final server = await _server((request) async {
        type = request.headers.contentType?.mimeType;
        body = await utf8.decodeStream(request);
        request.response
          ..headers.contentType = ContentType.json
          ..write('{"Key":"avatars/a.jpg"}');
        await request.response.close();
      });
      final client = SupabaseClient(
        'http://127.0.0.1:${server.port}',
        'anon',
        httpClient: _real(),
      );
      addTearDown(client.dispose);

      await client.storage
          .from('avatars')
          .uploadBinary('a.jpg', Uint8List.fromList(utf8.encode('PHOTO')));
      expect(type, 'multipart/form-data');
      expect(body, contains('PHOTO'));
    });

    test('HTML with status 200 is an error, not an empty list', () async {
      final server = await _server((request) {
        request.response
          ..headers.contentType = ContentType.html
          ..write('<html>Sign in to this network</html>')
          ..close();
      });
      final client = SupabaseClient(
        'http://127.0.0.1:${server.port}',
        'anon',
        httpClient: _real(),
      );
      addTearDown(client.dispose);

      await expectLater(
        client.from('songs').select(),
        throwsA(isA<PostgrestException>()),
      );
    });

    test('behind from(), an offline read makes 2 tries, not 8', () async {
      var connections = 0;
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((socket) {
        connections++;
        socket.destroy();
      });
      final client = SupabaseClient(
        'http://127.0.0.1:${server.port}',
        'anon',
        httpClient: _real(),
      );
      addTearDown(client.dispose);

      await expectLater(
        client.from('songs').select(),
        throwsA(isA<NoConnectionException>()),
      );
      expect(connections, 2);
    });
  });

  group('connections', () {
    Future<Socket> connect(KeepAliveOptions options) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((socket) {
        // The client destroys it: a reset here is expected.
        socket.done.ignore();
        socket
          ..listen((_) {}, onError: (_) {})
          ..add([1]);
      });
      final task = await connectWithKeepAlive(
        Uri.parse('http://127.0.0.1:${server.port}'),
        null,
        null,
        keepAlive: options,
      );
      final socket = await task.socket;
      addTearDown(socket.destroy);
      return socket;
    }

    test('keepalive is set: 20 s idle, 4 probes 5 s apart', () async {
      const options = KeepAliveOptions.darwin;
      final socket = await connect(options);
      expect(_int(socket, options.socketLevel, options.keepAlive), isNot(0));
      expect(_int(socket, KeepAliveOptions.tcpLevel, options.idle), 20);
      expect(_int(socket, KeepAliveOptions.tcpLevel, options.interval), 5);
      expect(_int(socket, KeepAliveOptions.tcpLevel, options.count), 4);
    }, testOn: 'mac-os');

    test('a refused option leaves a working connection', () async {
      final socket = await connect(
        const KeepAliveOptions(
          socketLevel: 0xffff,
          keepAlive: 0x7ffff,
          idle: 0x7ffff,
          interval: 0x7ffff,
          count: 0x7ffff,
        ),
      );
      expect(await socket.first, [1]);
    });

    String? noOpenssl;
    try {
      Process.runSync('openssl', ['version']);
    } on ProcessException catch (e) {
      noOpenssl =
          'openssl, which makes the test certificate, cannot be run: '
          '${e.message}';
    }

    group('TLS', () {
      late SecurityContext serverContext;
      late String certificate;

      setUpAll(() async {
        final dir = await Directory.systemTemp.createTemp('battuta_tls');
        addTearDown(() => dir.delete(recursive: true));
        certificate = '${dir.path}/cert.pem';
        final key = '${dir.path}/key.pem';
        final made = await Process.run('openssl', [
          'req', '-x509', '-newkey', 'rsa:2048', '-nodes', //
          '-days', '1', '-subj', '/CN=localhost',
          '-addext', 'subjectAltName=DNS:localhost',
          '-addext', 'extendedKeyUsage=serverAuth', // macOS insists
          '-keyout', key, '-out', certificate,
        ]);
        expect(made.exitCode, 0, reason: '${made.stderr}');
        serverContext = SecurityContext()
          ..useCertificateChain(certificate)
          ..usePrivateKey(key);
      });

      Future<int> secureServer() async {
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverContext,
        );
        addTearDown(() => server.close(force: true));
        server.listen((request) => request.response.close(), onError: (_) {});
        return server.port;
      }

      test('an unknown certificate is refused', () async {
        final port = await secureServer();
        await expectLater(
          _real().get(Uri.parse('https://localhost:$port/rest/v1/songs')),
          throwsA(
            _lost(timedOut: false)
                .having((e) => e.message, 'message', contains('Handshake')),
          ),
        );
      });

      test('a certificate for another name is refused', () async {
        final port = await secureServer();
        // The certificate names localhost only.
        final connected = connectWithKeepAlive(
          Uri.parse('https://127.0.0.1:$port'),
          null,
          null,
          context: SecurityContext()..setTrustedCertificates(certificate),
        ).then((task) => task.socket);
        await expectLater(connected, throwsA(isA<HandshakeException>()));
      });

      test('a trusted one connects, with keepalive', () async {
        final port = await secureServer();
        const options = KeepAliveOptions.darwin;
        final task = await connectWithKeepAlive(
          Uri.parse('https://localhost:$port'),
          null,
          null,
          keepAlive: options,
          context: SecurityContext()..setTrustedCertificates(certificate),
        );
        final socket = await task.socket;
        addTearDown(socket.destroy);
        expect(socket, isA<SecureSocket>());
        expect(_int(socket, KeepAliveOptions.tcpLevel, options.idle), 20);
      }, testOn: 'mac-os');
    }, skip: noOpenssl);

    test('https through a proxy asks it for a tunnel', () async {
      final asked = Completer<String>();
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(proxy.close);
      proxy.listen((socket) {
        socket.listen((bytes) {
          if (!asked.isCompleted) asked.complete(latin1.decode(bytes));
          socket.destroy();
        });
      });
      final io = backendIoHttpClient()
        ..findProxy = (_) => 'PROXY 127.0.0.1:${proxy.port}';
      final client = _real(io: io);

      await expectLater(
        client.post(Uri.parse('https://backend.invalid/rest/v1/songs')),
        throwsA(_lost(timedOut: false)),
      );
      expect(await asked.future, startsWith('CONNECT backend.invalid:443 '));
    });
  });
}
