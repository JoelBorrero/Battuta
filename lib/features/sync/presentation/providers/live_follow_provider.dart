/// Battuta — what a follower knows of the director's performance: the set,
/// where the director is and what comes next.
library;

import 'dart:async';

import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'live_sync_provider.dart';

@immutable
class LiveFollowState {
  const LiveFollowState({
    this.session,
    this.position,
    this.cueLabel = '',
    this.updateRequired = false,
  });

  /// The set the director performs; `null` until it arrives.
  final LiveSessionFrame? session;

  /// The newest position heard.
  final LivePositionFrame? position;

  /// What the director plays next (empty when nothing follows).
  final String cueLabel;

  /// The director speaks another protocol version: nothing can be followed.
  final bool updateRequired;

  @override
  bool operator ==(Object other) =>
      other is LiveFollowState &&
      identical(other.session, session) &&
      other.position == position &&
      other.cueLabel == cueLabel &&
      other.updateRequired == updateRequired;

  @override
  int get hashCode => Object.hash(
    identityHashCode(session),
    position,
    cueLabel,
    updateRequired,
  );
}

final liveFollowProvider =
    NotifierProvider<LiveFollowNotifier, LiveFollowState>(
      LiveFollowNotifier.new,
    );

class LiveFollowNotifier extends Notifier<LiveFollowState> {
  @override
  LiveFollowState build() {
    final service = ref.watch(liveSyncServiceProvider);
    final subs = <StreamSubscription<dynamic>>[
      service.frames.listen(_onFrame),
      // Leaving (or ending) forgets the performance. A dropped connection
      // that is being re-established ("reconnecting") keeps the last state.
      service.statusStream.listen((status) {
        if (status == LiveSyncStatus.disconnected ||
            status == LiveSyncStatus.error) {
          state = const LiveFollowState();
        }
      }),
    ];
    ref.onDispose(() {
      for (final sub in subs) {
        sub.cancel();
      }
    });
    return const LiveFollowState();
  }

  void _onFrame(LiveFrame frame) {
    switch (frame) {
      case LiveSessionFrame():
        state = LiveFollowState(
          session: frame,
          position: state.position,
          cueLabel: state.cueLabel,
        );
      case LivePositionFrame():
        state = LiveFollowState(
          session: state.session,
          position: frame,
          cueLabel: state.cueLabel,
        );
      case LiveCueFrame():
        state = LiveFollowState(
          session: state.session,
          position: state.position,
          cueLabel: frame.label,
        );
      case LiveUnsupportedFrame():
        state = LiveFollowState(
          session: state.session,
          position: state.position,
          cueLabel: state.cueLabel,
          updateRequired: true,
        );
    }
  }
}
