import 'dart:async';

import 'package:battuta/features/sync/data/lan_address_resolver.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/models/live_session.dart';
import 'package:battuta/features/sync/domain/services/live_session_discovery.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';

/// [LiveSessionDiscovery] without mDNS: tests push the sessions they want.
class FakeLiveSessionDiscovery implements LiveSessionDiscovery {
  final _controller = StreamController<List<LiveSession>>.broadcast();

  /// Whether someone is listening to [browse].
  bool get browsing => _controller.hasListener;

  /// What the last [advertise] call announced; `null` when not advertising.
  ({String sessionName, String directorName, int port})? advertised;

  void emit(List<LiveSession> sessions) => _controller.add(sessions);

  @override
  Stream<List<LiveSession>> browse() => _controller.stream;

  @override
  Future<void> advertise({
    required String sessionName,
    required String directorName,
    required int port,
  }) async {
    advertised = (
      sessionName: sessionName,
      directorName: directorName,
      port: port,
    );
  }

  @override
  Future<void> stopAdvertising() async {
    advertised = null;
  }
}

/// [LanAddressResolver] returning a fixed address (or none).
class FakeLanAddressResolver implements LanAddressResolver {
  FakeLanAddressResolver([this.address = '192.168.1.20']);

  String? address;

  @override
  Future<String?> resolve() async => address;
}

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
