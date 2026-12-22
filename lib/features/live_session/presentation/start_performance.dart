/// Battuta — the one way to start a performance, whatever button asks for it.
library;

import 'package:battuta/features/live_session/presentation/providers/performance_controller.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Starts the set or song at [route] (`AppRoutes.performSetlist` or
/// `performSong`) from the top.
///
/// A director's performance is still held after "End", so its place is dropped
/// here. Going back to where it was is what "Open performance" is for, which
/// does not come through here.
void startPerformance(BuildContext context, WidgetRef ref, String route) {
  // No sync controller yet: this device never hosted, nothing is held.
  if (ref.exists(liveSyncControllerProvider) &&
      ref.read(liveSyncControllerProvider).performing?.route == route) {
    ref.read(performanceControllerProvider.notifier).startOver();
  }
  context.push(route);
}
