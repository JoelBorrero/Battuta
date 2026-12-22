/// Battuta — Live Stage Synchronization Service Interface.
///
/// Abstract contract for live stage synchronization: a director publishes the
/// set and where it is, followers receive it. The LAN WebSocket hub implements
/// it; an online relay can implement it later.
library;

import 'dart:async';

import 'package:battuta/features/sync/domain/models/live_frames.dart';

/// Connection status to the other devices of the session.
enum LiveSyncStatus {
  /// Not connected to any session.
  disconnected,

  /// Connection attempt in progress.
  connecting,

  /// Actively synchronized.
  connected,

  /// Connection dropped; attempting automatic reconnection.
  reconnecting,

  /// Connection error occurred.
  error,
}

/// Synchronization mode for the local device.
enum LiveSyncMode {
  /// Follows the director's set and position.
  follower,

  /// Performs the set and publishes it to follower devices.
  director,
}

/// Abstract contract for live stage synchronization.
///
/// Designed to compile in pure Dart with zero external plugin dependencies.
abstract class LiveSyncService {
  /// Current connection status.
  LiveSyncStatus get status;

  /// Stream of connection status changes.
  Stream<LiveSyncStatus> get statusStream;

  /// Current sync role (director or follower).
  LiveSyncMode get mode;

  /// Frames the director sent, in order. A follower hears the `session` and
  /// latest `position` as soon as it joins; stale `position` frames (older
  /// `seq`) are dropped before they get here.
  Stream<LiveFrame> get frames;

  /// Connects to the director at [host]:[port].
  Future<void> connect(String host, int port, {String? token});

  /// Disconnects from the active session.
  Future<void> disconnect();

  /// Sets whether this device operates as director or follower.
  void setSyncMode(LiveSyncMode mode);

  /// Sends the set to every follower, and to each one that joins later.
  /// Director only.
  void publishSession(LiveSessionFrame frame);

  /// Sends the director's position (the service numbers it) and returns the
  /// frame as sent. Director only.
  LivePositionFrame publishPosition(LivePositionFrame frame);

  /// Sends what plays next. Director only.
  void publishCue(LiveCueFrame frame);
}
