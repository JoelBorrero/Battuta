/// Battuta — Cloud Sync State & Riverpod Providers.
///
/// Coordinates two-way synchronization between local Drift SQLite
/// and Supabase PostgreSQL with reactive UI state emission.
library;

import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/sync/data/supabase_cloud_sync_service.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/features/sync/domain/services/cloud_sync_service.dart';
import 'package:battuta/features/sync/domain/services/pinned_versions.dart';
import 'package:collection/collection.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum CloudSyncStatus { idle, syncing, success, offline, error }

class CloudSyncState extends Equatable {
  const CloudSyncState({
    this.status = CloudSyncStatus.idle,
    this.lastSyncedAt,
    this.errorMessage,
    this.lastResult,
  });

  final CloudSyncStatus status;
  final DateTime? lastSyncedAt;
  final String? errorMessage;
  final CloudSyncResult? lastResult;

  bool get isSyncing => status == CloudSyncStatus.syncing;
  bool get isOffline => status == CloudSyncStatus.offline;

  CloudSyncState copyWith({
    CloudSyncStatus? status,
    DateTime? lastSyncedAt,
    String? errorMessage,
    CloudSyncResult? lastResult,
  }) {
    return CloudSyncState(
      status: status ?? this.status,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      errorMessage: errorMessage,
      lastResult: lastResult ?? this.lastResult,
    );
  }

  @override
  List<Object?> get props => [status, lastSyncedAt, errorMessage, lastResult];
}

/// Versions opened on purpose whose viewer is open; the sync keeps them.
final pinnedVersionsProvider = Provider<PinnedVersions>(
  (ref) => PinnedVersions(),
);

final cloudSyncServiceProvider = Provider<CloudSyncService>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final clientManager = ref.watch(supabaseClientManagerProvider);
  return SupabaseCloudSyncService(
    db: db,
    clientManager: clientManager,
    pinned: ref.watch(pinnedVersionsProvider),
  );
});

/// One sync that is running, or waiting for that of another account to end.
class _Run {
  _Run(this.account, this.series, {required this.quiet});

  final String? account;

  /// The series of tries its end counts for.
  int series;

  /// A try nobody asked for: it shows nothing until the server answers.
  bool quiet;

  late final Future<CloudSyncResult> result;
}

class CloudSyncNotifier extends Notifier<CloudSyncState> {
  /// Repeats a sync that found no connection.
  late QuietRetries _retries;
  _Run? _inFlight;

  @override
  CloudSyncState build() {
    final retries = _retries = QuietRetries(_retry);
    ref
      ..onDispose(retries.cancel)
      ..listen(
        currentUserProvider.select((user) => user?.id),
        (_, _) => retries.cancel(),
      );
    return const CloudSyncState();
  }

  /// Whether a sync is running, quiet or not.
  bool get isRunning => _inFlight != null;

  String? get _account => ref.read(authRepositoryProvider).currentUser?.id;

  /// The app went to the background: no quiet retry until [release].
  void hold() => _retries.hold();

  void release() => _retries.release();

  /// Runs a sync, or joins the one already running: a second trigger (rapid
  /// taps, a resume while syncing) waits for the same result instead of
  /// reporting the service's "already active" refusal as an error. A run of
  /// another account is waited for, not joined.
  Future<CloudSyncResult> triggerSync({String? teamId}) {
    final account = _account;
    final series = _retries.start();
    final running = _inFlight;
    if (running != null && running.account == account) {
      running.series = series;
      if (running.quiet) {
        running.quiet = false;
        state = state.copyWith(
          status: CloudSyncStatus.syncing,
          errorMessage: null,
        );
      }
      return running.result;
    }
    return _start(
      _Run(account, series, quiet: false),
      teamId: teamId,
      after: running?.result,
    );
  }

  void _retry(int series) {
    if (_inFlight != null) return;
    _start(_Run(_account, series, quiet: true)).ignore();
  }

  Future<CloudSyncResult> _start(
    _Run run, {
    String? teamId,
    Future<CloudSyncResult>? after,
  }) {
    _inFlight = run;
    Future<CloudSyncResult> execute() async {
      try {
        if (after != null) {
          await after.then<void>((_) {}, onError: (_) {});
        }
        return await _sync(run, teamId: teamId);
      } finally {
        if (identical(_inFlight, run)) _inFlight = null;
      }
    }

    return run.result = execute();
  }

  Future<CloudSyncResult> _sync(_Run run, {String? teamId}) async {
    // Disposed while waiting for the run before.
    if (!ref.mounted) return CloudSyncResult.offline();
    final service = ref.read(cloudSyncServiceProvider);
    if (!run.quiet) {
      state = state.copyWith(
        status: CloudSyncStatus.syncing,
        errorMessage: null,
      );
    }

    final renames = ref.read(appDatabaseProvider).renamedSongIds;
    final renamedBefore = Map.of(renames);
    final result = await service.syncAll(
      teamId: teamId,
      onConnected: () {
        if (!ref.mounted || !run.quiet) return;
        state = state.copyWith(
          status: CloudSyncStatus.syncing,
          errorMessage: null,
        );
      },
    );
    if (!ref.mounted) return result;

    // Versions and setlists pulled from the backend appear in the lists, and
    // renamed songs under their new id, however the sync ended.
    if (!const MapEquality<String, String>().equals(renames, renamedBefore) ||
        result.isSuccess && result.pulledCount > 0) {
      ref
        ..invalidate(repertoireProvider)
        ..invalidate(setlistsProvider);
    }

    // The guard signs the account out if it finds the same.
    if (result.accountUnavailable) {
      ref.read(authRepositoryProvider).enforceActiveAccount().ignore();
    }

    if (result.isSuccess) {
      state = state.copyWith(
        status: CloudSyncStatus.success,
        lastSyncedAt: result.timestamp,
        lastResult: result,
      );
    } else if (result.isOffline) {
      state = state.copyWith(
        status: CloudSyncStatus.offline,
        errorMessage: result.errorMessage,
        lastResult: result,
      );
    } else {
      state = state.copyWith(
        status: CloudSyncStatus.error,
        errorMessage: result.errorMessage,
        lastResult: result,
      );
    }

    _retries.ended(run.series, result.connection);
    return result;
  }

  void clearError() {
    if (state.status == CloudSyncStatus.error ||
        state.status == CloudSyncStatus.offline) {
      state = state.copyWith(status: CloudSyncStatus.idle, errorMessage: null);
    }
  }
}

final cloudSyncProvider = NotifierProvider<CloudSyncNotifier, CloudSyncState>(
  CloudSyncNotifier.new,
);
