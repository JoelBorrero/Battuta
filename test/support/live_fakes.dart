import 'dart:async';
import 'dart:io';

import 'package:battuta/features/sync/data/lan_address_resolver.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/models/live_session.dart';
import 'package:battuta/features/sync/domain/services/live_session_discovery.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _waitStep = Duration(milliseconds: 50);
const _waitLimit = Duration(seconds: 10);

/// Waits on the real event loop, pumping between waits, until [condition]
/// holds. Fails after 10 s naming [what] was awaited.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String what,
}) async {
  final watch = Stopwatch()..start();
  while (true) {
    await tester.runAsync(() => Future<void>.delayed(_waitStep));
    await tester.pump();
    if (condition()) return;
    if (watch.elapsed > _waitLimit) fail('Timed out waiting for $what');
  }
}

/// [pumpUntil] for plain `test()` bodies.
Future<void> waitUntil(
  bool Function() condition, {
  required String what,
}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > _waitLimit) fail('Timed out waiting for $what');
    await Future<void>.delayed(_waitStep);
  }
}

/// [LiveSessionDiscovery] without mDNS: tests push the sessions they want.
class FakeLiveSessionDiscovery implements LiveSessionDiscovery {
  final _controller = StreamController<List<LiveSession>>.broadcast();

  /// Whether someone is listening to [browse].
  bool get browsing => _controller.hasListener;

  /// What the last [advertise] call announced; `null` when not advertising.
  ({String sessionName, String directorName, int port})? advertised;

  /// How long stopping and starting take, like the real plugin calls. Tests of
  /// overlapping Leave / join / Host need it: instant calls hide those bugs.
  Duration delay = Duration.zero;

  /// Bumped by every stop, as in `BonsoirSessionDiscovery`, so a stop that
  /// arrives while [advertise] waits cancels it.
  int _generation = 0;

  Future<void> _wait() async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
  }

  void emit(List<LiveSession> sessions) => _controller.add(sessions);

  @override
  Stream<List<LiveSession>> browse() => _controller.stream;

  @override
  Future<void> advertise({
    required String sessionName,
    required String directorName,
    required int port,
  }) async {
    final stopping = stopAdvertising();
    final generation = _generation;
    await stopping;
    if (generation != _generation) return;
    await _wait();
    if (generation != _generation) return;
    advertised = (
      sessionName: sessionName,
      directorName: directorName,
      port: port,
    );
  }

  @override
  Future<void> stopAdvertising() async {
    _generation++;
    // Nothing on the air: nothing to wait for.
    if (advertised == null) return;
    advertised = null;
    await _wait();
  }
}

/// [LanAddressResolver] returning a fixed address (or none).
class FakeLanAddressResolver implements LanAddressResolver {
  FakeLanAddressResolver([this.address = '192.168.1.20']);

  String? address;

  /// While set, [resolve] answers only once it completes.
  Completer<void>? gate;

  @override
  Future<String?> resolve() async {
    await gate?.future;
    return address;
  }
}

/// A follower that never reads what the director sends, so closing it takes
/// the director's full one second timeout once something big is unread (see
/// [fillStuckFollowers]). Returns what drops it.
Future<void Function()> connectStuckFollower(int port) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  socket.write(
    'GET / HTTP/1.1\r\n'
    'Host: localhost\r\n'
    'Upgrade: websocket\r\n'
    'Connection: Upgrade\r\n'
    'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
    'Sec-WebSocket-Version: 13\r\n'
    '\r\n',
  );
  await socket.flush();
  return socket.destroy;
}

/// Sends more than the socket buffers hold, so a stuck follower stays behind.
void fillStuckFollowers(LiveSyncService director) =>
    director.publishCue(LiveCueFrame('x' * (8 << 20)));

/// [LiveSyncService] without sockets: tests push frames and statuses, and read
/// what the director published.
class FakeLiveSyncService implements LiveSyncService {
  FakeLiveSyncService({
    this.status = LiveSyncStatus.disconnected,
    this.mode = LiveSyncMode.follower,
  });

  @override
  LiveSyncStatus status;

  @override
  LiveSyncMode mode;

  int _seq = 0;
  final _statusController = StreamController<LiveSyncStatus>.broadcast();
  final _frameController = StreamController<LiveFrame>.broadcast();

  /// Everything the director published, in order.
  final List<LiveFrame> published = [];

  /// The published position frames.
  List<LivePositionFrame> get positions =>
      published.whereType<LivePositionFrame>().toList();

  @override
  Stream<LiveSyncStatus> get statusStream => _statusController.stream;

  @override
  Stream<LiveFrame> get frames => _frameController.stream;

  /// The service reports a new status.
  void emitStatus(LiveSyncStatus value) {
    status = value;
    _statusController.add(value);
  }

  /// The director's frame arrives.
  void emitFrame(LiveFrame frame) => _frameController.add(frame);

  @override
  Future<void> connect(String host, int port, {String? token}) async =>
      emitStatus(LiveSyncStatus.connected);

  @override
  Future<void> disconnect() async => emitStatus(LiveSyncStatus.disconnected);

  @override
  void setSyncMode(LiveSyncMode value) => mode = value;

  @override
  void publishSession(LiveSessionFrame frame) => published.add(frame);

  @override
  LivePositionFrame publishPosition(LivePositionFrame frame) {
    final numbered = frame.copyWith(seq: ++_seq);
    published.add(numbered);
    return numbered;
  }

  @override
  void publishCue(LiveCueFrame frame) => published.add(frame);
}
