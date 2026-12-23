/// Starts the data layer when an account signs in (or its session is
/// restored), once the account check let it through: the organizations
/// coordinator (cache refresh + realtime) and the song sync. On sign-out the
/// copies of organizations are cleared here too, because a coordinator that
/// was never started can't do it.
library;

import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final accountLifecycleProvider = Provider<void>((ref) {
  String? startedFor;
  // A start still waiting for its check is dropped when the account changes.
  var generation = 0;

  void onUser(String? accountId) {
    if (accountId == null) {
      if (startedFor != null) {
        ref.read(organizationsLocalCacheProvider).clearAllExcept(null).ignore();
      }
      startedFor = null;
      generation++;
      return;
    }
    // A signed-in user (any sign-in method) makes a stale notice obsolete.
    // Deferred: providers cannot be modified while they are building.
    // Not when that session already ended: the notice may be about it.
    Future(() {
      if (ref.read(authRepositoryProvider).currentUser?.id != accountId) return;
      ref.read(accountNoticeProvider.notifier).clear();
    });
    if (accountId == startedFor) return;
    startedFor = accountId;
    final run = ++generation;
    Future<void>(() async {
      final auth = ref.read(authRepositoryProvider);
      try {
        await auth.enforceActiveAccount(waitAgain: false);
      } catch (_) {
        // Can't tell: start as usual.
      }
      // Signed out by the check, or another account by now.
      if (!ref.mounted ||
          run != generation ||
          auth.currentUser?.id != accountId) {
        return;
      }
      try {
        await ref.read(organizationsSyncCoordinatorProvider).start();
      } catch (_) {
        // Offline-first: the cache keeps working.
      }
      try {
        await ref.read(cloudSyncProvider.notifier).triggerSync();
      } catch (_) {
        // The result is reported through the sync state.
      }
    });
  }

  ref.listen(
    currentUserProvider.select((user) => user?.id),
    (_, next) => onUser(next),
    fireImmediately: true,
  );
});
