/// Battuta — the HTTP client behind every backend request.
///
/// Decides how long each request may wait, which ones are sent a second time,
/// and turns every lost connection into one [NoConnectionException].
///
/// **No write is ever sent twice, and a database write is never cut**: only a
/// connection that could not be made (nothing was sent) and TCP keepalive (no
/// sign of the server at all) end one.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// The connection was lost, or nothing answered in time.
///
/// A [http.RequestAbortedException] on purpose: postgrest rethrows that type
/// without its own retries (which `SupabaseClient.from()` cannot turn off).
class NoConnectionException extends http.RequestAbortedException {
  NoConnectionException(this.reason, [Uri? uri, this.timedOut = false])
    : super(uri);

  final String reason;

  /// Something hung until a time limit, rather than failing at once.
  final bool timedOut;

  @override
  String get message => reason;
}

/// How long a request may wait. A `null` limit means only the connection has
/// one (`HttpClient.connectionTimeout`).
class BackendLimits {
  const BackendLimits({
    this.read = const Duration(seconds: 15),
    this.token = const Duration(seconds: 15),
    this.authWrite = const Duration(seconds: 30),
    this.storageWrite = const Duration(seconds: 60),
    this.retryDelay = const Duration(milliseconds: 500),
    this.retryWindow = const Duration(seconds: 2),
  });

  /// Longest wait without a single byte of the answer; no total limit.
  final Duration read;

  /// The same for `/auth/v1/token`, other auth writes and Storage writes.
  final Duration token;
  final Duration authWrite;
  final Duration storageWrite;

  /// A read that failed within [retryWindow] is sent once more after
  /// [retryDelay].
  final Duration retryDelay;
  final Duration retryWindow;
}

/// Database functions that only read (all `stable` in the migrations).
const readOnlyFunctions = {
  'my_organizations',
  'organization_quota',
  'search_profiles',
  'search_songs',
  'members_available_on',
  'is_username_available',
};

/// The probe and the client of each `SupabaseClient`, which does not give
/// back the client it was built with.
final backendHttpClients = Expando<BackendHttpClient>();

class BackendHttpClient extends http.BaseClient {
  BackendHttpClient({http.Client? inner, this.limits = const BackendLimits()})
    : _inner = inner ?? IOClient(backendIoHttpClient());

  final http.Client _inner;
  final BackendLimits limits;

  Future<void>? _probe;

  /// Asks [url] whether the server can be reached; any answer counts. Calls
  /// made while one is running share it. Fails with [NoConnectionException].
  Future<void> probe(Uri url) {
    return _probe ??= () async {
      try {
        final response = await send(http.Request('GET', url));
        await response.stream.drain<void>();
      } finally {
        _probe = null;
      }
    }();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final segments = request.url.pathSegments;
    final isRead = request.method == 'GET' || request.method == 'HEAD';
    if (isRead) {
      return _read(request, repeat: true);
    }
    if (segments.contains('rpc') && readOnlyFunctions.contains(segments.last)) {
      return _read(request, repeat: false);
    }
    final limit = segments.contains('auth')
        ? (segments.last == 'token' ? limits.token : limits.authWrite)
        : segments.contains('storage')
        ? limits.storageWrite
        : null;
    return limit == null ? _passThrough(request) : _limited(request, limit);
  }

  @override
  void close() => _inner.close();

  /// A database write: sent as it is, only its errors are renamed.
  Future<http.StreamedResponse> _passThrough(http.BaseRequest request) async {
    final http.StreamedResponse response;
    try {
      response = await _inner.send(request);
    } catch (e, st) {
      Error.throwWithStackTrace(_lost(e, request.url), st);
    }
    return _withStream(
      response,
      request,
      response.stream.handleError((Object e, StackTrace st) {
        Error.throwWithStackTrace(_lost(e, request.url), st);
      }),
    );
  }

  /// A write with a limit, really aborted when it is reached.
  Future<http.StreamedResponse> _limited(
    http.BaseRequest request,
    Duration limit,
  ) => _within(
    request,
    limit,
    (abort) => _AbortableCopy(request, abort),
    onByte: () {},
  );

  Future<http.StreamedResponse> _read(
    http.BaseRequest request, {
    required bool repeat,
  }) async {
    // Only a plain request can be built again.
    if (request is! http.Request) {
      return _limited(request, limits.read);
    }
    var fresh = true;
    var answered = false;
    final window = Timer(limits.retryWindow, () => fresh = false);
    Future<http.StreamedResponse> attempt() => _within(
      request,
      limits.read,
      (abort) => _copyOf(request, abort),
      onByte: () => answered = true,
    );
    try {
      try {
        return await attempt();
      } on NoConnectionException catch (e) {
        if (!repeat || e.timedOut || answered || !fresh) rethrow;
      }
      await Future<void>.delayed(limits.retryDelay);
      return await attempt();
    } finally {
      window.cancel();
    }
  }

  /// Sends what [build] makes of [request] and reads the whole answer, giving
  /// up after [limit] without a byte.
  Future<http.StreamedResponse> _within(
    http.BaseRequest request,
    Duration limit,
    http.BaseRequest Function(Future<void> abort) build, {
    required void Function() onByte,
  }) async {
    final abort = Completer<void>();
    final expired = Completer<http.StreamedResponse>();
    Timer? timer;
    void arm() {
      timer?.cancel();
      timer = Timer(limit, () {
        // Failed here, not by the abort: that one only takes effect once the
        // connection is made.
        expired.completeError(
          NoConnectionException(
            'No answer from the server in ${limit.inSeconds} s.',
            request.url,
            true,
          ),
        );
        abort.complete();
      });
    }

    final caller = request is http.Abortable ? request.abortTrigger : null;
    final trigger = caller == null
        ? abort.future
        : Future.any([caller, abort.future]);

    Future<http.StreamedResponse> exchange() async {
      try {
        final response = await _inner.send(build(trigger));
        onByte();
        if (abort.isCompleted) {
          // Too late: let go of the connection.
          response.stream.listen((_) {}, onError: (_) {}).cancel().ignore();
          return response;
        }
        arm();
        // No copies: a first sync reads megabytes on the UI thread.
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          if (!abort.isCompleted) arm();
          bytes.add(chunk);
        }
        return _withStream(response, request, Stream.value(bytes.takeBytes()));
      } catch (e) {
        throw _lost(e, request.url);
      }
    }

    arm();
    try {
      return await Future.any([exchange(), expired.future]);
    } finally {
      timer?.cancel();
    }
  }

  /// What [error] means: a lost connection, or itself (also the caller's own
  /// abort).
  Object _lost(Object error, Uri url) => switch (error) {
    http.RequestAbortedException() => error,
    SocketException() => NoConnectionException(
      'No connection: ${error.message}',
      url,
      _isTimeout(error),
    ),
    http.ClientException(:final message) => NoConnectionException(
      'No connection: $message',
      url,
    ),
    // Not wrapped by IOClient.
    TlsException(:final message) || HttpException(:final message) =>
      NoConnectionException('No connection: $message', url),
    _ => error,
  };

  /// `HttpClient.connectionTimeout` arrives as a [SocketException], as does a
  /// connection the system gave up on (ETIMEDOUT: macOS 60, Linux 110,
  /// Windows 10060).
  bool _isTimeout(SocketException error) =>
      error.message.contains('timed out') ||
      const {60, 110, 10060}.contains(error.osError?.errorCode);

  http.StreamedResponse _withStream(
    http.StreamedResponse response,
    http.BaseRequest request,
    Stream<List<int>> stream,
  ) => http.StreamedResponse(
    stream,
    response.statusCode,
    contentLength: response.contentLength,
    request: request,
    headers: response.headers,
    isRedirect: response.isRedirect,
    persistentConnection: response.persistentConnection,
    reasonPhrase: response.reasonPhrase,
  );

  http.Request _copyOf(http.Request request, Future<void> abort) =>
      http.AbortableRequest(request.method, request.url, abortTrigger: abort)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection;
}

/// Any request (also a multipart one) with an abort trigger; sent once.
class _AbortableCopy extends http.BaseRequest with http.Abortable {
  _AbortableCopy(this._original, this.abortTrigger)
    : super(_original.method, _original.url) {
    followRedirects = _original.followRedirects;
    maxRedirects = _original.maxRedirects;
    persistentConnection = _original.persistentConnection;
  }

  final http.BaseRequest _original;

  @override
  final Future<void>? abortTrigger;

  @override
  http.ByteStream finalize() {
    // A multipart request names its boundary only when finalized.
    final body = _original.finalize();
    headers.addAll(_original.headers);
    contentLength = _original.contentLength;
    super.finalize();
    return body;
  }
}

/// The socket numbers of TCP keepalive: they differ between systems.
class KeepAliveOptions {
  const KeepAliveOptions({
    required this.socketLevel,
    required this.keepAlive,
    required this.idle,
    required this.interval,
    required this.count,
  });

  final int socketLevel;
  final int keepAlive;
  final int idle;
  final int interval;
  final int count;

  static const tcpLevel = 6;

  /// Seconds without a byte before the first probe, seconds between probes,
  /// and how many go unanswered before the connection is closed: about 40 s.
  static const idleSeconds = 20;
  static const intervalSeconds = 5;
  static const probes = 4;

  static const darwin = KeepAliveOptions(
    socketLevel: 0xffff,
    keepAlive: 0x0008,
    idle: 0x10,
    interval: 0x101,
    count: 0x102,
  );

  static const android = KeepAliveOptions(
    socketLevel: 1,
    keepAlive: 9,
    idle: 4,
    interval: 5,
    count: 6,
  );

  /// Those of this system, or `null` where they are not known.
  static KeepAliveOptions? get current => Platform.isMacOS || Platform.isIOS
      ? darwin
      : Platform.isAndroid
      ? android
      : null;

  /// Turns keepalive on; a system that refuses is left as it was.
  void apply(Socket socket) {
    try {
      socket
        ..setRawOption(RawSocketOption.fromInt(socketLevel, keepAlive, 1))
        ..setRawOption(RawSocketOption.fromInt(tcpLevel, idle, idleSeconds))
        ..setRawOption(
          RawSocketOption.fromInt(tcpLevel, interval, intervalSeconds),
        )
        ..setRawOption(RawSocketOption.fromInt(tcpLevel, count, probes));
    } catch (_) {
      // Go on without it.
    }
  }
}

/// Opens a connection the way `HttpClient` does by itself, then turns
/// keepalive on: TLS with the usual certificate checks for direct https, a
/// plain socket to a proxy (the tunnel is made over it), and cancel passed on.
/// [context] is only for tests.
Future<ConnectionTask<Socket>> connectWithKeepAlive(
  Uri url,
  String? proxyHost,
  int? proxyPort, {
  KeepAliveOptions? keepAlive,
  SecurityContext? context,
}) async {
  final ConnectionTask<Socket> task;
  if (proxyHost != null && proxyPort != null) {
    task = await Socket.startConnect(proxyHost, proxyPort);
  } else if (url.isScheme('https')) {
    task = await SecureSocket.startConnect(
      url.host,
      url.port,
      context: context,
    );
  } else {
    task = await Socket.startConnect(url.host, url.port);
  }
  return ConnectionTask.fromSocket(
    task.socket.then((socket) {
      keepAlive?.apply(socket);
      return socket;
    }),
    task.cancel,
  );
}

/// The `HttpClient` of the app. A connection not made in [connectionTimeout]
/// (DNS, TCP and TLS together) has sent nothing, so failing it is safe.
HttpClient backendIoHttpClient({
  Duration connectionTimeout = const Duration(seconds: 8),
}) => HttpClient()
  ..connectionTimeout = connectionTimeout
  ..connectionFactory = (url, proxyHost, proxyPort) => connectWithKeepAlive(
    url,
    proxyHost,
    proxyPort,
    keepAlive: KeepAliveOptions.current,
  );
