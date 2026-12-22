/// Battuta — perform a setlist (or one song) on this device: the chart in the
/// right key, sections in order with the next one always named, and lyrics
/// that scroll at the tempo of the song.
///
/// With `follow` it mirrors the director of a Live session instead: the set
/// comes from the director, and the chart follows the director's place.
library;

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/platform/screen_wake_lock.dart';
import 'package:battuta/features/live_session/domain/performance_plan.dart';
import 'package:battuta/features/live_session/presentation/providers/performance_controller.dart';
import 'package:battuta/features/live_session/presentation/widgets/performance_chart.dart';
import 'package:battuta/features/live_session/presentation/widgets/performance_header.dart';
import 'package:battuta/features/live_session/presentation/widgets/performance_transport_bar.dart';
import 'package:battuta/features/live_session/presentation/widgets/section_cue_strip.dart';
import 'package:battuta/features/live_session/presentation/widgets/setlist_outline.dart';
import 'package:battuta/features/settings/presentation/providers/stage_preferences_provider.dart';
import 'package:battuta/features/sync/presentation/providers/live_follow_provider.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:battuta/features/sync/presentation/widgets/stage_cue_banner.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Width from which the setlist outline sits beside the chart.
const double _wideBreakpoint = 840;

class LivePerformancePage extends ConsumerStatefulWidget {
  /// Performs [setlistId] or, when it is null, the single song [songId].
  const LivePerformancePage({
    this.setlistId,
    this.songId,
    this.follow = false,
    super.key,
  });

  final String? setlistId;
  final String? songId;

  /// Mirror the director of the Live session this device joined.
  final bool follow;

  @override
  ConsumerState<LivePerformancePage> createState() =>
      _LivePerformancePageState();
}

class _LivePerformancePageState extends ConsumerState<LivePerformancePage> {
  late final ScreenWakeLock _wakeLock;
  // Wake lock calls run one after the other so a late enable can never
  // outlive a later disable.
  Future<void> _wakeLockCalls = Future<void>.value();
  bool _disposed = false;

  /// The follower has its own controller, apart from a set this device plays.
  NotifierProvider<PerformanceController, PerformanceState> get _provider =>
      widget.follow
      ? followerControllerProvider
      : performanceControllerProvider;

  PerformanceTarget get _target =>
      (setlistId: widget.setlistId, songId: widget.songId);

  @override
  void initState() {
    super.initState();
    _wakeLock = ref.read(screenWakeLockProvider);
    _setWakeLock(ref.read(stagePreferencesProvider).keepScreenAwake);
    if (widget.follow) {
      ref.listenManual(liveFollowProvider, (_, next) => _applyFollow(next));
    } else {
      ref.listenManual(performancePlanProvider(_target), (_, next) {
        _apply(next);
      });
    }
    // Provider state must not change while the tree is being built.
    Future<void>.microtask(() {
      if (!mounted) return;
      if (widget.follow) {
        ref.read(_provider.notifier).beginRemote();
        _applyFollow(ref.read(liveFollowProvider));
      } else {
        _apply(ref.read(performancePlanProvider(_target)));
      }
    });
  }

  void _apply(AsyncValue<PerformancePlan?> plan) {
    final value = plan.value;
    if (value != null && value.songs.isNotEmpty) {
      final notifier = ref.read(_provider.notifier);
      notifier.setPlan(value);
      // Hosting: this performance is the one the followers watch, and the
      // Live tab can bring this page back.
      ref
          .read(liveSyncControllerProvider.notifier)
          .beginPerforming(
            title: value.title,
            route: widget.setlistId != null
                ? AppRoutes.performSetlist(widget.setlistId!)
                : AppRoutes.performSong(widget.songId ?? ''),
          );
    }
  }

  /// The director sent a set or a position.
  void _applyFollow(LiveFollowState follow) {
    final session = follow.session;
    if (session == null) return;
    ref.read(_provider.notifier).mirror(session, follow.position);
  }

  void _setWakeLock(bool on) {
    _wakeLockCalls = _wakeLockCalls.then((_) async {
      try {
        // Disposed meanwhile: never take the lock, always release it.
        if (on && !_disposed) {
          await _wakeLock.enable(this);
        } else {
          await _wakeLock.disable(this);
        }
      } catch (_) {
        // A missing plugin must not break the performance.
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _setWakeLock(false);
    super.dispose();
  }

  void _leave({bool endPerformance = false}) {
    if (endPerformance && !widget.follow) {
      ref.read(liveSyncControllerProvider.notifier).endPerforming();
    }
    // A director's page can close while the performance goes on in the Live
    // tab: the chart stops scrolling, the followers keep the last place.
    ref.read(_provider.notifier).pause();
    final router = GoRouter.maybeOf(context);
    if (router == null) {
      Navigator.of(context).pop();
    } else if (router.canPop()) {
      router.pop();
    } else {
      router.go(AppRoutes.live);
    }
  }

  Future<void> _confirmEnd() async {
    final l10n = AppLocalizations.of(context);
    final end = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.livePerfEndTitle ?? 'End this live session?'),
        content: Text(
          l10n?.livePerfEndBody ?? 'You can start it again from the Live tab.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('perf_end_cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n?.cancel ?? 'Cancel'),
          ),
          TextButton(
            key: const ValueKey('perf_end_confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n?.endSessionAction ?? 'End'),
          ),
        ],
      ),
    );
    if (end == true && mounted) _leave();
  }

  String _cueLabel(AppLocalizations? l10n, PerformanceSong song, int index) {
    final cue = song.cues[index];
    return cue.isWholeSong
        ? (l10n?.livePerfWholeSong ?? 'Whole song')
        : cue.label;
  }

  /// The song's title; "Song unavailable" for one that has none (a setlist
  /// item whose song the director does not have).
  String _songTitle(AppLocalizations? l10n, PerformanceSong song) =>
      song.title.isNotEmpty
      ? song.title
      : (l10n?.livePerfSongUnavailable ?? 'Song unavailable');

  /// "Next: Chorus", or what follows the last section of the song.
  String _nextText(AppLocalizations? l10n, PerformanceState state) {
    final song = state.currentSong!;
    final plan = state.plan!;
    if (state.cueIndex < song.cues.length - 1) {
      final label = _cueLabel(l10n, song, state.cueIndex + 1);
      return l10n?.livePerfNextCue(label) ?? 'Next: $label';
    }
    if (!state.isLastSong) {
      final title = _songTitle(l10n, plan.songs[state.songIndex + 1]);
      return l10n?.livePerfNextSongCue(title) ?? 'Next song: $title';
    }
    return l10n?.livePerfLastSection ?? 'Last section of the set';
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      stagePreferencesProvider.select((p) => p.keepScreenAwake),
      (_, on) => _setWakeLock(on),
    );
    final l10n = AppLocalizations.of(context);
    final brand = BattutaBrand.of(context);
    final state = ref.watch(_provider);
    final notifier = ref.read(_provider.notifier);
    final follow = widget.follow ? ref.watch(liveFollowProvider) : null;
    final planAsync = widget.follow
        ? const AsyncData<PerformancePlan?>(null)
        : ref.watch(performancePlanProvider(_target));

    Widget body;
    final plan = planAsync.value;
    if (widget.follow && state.plan == null) {
      body = _Message(
        icon: Icons.sensors,
        title: l10n?.livePerfWaiting ?? 'Waiting for the director…',
        message:
            l10n?.livePerfWaitingBody ??
            'The set appears here as soon as the director starts.',
        actions: [
          OutlinedButton(
            key: const ValueKey('perf_close_empty'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(44, 48)),
            onPressed: _leave,
            child: Text(l10n?.livePerfClose ?? 'Close'),
          ),
        ],
      );
    } else if (!widget.follow && planAsync.isLoading && plan == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (!widget.follow && (plan == null || plan.songs.isEmpty)) {
      body = _Message(
        icon: Icons.queue_music,
        title: l10n?.livePerfNotFound ?? 'Nothing to play here',
        message:
            l10n?.livePerfNotFoundBody ??
            'The setlist or song is not on this device.',
        actions: [
          OutlinedButton(
            key: const ValueKey('perf_close_empty'),
            onPressed: _leave,
            child: Text(l10n?.livePerfClose ?? 'Close'),
          ),
        ],
      );
    } else if (state.plan == null || state.currentSong == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (state.finished) {
      body = _Message(
        icon: Icons.check_circle_outline,
        title: l10n?.livePerfSetComplete ?? 'Set complete',
        actions: [
          if (!widget.follow)
            FilledButton(
              key: const ValueKey('perf_restart'),
              style: FilledButton.styleFrom(
                backgroundColor: brand.accent,
                foregroundColor: brand.onAccent,
                minimumSize: const Size(44, 48),
              ),
              onPressed: notifier.restart,
              child: Text(l10n?.livePerfRestart ?? 'Restart'),
            ),
          OutlinedButton(
            key: const ValueKey('perf_done_close'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(44, 48)),
            onPressed: () => _leave(endPerformance: true),
            child: Text(l10n?.livePerfClose ?? 'Close'),
          ),
        ],
      );
    } else {
      body = _stage(context, l10n, state, notifier, follow);
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (state.finished || state.plan == null || widget.follow) {
          // A finished set is over: the director's performance is released.
          _leave(endPerformance: state.finished);
        } else {
          _confirmEnd();
        }
      },
      child: Scaffold(
        backgroundColor: brand.canvas,
        body: SafeArea(bottom: false, child: body),
      ),
    );
  }

  Widget _stage(
    BuildContext context,
    AppLocalizations? l10n,
    PerformanceState state,
    PerformanceController notifier,
    LiveFollowState? follow,
  ) {
    final plan = state.plan!;
    final following = widget.follow && state.following;
    final directorLeft =
        widget.follow &&
        ref.watch(liveSyncControllerProvider.select((s) => s.isReconnecting));
    final song = state.currentSong!;
    final canGoBack = state.songIndex > 0 || state.cueIndex > 0;
    final onLastCue = state.cueIndex >= song.stepCount - 1;
    final nextIsPrimary = state.atEnd && onLastCue;
    final nextLabel = state.isLastStep
        ? (l10n?.livePerfFinish ?? 'Finish')
        : (l10n?.livePerfNext ?? 'Next');

    final chart = song.isMissing
        ? _Message(
            icon: Icons.cloud_off_outlined,
            title: l10n?.livePerfMissingSong ?? 'Not on this device',
            message:
                '${_songTitle(l10n, song)}\n'
                '${l10n?.livePerfMissingBody ?? 'This song is not available here. Go to the next one.'}',
          )
        : PerformanceChart(
            key: ValueKey(song.itemId),
            song: song,
            follow: widget.follow,
          );

    final main = Column(
      children: [
        PerformanceHeader(
          song: song,
          fallbackTitle: song.isMissing ? _songTitle(l10n, song) : '',
          songNumber: state.songIndex + 1,
          songCount: plan.length,
          nextText: _nextText(l10n, state),
          onClose: widget.follow ? _leave : _confirmEnd,
        ),
        if (widget.follow)
          _FollowBar(
            directorName: follow?.session?.directorName ?? '',
            following: state.following,
            directorLeft: directorLeft,
            onPause: notifier.pauseFollowing,
            onResume: notifier.resumeFollowing,
          ),
        if (widget.follow &&
            !state.following &&
            (follow?.cueLabel.isNotEmpty ?? false))
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: StageCueBanner(label: follow!.cueLabel),
          ),
        if (song.cues.isNotEmpty) ...[
          SectionCueStrip(
            song: song,
            cueIndex: state.cueIndex,
            onSelect: (i) => notifier.jumpToCue(i),
          ),
          const SizedBox(height: 8),
        ],
        Expanded(child: chart),
      ],
    );

    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The same Row either way, so the chart keeps its state (and
              // its place) across the breakpoint.
              return Row(
                children: [
                  Expanded(child: main),
                  if (constraints.maxWidth >= _wideBreakpoint)
                    SizedBox(
                      width: 300,
                      child: SetlistOutline(
                        plan: plan,
                        songIndex: state.songIndex,
                        onSelect: (i) => notifier.jumpToCue(0, songIndex: i),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        // A follower that follows has no controls: the director drives.
        if (!following)
          PerformanceTransportBar(
            playing: state.isScrolling,
            speed: state.speed,
            bpm: song.bpm,
            nextLabel: nextLabel,
            nextIsPrimary: nextIsPrimary,
            canGoBack: canGoBack,
            onPrevious: notifier.prevCue,
            onNext: notifier.nextCue,
            onTogglePlay: notifier.toggleScroll,
            onSlower: () => notifier.stepSpeed(-1),
            onFaster: () => notifier.stepSpeed(1),
          ),
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    this.message,
    this.actions = const [],
  });

  final IconData icon;
  final String title;
  final String? message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: StageEmptyState(
        icon: icon,
        title: title,
        message: message,
        actions: actions,
      ),
    ),
  );
}

/// "Following [director]" with the button that lets a follower look around
/// and come back.
class _FollowBar extends StatelessWidget {
  const _FollowBar({
    required this.directorName,
    required this.following,
    required this.directorLeft,
    required this.onPause,
    required this.onResume,
  });

  final String directorName;
  final bool following;
  final bool directorLeft;
  final VoidCallback onPause;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final brand = BattutaBrand.of(context);
    final name = directorName.trim().isEmpty
        ? (l10n?.livePerfTheDirector ?? 'the director')
        : directorName.trim();
    final text = directorLeft
        ? (l10n?.livePerfDirectorLeft ?? 'Director left')
        : (l10n?.livePerfFollowing(name) ?? 'Following $name');
    final tone = directorLeft ? brand.danger : brand.accentInk;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        key: const ValueKey('perf_follow_bar'),
        children: [
          Expanded(
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: following ? brand.accentWash : Colors.transparent,
                borderRadius: BorderRadius.circular(BattutaRadius.sm),
                border: Border.all(
                  color: following ? brand.accent : brand.border,
                ),
              ),
              child: Text(
                text,
                key: const ValueKey('perf_follow_pill'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: following ? tone : brand.inkMuted,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: ValueKey(following ? 'perf_look_around' : 'perf_back_to_live'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(44, 44)),
            onPressed: following ? onPause : onResume,
            child: Text(
              following
                  ? (l10n?.livePerfLookAround ?? 'Look around')
                  : (l10n?.livePerfBackToLive ?? 'Back to live'),
            ),
          ),
        ],
      ),
    );
  }
}
