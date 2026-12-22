/// Battuta — Local LAN WebSocket Live Stage Synchronization Service.
///
/// Implements [LiveSyncService] using pure `dart:io` WebSockets and HTTP server.
/// The director publishes the set, its position and what comes next
/// (protocol v2, see `live_frames.dart`); followers receive them.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../domain/models/live_frames.dart';
import '../domain/models/live_join_address.dart';
import '../domain/services/live_sync_service.dart';

/// Why a follower could not join.
enum LiveConnectFailure { timeout, unreachable }

/// Thrown by [LanWebSocketSyncService.connect]. [message] is English, for
/// logs; the UI maps [reason] to a localized string.
class LiveConnectException implements Exception {
  const LiveConnectException(this.reason, this.message);

  final LiveConnectFailure reason;
  final String message;

  @override
  String toString() => 'LiveConnectException: $message';
}

/// Thrown by [LanWebSocketSyncService.startDirectorServer] when a Leave or a
/// join arrived while the start was running.
class LiveHostCancelled implements Exception {
  const LiveHostCancelled();

  @override
  String toString() => 'LiveHostCancelled';
}

class LanWebSocketSyncService implements LiveSyncService {
  LanWebSocketSyncService({
    LiveSyncMode initialMode = LiveSyncMode.follower,
    this.deviceName = 'Battuta',
    this.connectTimeout = const Duration(seconds: 5),
    this.reconnectDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 5),
    ],
  }) : _mode = initialMode;

  /// Sent to the director as `hello` so it can list who is connected.
  String deviceName;

  /// How long a follower waits for the director before giving up.
  final Duration connectTimeout;

  /// Waits between reconnect attempts; the last one repeats until Leave.
  final List<Duration> reconnectDelays;

  /// Address and port of the director this follower belongs to, kept so a
  /// dropped connection can be re-established. `null` when not following.
  ({String host, int port})? _target;

  /// Bumped on every connect / disconnect so a stale reconnect loop stops.
  int _generation = 0;

  /// Bumped on every Leave and join, never by a start, so a start that was
  /// asked for before one of them gives up instead of undoing it.
  int _hostEpoch = 0;

  LiveSyncStatus _status = LiveSyncStatus.disconnected;
  LiveSyncMode _mode;

  /// Director: numbers the position frames it sends.
  int _sequenceNumber = 0;

  /// Follower: the newest position frame heard on this socket.
  int _lastSeenSequenceNumber = -1;

  /// Director: what a follower that joins now needs to catch up.
  String? _lastSessionText;
  String? _lastPositionText;
  String? _lastCueText;

  HttpServer? _server;
  final List<WebSocket> _connectedClients = [];
  final Map<WebSocket, String> _clientNames = {};
  WebSocket? _clientSocket;
  StreamSubscription<dynamic>? _clientSub;

  final _followersController = StreamController<List<String>>.broadcast();
  final _statusController = StreamController<LiveSyncStatus>.broadcast();
  final _frameController = StreamController<LiveFrame>.broadcast();

  @override
  LiveSyncStatus get status => _status;

  @override
  Stream<LiveSyncStatus> get statusStream => _statusController.stream;

  @override
  LiveSyncMode get mode => _mode;

  @override
  Stream<LiveFrame> get frames => _frameController.stream;

  /// Current bound server port if director server is running, or null.
  int? get serverPort => _server?.port;

  /// The address the director server is bound to, or null.
  InternetAddress? get serverAddress => _server?.address;

  /// Number of active connected follower clients (Director mode).
  int get connectedFollowersCount => _connectedClients.length;

  /// Device names of the connected followers, in connection order. A follower
  /// that has not said hello yet is listed as an empty name.
  List<String> get followerNames => [
    for (final c in _connectedClients) _clientNames[c] ?? '',
  ];

  /// Emits [followerNames] whenever a follower joins, leaves or says hello.
  Stream<List<String>> get followersStream => _followersController.stream;

  @override
  void setSyncMode(LiveSyncMode mode) {
    _mode = mode;
  }

  /// Starts the Director WebSocket server on [address] (an [InternetAddress]
  /// or host string; every IPv4 interface by default, so other devices can reach it) and [port].
  ///
  /// When [port] is taken an ephemeral port is used instead; passing
  /// `port: 0` asks for one straight away. Returns the bound port.
  ///
  /// Throws [LiveHostCancelled] when [disconnect] or [connect] is called
  /// before the server is up.
  Future<int> startDirectorServer({
    Object? address,
    int port = liveDefaultPort,
  }) {
    // Calls run one after the other: each one closes what the previous one
    // bound before binding, so two taps never leave a server behind.
    final epoch = _hostEpoch;
    final previous = _hostTail;
    final run = previous == null
        ? _bindDirectorServer(address, port, epoch)
        : previous.then((_) => _bindDirectorServer(address, port, epoch));
    final tail = run.then<void>((_) {}, onError: (Object _) {});
    _hostTail = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_hostTail, tail)) _hostTail = null;
      }),
    );
    return run;
  }

  /// The last queued hosting start, or `null` when none is running.
  Future<void>? _hostTail;

  Future<int> _bindDirectorServer(Object? address, int port, int epoch) async {
    _checkHostEpoch(epoch);
    // Restarting the server (the app came back from the background) keeps
    // what the director published, so followers that reconnect catch up.
    final session = _lastSessionText;
    final position = _lastPositionText;
    final cue = _lastCueText;
    final sequence = _sequenceNumber;
    await _close();
    _checkHostEpoch(epoch);
    _lastSessionText = session;
    _lastPositionText = position;
    _lastCueText = cue;
    _sequenceNumber = sequence;
    _mode = LiveSyncMode.director;
    _setStatus(LiveSyncStatus.connecting);

    final Object bindAddress = address ?? InternetAddress.anyIPv4;
    HttpServer server;
    try {
      server = await HttpServer.bind(bindAddress, port);
    } on SocketException {
      _checkHostEpoch(epoch);
      if (port == 0) {
        _setStatus(LiveSyncStatus.error);
        rethrow;
      }
      try {
        server = await HttpServer.bind(bindAddress, 0);
      } on SocketException {
        _checkHostEpoch(epoch);
        _setStatus(LiveSyncStatus.error);
        rethrow;
      }
    }
    if (epoch != _hostEpoch) {
      await server.close(force: true);
      throw const LiveHostCancelled();
    }
    _server = server;

    server
        .transform(WebSocketTransformer())
        .listen(
          _handleDirectorIncomingClient,
          onError: (Object error) {
            _setStatus(LiveSyncStatus.error);
          },
        );

    _setStatus(LiveSyncStatus.connected);
    return server.port;
  }

  void _checkHostEpoch(int epoch) {
    if (epoch != _hostEpoch) throw const LiveHostCancelled();
  }

  /// Closes the server socket and nothing else, as iOS does to a suspended
  /// app: the status and the followers stay as they were.
  @visibleForTesting
  Future<void> closeServerSocket() async => _server?.close(force: true);

  @override
  Future<void> connect(String host, int port, {String? token}) async {
    final closing = disconnect();
    final generation = _generation;
    await closing;
    // Left, joined elsewhere or started hosting while closing.
    if (generation != _generation) return;
    _setStatus(LiveSyncStatus.connecting);

    _target = (host: host, port: port);
    try {
      await _openSocket(host, port, generation);
    } on LiveConnectException {
      // A newer connect / Leave owns the state now; only report to the caller.
      if (generation == _generation) {
        _target = null;
        _setStatus(LiveSyncStatus.error);
      }
      rethrow;
    }
  }

  /// Opens the follower socket and starts listening. Throws
  /// [LiveConnectException] on timeout or when nothing answers.
  Future<void> _openSocket(String host, int port, int generation) async {
    final attempt = WebSocket.connect('ws://$host:$port');
    final WebSocket socket;
    try {
      socket = await attempt.timeout(connectTimeout);
    } on TimeoutException {
      // The attempt may still finish later; never leave that socket open.
      unawaited(attempt.then((s) => s.close()).catchError((Object _) => null));
      throw const LiveConnectException(
        LiveConnectFailure.timeout,
        'The director did not answer in time.',
      );
    } on Exception catch (error) {
      throw LiveConnectException(
        LiveConnectFailure.unreachable,
        'Could not reach the director: $error',
      );
    }

    if (generation != _generation) {
      // Left (or joined elsewhere) while connecting.
      await socket.close();
      return;
    }
    _clientSocket = socket;
    // A new socket may reach a relaunched director whose numbering starts
    // over, so nothing seen on the old one counts any more.
    _lastSeenSequenceNumber = -1;
    _setStatus(LiveSyncStatus.connected);
    _sendToDirector({
      'v': liveFrameVersion,
      'type': 'hello',
      'deviceName': deviceName,
    });

    _clientSub = socket.listen(
      (dynamic data) => _handleFollowerIncomingMessage(data),
      onDone: () => _onFollowerSocketClosed(socket),
      onError: (Object _) => _onFollowerSocketClosed(socket),
    );
  }

  void _onFollowerSocketClosed(WebSocket socket) {
    if (!identical(socket, _clientSocket) || _target == null) return;
    _clientSocket = null;
    _clientSub = null;
    unawaited(_reconnect(_generation));
  }

  /// Retries until it connects or [disconnect] / [connect] bumps the
  /// generation (Leave).
  Future<void> _reconnect(int generation) async {
    final target = _target;
    if (target == null || reconnectDelays.isEmpty) {
      _setStatus(LiveSyncStatus.disconnected);
      return;
    }
    _setStatus(LiveSyncStatus.reconnecting);
    var attempt = 0;
    while (generation == _generation) {
      final index = attempt < reconnectDelays.length
          ? attempt
          : reconnectDelays.length - 1;
      await Future<void>.delayed(reconnectDelays[index]);
      if (generation != _generation) return;
      try {
        await _openSocket(target.host, target.port, generation);
        return;
      } on LiveConnectException {
        attempt++;
      }
    }
  }

  static Future<void> _closeQuietly(WebSocket socket) async {
    try {
      await socket.close().timeout(const Duration(seconds: 1));
    } catch (_) {
      // Already gone or unresponsive: nothing more to do.
    }
  }

  @override
  Future<void> disconnect() {
    _hostEpoch++;
    // Forgotten at once: a start that follows must not bring it back while
    // the close is still under way.
    _sequenceNumber = 0;
    _lastSessionText = null;
    _lastPositionText = null;
    _lastCueText = null;
    return _close();
  }

  /// Closes what this call finds open. Everything is taken before the first
  /// await, so a slow close never touches what was opened after it.
  Future<void> _close() async {
    final generation = ++_generation;
    _target = null;
    final cancelling = _clientSub?.cancel();
    _clientSub = null;
    final socket = _clientSocket;
    _clientSocket = null;
    final server = _server;
    _server = null;
    final clients = List.of(_connectedClients);
    _connectedClients.clear();
    _clientNames.clear();

    await cancelling;
    // In parallel and bounded: a peer that vanished from Wi-Fi never answers
    // the close handshake, and Leave / End must not wait for it.
    await Future.wait([
      if (socket != null) _closeQuietly(socket),
      for (final client in clients) _closeQuietly(client),
      if (server != null) server.close(force: true),
    ]);
    if (clients.isNotEmpty && !_followersController.isClosed) {
      _followersController.add(followerNames);
    }
    // A newer close ran meanwhile: the state is no longer this one's.
    if (generation != _generation) return;

    _lastSeenSequenceNumber = -1;
    _sequenceNumber = 0;
    _lastSessionText = null;
    _lastPositionText = null;
    _lastCueText = null;
    _setStatus(LiveSyncStatus.disconnected);
  }

  @override
  void publishSession(LiveSessionFrame frame) {
    if (_mode != LiveSyncMode.director) return;
    final text = LiveFrames.encode(frame);
    _lastSessionText = text;
    _broadcastText(text);
  }

  @override
  LivePositionFrame publishPosition(LivePositionFrame frame) {
    final numbered = frame.copyWith(seq: ++_sequenceNumber);
    if (_mode != LiveSyncMode.director) return numbered;
    final text = LiveFrames.encode(numbered);
    _lastPositionText = text;
    _broadcastText(text);
    return numbered;
  }

  @override
  void publishCue(LiveCueFrame frame) {
    if (_mode != LiveSyncMode.director) return;
    final text = LiveFrames.encode(frame);
    _lastCueText = text;
    _broadcastText(text);
  }

  void _setStatus(LiveSyncStatus newStatus) {
    if (_status != newStatus) {
      _status = newStatus;
      _statusController.add(newStatus);
    }
  }

  void _handleDirectorIncomingClient(WebSocket client) {
    _connectedClients.add(client);
    _followersController.add(followerNames);
    // A late joiner gets the set and where the director is right away.
    for (final text in [_lastSessionText, _lastPositionText, _lastCueText]) {
      if (text == null) continue;
      try {
        client.add(text);
      } catch (_) {
        // Gone already; the close handler below cleans up.
      }
    }

    void dropped() {
      if (_connectedClients.remove(client)) {
        _clientNames.remove(client);
        _followersController.add(followerNames);
      }
    }

    client.listen(
      (dynamic data) {
        _handleDirectorIncomingMessage(client, data);
      },
      onDone: dropped,
      onError: (Object _) => dropped(),
    );
  }

  void _handleDirectorIncomingMessage(WebSocket sender, dynamic data) {
    try {
      final json = jsonDecode(data.toString()) as Map<String, dynamic>;
      final type = json['type'] as String?;

      if (type == 'hello') {
        final name = (json['deviceName'] as String?)?.trim() ?? '';
        if (_connectedClients.contains(sender)) {
          _clientNames[sender] = name;
          _followersController.add(followerNames);
        }
      }
    } catch (_) {
      // Ignore malformed client frames
    }
  }

  void _handleFollowerIncomingMessage(dynamic data) {
    final frame = LiveFrames.decode(data.toString());
    if (frame == null) return;
    // A position older than one already heard is a late arrival.
    if (frame is LivePositionFrame) {
      if (frame.seq <= _lastSeenSequenceNumber) return;
      _lastSeenSequenceNumber = frame.seq;
    }
    if (!_frameController.isClosed) _frameController.add(frame);
  }

  void _broadcastText(String text) {
    for (final client in _connectedClients) {
      try {
        client.add(text);
      } catch (_) {
        // Socket may have disconnected
      }
    }
  }

  void _sendToDirector(Map<String, dynamic> data) {
    final socket = _clientSocket;
    if (socket != null) {
      try {
        socket.add(jsonEncode(data));
      } catch (_) {
        // Socket closed
      }
    }
  }

  /// Disposes internal controllers and resources.
  Future<void> dispose() async {
    await disconnect();
    await _statusController.close();
    await _frameController.close();
    await _followersController.close();
  }
}
