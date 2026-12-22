/// Battuta — Live Stage Synchronization Riverpod Provider.
///
/// Bridges [LiveSyncService] to reactive UI state: hosting, joining, and the
/// director's published performance.
library;

import 'dart:async';
import 'dart:io';

import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/bonsoir_session_discovery.dart';
import '../../data/lan_address_resolver.dart';
import '../../data/lan_websocket_sync_service.dart';
import '../../domain/models/live_frames.dart';
import '../../domain/models/live_join_address.dart';
import '../../domain/models/live_session.dart';
import '../../domain/services/live_session_discovery.dart';
import '../../domain/services/live_sync_service.dart';
import 'live_follow_provider.dart';

/// Model name of this device ("Pixel 8", "Joel's iPad"), or `null` when the
/// platform has none to give. Replaced in tests through
/// [liveDeviceNameProvider].
final liveDeviceModelProvider = FutureProvider<String?>((ref) async {
  try {
    final plugin = DeviceInfoPlugin();
    final String? name;
    if (Platform.isAndroid) {
      name = (await plugin.androidInfo).model;
    } else if (Platform.isIOS) {
      name = (await plugin.iosInfo).name;
    } else {
      name = null;
    }
    final trimmed = name?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
  } catch (_) {
    // No plugin (tests, desktop): fall back below.
  }
  return null;
});

/// Name this device shows to the band: the signed-in profile name, else the
/// device model, else "Battuta device" (never "localhost").
final liveDeviceNameProvider = Provider<String>((ref) {
  final profileName = ref.watch(myProfileProvider).value?.displayName.trim();
  if (profileName != null && profileName.isNotEmpty) return profileName;
  final accountName = ref.watch(currentUserProvider)?.displayName?.trim();
  if (accountName != null && accountName.isNotEmpty) return accountName;
  final model = ref.watch(liveDeviceModelProvider).value;
  if (model != null && model.isNotEmpty) return model;
  return 'Battuta device';
});

/// mDNS discovery of Live sessions. Replaced by a fake in widget tests.
final liveSessionDiscoveryProvider = Provider<LiveSessionDiscovery>(
  (ref) => BonsoirSessionDiscovery(),
);

/// Finds this device's Wi-Fi / hotspot address. Replaced in widget tests.
final lanAddressResolverProvider = Provider<LanAddressResolver>(
  (ref) => const SystemLanAddressResolver(),
);

/// Provider for the underlying [LiveSyncService] implementation.
final liveSyncServiceProvider = Provider<LiveSyncService>((ref) {
  final service = LanWebSocketSyncService(
    deviceName: ref.read(liveDeviceNameProvider),
  );
  // The name may arrive later (profile, device model).
  ref.listen(liveDeviceNameProvider, (_, name) => service.deviceName = name);
  ref.onDispose(() => service.dispose());
  return service;
});

/// What went wrong last when hosting or joining; the UI localizes it.
enum LiveConnectIssue {
  /// Hosting needs a Wi-Fi or hotspot address and there is none.
  noNetwork,
  timeout,
  unreachable,
  hostFailed,
}

@immutable
class LiveSyncUiState {
  const LiveSyncUiState({
    this.status = LiveSyncStatus.disconnected,
    this.mode = LiveSyncMode.follower,
    this.serverPort,
    this.sessions = const [],
    this.searching = false,
    this.searchTimedOut = false,
    this.joinAddress,
    this.followers = const [],
    this.issue,
    this.sessionName = '',
    this.followingAddress,
    this.pendingJoin,
    this.performing,
  });

  final LiveSyncStatus status;
  final LiveSyncMode mode;
  final int? serverPort;

  /// Sessions found nearby while browsing as a follower.
  final List<LiveSession> sessions;

  /// Browsing is on and nothing has been found yet.
  final bool searching;

  /// Browsing found nothing for 5 seconds (multicast may be blocked).
  final bool searchTimedOut;

  /// Where followers can join this device's hosted session.
  final LiveJoinAddress? joinAddress;

  /// Device names of the followers connected to this host.
  final List<String> followers;
  final LiveConnectIssue? issue;

  /// Name of the session being hosted.
  final String sessionName;

  /// The director this device follows (or is trying to), while it does.
  final LiveJoinAddress? followingAddress;

  /// A link asked to join another session while one is running; the Live
  /// page asks the user before leaving.
  final LiveJoinAddress? pendingJoin;

  /// What this device performs as director: the set's title and the route of
  /// its performance page. Set while that performance is open or minimized.
  final ({String title, String route})? performing;

  bool get isReconnecting => status == LiveSyncStatus.reconnecting;
  bool get isConnected => status == LiveSyncStatus.connected;
  bool get isDirector => mode == LiveSyncMode.director;

  /// This device hosts a running session.
  bool get isHosting => isDirector && isConnected;

  LiveSyncUiState copyWith({
    LiveSyncStatus? status,
    LiveSyncMode? mode,
    int? serverPort,
    bool clearServerPort = false,
    List<LiveSession>? sessions,
    bool? searching,
    bool? searchTimedOut,
    LiveJoinAddress? joinAddress,
    bool clearJoinAddress = false,
    List<String>? followers,
    LiveConnectIssue? issue,
    bool clearIssue = false,
    String? sessionName,
    LiveJoinAddress? followingAddress,
    bool clearFollowingAddress = false,
    LiveJoinAddress? pendingJoin,
    bool clearPendingJoin = false,
    ({String title, String route})? performing,
    bool clearPerforming = false,
  }) {
    return LiveSyncUiState(
      status: status ?? this.status,
      mode: mode ?? this.mode,
      serverPort: clearServerPort ? null : (serverPort ?? this.serverPort),
      sessions: sessions ?? this.sessions,
      searching: searching ?? this.searching,
      searchTimedOut: searchTimedOut ?? this.searchTimedOut,
      joinAddress: clearJoinAddress ? null : (joinAddress ?? this.joinAddress),
      followers: followers ?? this.followers,
      issue: clearIssue ? null : (issue ?? this.issue),
      sessionName: sessionName ?? this.sessionName,
      followingAddress: clearFollowingAddress
          ? null
          : (followingAddress ?? this.followingAddress),
      pendingJoin: clearPendingJoin ? null : (pendingJoin ?? this.pendingJoin),
      performing: clearPerforming ? null : (performing ?? this.performing),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LiveSyncUiState &&
          runtimeType == other.runtimeType &&
          status == other.status &&
          mode == other.mode &&
          serverPort == other.serverPort &&
          listEquals(sessions, other.sessions) &&
          searching == other.searching &&
          searchTimedOut == other.searchTimedOut &&
          joinAddress == other.joinAddress &&
          listEquals(followers, other.followers) &&
          issue == other.issue &&
          sessionName == other.sessionName &&
          followingAddress == other.followingAddress &&
          pendingJoin == other.pendingJoin &&
          performing == other.performing;

  @override
  int get hashCode => Object.hash(
    status,
    mode,
    serverPort,
    Object.hashAll(sessions),
    searching,
    searchTimedOut,
    joinAddress,
    Object.hashAll(followers),
    issue,
    sessionName,
    followingAddress,
    pendingJoin,
    performing,
  );
}

final liveSyncControllerProvider =
    NotifierProvider<LiveSyncNotifier, LiveSyncUiState>(LiveSyncNotifier.new);

class LiveSyncNotifier extends Notifier<LiveSyncUiState> {
  final List<StreamSubscription<dynamic>> _subs = [];
  StreamSubscription<List<LiveSession>>? _browseSub;
  Timer? _searchTimer;

  /// The hosting start in flight; concurrent calls share it.
  Future<bool>? _hosting;

  /// Bumped per join, Leave and new start, so a superseded one cannot touch
  /// the state.
  int _sessionGeneration = 0;

  /// Leaves and joins still tearing the old session down; nothing may bring it
  /// back meanwhile.
  int _teardowns = 0;

  /// How long browsing may find nothing before "No sessions found nearby".
  static const _searchTimeout = Duration(seconds: 5);

  @override
  LiveSyncUiState build() {
    final service = ref.watch(liveSyncServiceProvider);
    final discovery = ref.read(liveSessionDiscoveryProvider);
    // The follower's copy of the director's performance has to exist before
    // the first frame arrives.
    ref.read(liveFollowProvider);

    _listenToService(service);

    ref.onDispose(() {
      // Never leave a ghost session announced on the network.
      unawaited(discovery.stopAdvertising());
      for (final sub in _subs) {
        sub.cancel();
      }
      _subs.clear();
      _browseSub?.cancel();
      _browseSub = null;
      _searchTimer?.cancel();
    });

    return LiveSyncUiState(status: service.status, mode: service.mode);
  }

  void _listenToService(LiveSyncService service) {
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();

    _subs.add(
      service.statusStream.listen((status) {
        state = state.copyWith(status: status);
        // The host's server died: stop announcing it.
        if (status == LiveSyncStatus.error &&
            service.mode == LiveSyncMode.director) {
          unawaited(ref.read(liveSessionDiscoveryProvider).stopAdvertising());
        }
      }),
    );

    if (service is LanWebSocketSyncService) {
      _subs.add(
        service.followersStream.listen((names) {
          state = state.copyWith(followers: names);
        }),
      );
    }
  }

  /// A `battuta-live://` link arrived. With nothing running it joins at
  /// once; during a session it only asks the page to confirm leaving it
  /// (the same address is a no-op).
  Future<void> handleLiveLink(LiveJoinAddress address) async {
    final busy =
        state.isConnected ||
        state.isReconnecting ||
        state.status == LiveSyncStatus.connecting;
    if (!busy) {
      await joinAddress(address);
      return;
    }
    if (address == (state.joinAddress ?? state.followingAddress)) return;
    state = state.copyWith(pendingJoin: address);
  }

  /// The user agreed to leave the running session for [LiveSyncUiState.pendingJoin].
  Future<void> confirmPendingJoin() async {
    final address = state.pendingJoin;
    if (address == null) return;
    state = state.copyWith(clearPendingJoin: true);
    await joinAddress(address);
  }

  /// The user kept the running session.
  void cancelPendingJoin() {
    if (state.pendingJoin != null) {
      state = state.copyWith(clearPendingJoin: true);
    }
  }

  /// Joins the director at [address], ending anything this device was
  /// hosting. Failures land in [LiveSyncUiState.issue].
  Future<bool> joinAddress(LiveJoinAddress address) async {
    final service = ref.read(liveSyncServiceProvider);
    final generation = ++_sessionGeneration;
    _hosting = null;
    _teardowns++;
    try {
      stopBrowsing();
      await ref.read(liveSessionDiscoveryProvider).stopAdvertising();
      if (!ref.mounted || generation != _sessionGeneration) return false;
      service.setSyncMode(LiveSyncMode.follower);
      state = state.copyWith(
        mode: LiveSyncMode.follower,
        clearIssue: true,
        clearPendingJoin: true,
        clearPerforming: true,
        status: LiveSyncStatus.connecting,
        followingAddress: address,
        clearServerPort: true,
        clearJoinAddress: true,
        followers: const [],
      );
    } finally {
      _teardowns--;
    }
    try {
      await service.connect(address.host, address.port);
      if (!ref.mounted || generation != _sessionGeneration) return false;
      state = state.copyWith(status: service.status);
      return true;
    } on LiveConnectException catch (e) {
      // A newer join owns the state; this failure is history.
      if (!ref.mounted || generation != _sessionGeneration) return false;
      state = state.copyWith(
        status: service.status,
        clearFollowingAddress: true,
        issue: switch (e.reason) {
          LiveConnectFailure.timeout => LiveConnectIssue.timeout,
          LiveConnectFailure.unreachable => LiveConnectIssue.unreachable,
        },
      );
      return false;
    }
  }

  /// Joins a session found by discovery.
  Future<bool> joinSession(LiveSession session) =>
      joinAddress(LiveJoinAddress(host: session.host, port: session.port));

  /// Starts hosting: binds the server, announces it on the network and
  /// exposes the address followers can type or scan. Returns `false` (with
  /// [LiveSyncUiState.issue] set) when there is no Wi-Fi / hotspot address
  /// or the server cannot start.
  Future<bool> startHosting({required String sessionName}) =>
      _host(sessionName);

  /// [port] and [fallbackHost] are what a restart keeps: the port its
  /// followers know, and the address to show when there is none right now.
  Future<bool> _host(String sessionName, {int? port, String? fallbackHost}) {
    // A second tap (or a resume) while one start runs shares its result.
    final running = _hosting;
    if (running != null) return running;
    final generation = ++_sessionGeneration;
    late final Future<bool> run;
    run = _startHosting(sessionName, generation, port, fallbackHost)
        .whenComplete(() {
          if (identical(_hosting, run)) _hosting = null;
        });
    _hosting = run;
    return run;
  }

  Future<bool> _startHosting(
    String sessionName,
    int generation,
    int? wantedPort,
    String? fallbackHost,
  ) async {
    final service = ref.read(liveSyncServiceProvider);
    if (service is! LanWebSocketSyncService) return false;
    // Left, joined or started again: this start no longer owns the state.
    bool superseded() => !ref.mounted || generation != _sessionGeneration;
    state = state.copyWith(clearIssue: true, sessionName: sessionName);

    final address =
        await ref.read(lanAddressResolverProvider).resolve() ?? fallbackHost;
    if (superseded()) return false;
    if (address == null) {
      state = state.copyWith(issue: LiveConnectIssue.noNetwork);
      return false;
    }

    final int port;
    try {
      port = await service.startDirectorServer(
        port: wantedPort ?? liveDefaultPort,
      );
    } on LiveHostCancelled {
      return false;
    } on SocketException {
      if (superseded()) return false;
      state = state.copyWith(
        status: service.status,
        issue: LiveConnectIssue.hostFailed,
      );
      return false;
    }
    if (superseded()) return false;
    state = state.copyWith(
      status: service.status,
      mode: LiveSyncMode.director,
      serverPort: port,
      joinAddress: LiveJoinAddress(host: address, port: port),
      clearFollowingAddress: true,
      followers: const [],
    );
    await ref
        .read(liveSessionDiscoveryProvider)
        .advertise(
          sessionName: sessionName,
          directorName: ref.read(liveDeviceNameProvider),
          port: port,
        );
    return true;
  }

  /// Checks on a hosted session after the app returns to the foreground: shows
  /// the current address, and when iOS closed the server while suspended
  /// restarts it on the same port and announces it again.
  Future<void> ensureHosting() async {
    final address = state.joinAddress;
    if (_teardowns > 0 || _hosting != null) return;
    if (!state.isHosting || address == null) return;
    final generation = _sessionGeneration;
    bool superseded() =>
        !ref.mounted ||
        _teardowns > 0 ||
        generation != _sessionGeneration ||
        !state.isHosting;

    var answers = true;
    try {
      final probe = await Socket.connect(
        InternetAddress.loopbackIPv4,
        address.port,
        timeout: const Duration(seconds: 1),
      );
      probe.destroy();
    } on Object {
      answers = false;
    }
    if (superseded()) return;
    if (!answers) {
      await _host(
        state.sessionName,
        port: address.port,
        fallbackHost: address.host,
      );
      return;
    }
    // The server listens on every interface and the announcement carries no
    // address, so only what is shown has to change.
    final current = await ref.read(lanAddressResolverProvider).resolve();
    if (superseded() || current == null || current == address.host) return;
    state = state.copyWith(
      joinAddress: LiveJoinAddress(host: current, port: address.port),
    );
  }

  /// Starts listing nearby sessions.
  void startBrowsing() {
    if (_browseSub != null) return;
    state = state.copyWith(
      sessions: const [],
      searching: true,
      searchTimedOut: false,
    );
    _searchTimer = Timer(_searchTimeout, () {
      if (!ref.mounted) return;
      if (state.sessions.isEmpty) {
        state = state.copyWith(searching: false, searchTimedOut: true);
      }
    });
    _browseSub = ref.read(liveSessionDiscoveryProvider).browse().listen((
      sessions,
    ) {
      if (!ref.mounted) return;
      state = state.copyWith(
        sessions: sessions,
        searching: sessions.isEmpty && !state.searchTimedOut,
      );
    }, onError: (Object _) {});
  }

  /// Stops listing nearby sessions.
  void stopBrowsing() {
    _searchTimer?.cancel();
    _searchTimer = null;
    final sub = _browseSub;
    _browseSub = null;
    if (sub == null) return;
    unawaited(sub.cancel());
    if (ref.mounted) {
      state = state.copyWith(
        sessions: const [],
        searching: false,
        searchTimedOut: false,
      );
    }
  }

  /// Leaves a followed session or stops hosting.
  Future<void> disconnect() async {
    _teardowns++;
    try {
      final service = ref.read(liveSyncServiceProvider);
      final generation = ++_sessionGeneration;
      _hosting = null;
      // Cleared before any wait: a join or a start may follow right away and
      // what it sets must survive this Leave.
      state = state.copyWith(
        clearFollowingAddress: true,
        clearPendingJoin: true,
        clearPerforming: true,
        clearServerPort: true,
        clearJoinAddress: true,
        followers: const [],
        clearIssue: true,
      );
      // Both at once, so neither can run into what comes after.
      await Future.wait([
        service.disconnect(),
        ref.read(liveSessionDiscoveryProvider).stopAdvertising(),
      ]);
      if (!ref.mounted || generation != _sessionGeneration) return;
      state = state.copyWith(status: service.status);
    } finally {
      _teardowns--;
    }
  }

  void clearIssue() {
    state = state.copyWith(clearIssue: true);
  }

  void setSyncMode(LiveSyncMode mode) {
    final service = ref.read(liveSyncServiceProvider);
    service.setSyncMode(mode);
    state = state.copyWith(mode: mode);
  }

  /// This device performs [title] as director; [route] opens its page.
  /// Ignored unless the device hosts a session.
  void beginPerforming({required String title, required String route}) {
    if (!state.isHosting) return;
    final next = (title: title, route: route);
    if (state.performing != next) state = state.copyWith(performing: next);
  }

  /// The performance is over (or closed for good).
  void endPerforming() {
    if (state.performing != null) state = state.copyWith(clearPerforming: true);
  }

  /// Sends the set to the followers (and to the ones that join later). Does
  /// nothing unless this device hosts a session.
  void publishSession(LiveSessionFrame frame) {
    if (!state.isHosting) return;
    ref.read(liveSyncServiceProvider).publishSession(frame);
  }

  /// Sends where the director is; the service numbers the frame.
  void publishPosition(LivePositionFrame frame) {
    if (!state.isHosting) return;
    ref.read(liveSyncServiceProvider).publishPosition(frame);
  }

  /// Sends what plays next.
  void publishCue(LiveCueFrame frame) {
    if (!state.isHosting) return;
    ref.read(liveSyncServiceProvider).publishCue(frame);
  }
}
