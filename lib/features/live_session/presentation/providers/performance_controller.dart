/// Battuta — the state of a performance: which song and section is on, whether
/// the chart is scrolling and how fast.
library;

import 'dart:async';

import 'package:battuta/features/live_session/domain/performance_plan.dart';
import 'package:battuta/features/live_session/domain/performance_sync.dart';
import 'package:battuta/features/live_session/domain/scroll_pace.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/settings/presentation/providers/stage_preferences_provider.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What to perform: a setlist, or a single song. Exactly one is set.
typedef PerformanceTarget = ({String? setlistId, String? songId});

/// The plan for [PerformanceTarget]: `null` data when it does not exist.
///
/// Rebuilds when the setlist or the songs change, so edits show up mid-session.
final performancePlanProvider = Provider.autoDispose
    .family<AsyncValue<PerformancePlan?>, PerformanceTarget>((ref, target) {
      final setlistId = target.setlistId;
      if (setlistId != null) {
        final setlist = ref.watch(setlistByIdProvider(setlistId));
        final songs = ref.watch(repertoireProvider);
        if (setlist.hasError) {
          return AsyncError(setlist.error!, setlist.stackTrace!);
        }
        if (songs.hasError) return AsyncError(songs.error!, songs.stackTrace!);
        if (!setlist.hasValue || !songs.hasValue) return const AsyncLoading();
        final found = setlist.value;
        if (found == null) return const AsyncData(null);
        return AsyncData(
          PerformancePlan.fromSetlist(found, {
            for (final song in songs.value!) song.id: song,
          }),
        );
      }
      final songId = target.songId;
      if (songId == null) return const AsyncData(null);
      final song = ref.watch(songByIdProvider(songId));
      if (song.hasError) return AsyncError(song.error!, song.stackTrace!);
      if (!song.hasValue) return const AsyncLoading();
      final Song? found = song.value;
      return AsyncData(
        found == null
            ? null
            // By the route's id: the one the song had keeps its place through
            // the rename of the first sync.
            : PerformancePlan.fromSong(found, routeId: songId),
      );
    });

/// Keeps a director's performance in step while [route]'s page may be closed:
/// edits still reach the followers, and a set or song that is gone ends it.
///
/// The controller listens to it through the container, so it counts as active:
/// without an active listener Riverpod stops recomputing the plan.
final _directorHoldProvider = Provider.autoDispose.family<void, String>((
  ref,
  route,
) {
  final query = Uri.parse(route).queryParameters;
  final setlistId = query['setlist'];
  final target = (setlistId: setlistId, songId: query['song']);

  // A deleted setlist reads as an error, not as "not found": it counts as gone
  // only once the list itself has settled without it.
  bool setlistDeleted() {
    final all = ref.read(setlistsProvider);
    return !all.isLoading &&
        !all.hasError &&
        all.hasValue &&
        !all.requireValue.any((s) => s.id == setlistId);
  }

  ref.listen(performanceControllerProvider, (_, _) {});
  ref.listen(performancePlanProvider(target), (_, next) {
    final sync = ref.read(liveSyncControllerProvider.notifier);
    switch (next) {
      case AsyncData(value: final plan?) when plan.songs.isNotEmpty:
        ref.read(performanceControllerProvider.notifier).setPlan(plan);
        sync.beginPerforming(title: plan.title, route: route);
      case AsyncData(value: null):
        sync.endPerforming();
      case AsyncError() when setlistId != null && setlistDeleted():
        sync.endPerforming();
      // Only another account's failed read gets here: a song that was shown
      // stays through every other one.
      case AsyncError() when setlistId == null:
        sync.endPerforming();
      default:
        break;
    }
  });
});

/// Immutable state of a performance.
class PerformanceState {
  const PerformanceState({
    this.plan,
    this.songIndex = 0,
    this.cueIndex = 0,
    this.isScrolling = false,
    this.speed = ScrollPace.defaultAdjustment,
    this.atEnd = false,
    this.finished = false,
    this.navSerial = 0,
    this.remote = false,
    this.following = true,
    this.remoteProgress = 0,
    this.remoteSerial = 0,
  });

  /// What is being performed; `null` until it is loaded.
  final PerformancePlan? plan;

  final int songIndex;

  /// Section within the current song.
  final int cueIndex;

  /// Whether the chart auto-scrolls.
  final bool isScrolling;

  /// The player's speed adjustment (0.5 to 2.0) for the current song.
  final double speed;

  /// Whether the last section of the current song is fully on screen.
  final bool atEnd;

  /// Whether the whole set has been played.
  final bool finished;

  /// Counts moves the player asked for (next, previous, a chip, restart), so
  /// the chart scrolls to them; scrolling that moves the cue does not count.
  final int navSerial;

  /// This device mirrors a director's performance instead of leading its own.
  final bool remote;

  /// While [remote]: whether the chart follows the director. A follower that
  /// looks around has it off until "Back to live".
  final bool following;

  /// How far the director's reading line is through the current section
  /// (0 to 1) as of the last position heard.
  final double remoteProgress;

  /// Counts the director's positions applied, so the chart can correct drift.
  final int remoteSerial;

  /// What comes after the current section: the next section's label, or the
  /// next song's title; empty at the end of the set or before a whole song.
  String get nextLabel {
    final song = currentSong;
    final p = plan;
    if (song == null || p == null) return '';
    if (cueIndex < song.cues.length - 1) {
      final cue = song.cues[cueIndex + 1];
      return cue.isWholeSong ? '' : cue.label;
    }
    if (!isLastSong) return p.songs[songIndex + 1].title;
    return '';
  }

  PerformanceSong? get currentSong {
    final p = plan;
    if (p == null || songIndex < 0 || songIndex >= p.songs.length) return null;
    return p.songs[songIndex];
  }

  bool get isLastSong => plan != null && songIndex >= plan!.songs.length - 1;

  bool get isLastStep {
    final s = currentSong;
    return s != null && isLastSong && cueIndex >= s.stepCount - 1;
  }

  PerformanceState copyWith({
    PerformancePlan? plan,
    int? songIndex,
    int? cueIndex,
    bool? isScrolling,
    double? speed,
    bool? atEnd,
    bool? finished,
    int? navSerial,
    bool? remote,
    bool? following,
    double? remoteProgress,
    int? remoteSerial,
  }) => PerformanceState(
    plan: plan ?? this.plan,
    songIndex: songIndex ?? this.songIndex,
    cueIndex: cueIndex ?? this.cueIndex,
    isScrolling: isScrolling ?? this.isScrolling,
    speed: speed ?? this.speed,
    atEnd: atEnd ?? this.atEnd,
    finished: finished ?? this.finished,
    navSerial: navSerial ?? this.navSerial,
    remote: remote ?? this.remote,
    following: following ?? this.following,
    remoteProgress: remoteProgress ?? this.remoteProgress,
    remoteSerial: remoteSerial ?? this.remoteSerial,
  );
}

/// Drives a performance. Lives while the performance page is open, and for a
/// director's set as long as it is being performed.
class PerformanceController extends Notifier<PerformanceState> {
  /// [directs] is false for the follower's copy, which never outlives its page.
  PerformanceController({this.directs = true});

  final bool directs;

  /// How often a scrolling director repeats its position, so followers can
  /// correct drift.
  static const Duration heartbeat = Duration(seconds: 2);

  Timer? _heartbeat;

  /// The director's reading line, as a fraction of the current section.
  double _progress = 0;

  /// The song, section and progress of the last position sent.
  (int, int, double)? _sentPlace;

  /// The label last sent as the director's next cue.
  String? _sentCue;

  /// The session frame the follower's plan was built from.
  LiveSessionFrame? _mirrored;

  /// The newest position the director sent (follower).
  LivePositionFrame? _latest;

  @override
  PerformanceState build() {
    listenSelf(_onChanged);
    ref.listen(liveSyncControllerProvider.select((s) => s.isHosting), (
      _,
      hosting,
    ) {
      if (hosting) {
        _publishAll();
      } else {
        _stopHeartbeat();
      }
    });
    if (directs) _holdWhilePerforming();
    ref.onDispose(_stopHeartbeat);
    return const PerformanceState();
  }

  /// A director's performance outlives its page: leaving the page keeps the
  /// followers' view, and the Live tab can bring the page back.
  void _holdWhilePerforming() {
    ProviderSubscription<void>? hold;
    void release() {
      hold?.close();
      hold = null;
    }

    ref.listen(liveSyncControllerProvider.select((s) => s.performing?.route), (
      _,
      route,
    ) {
      release();
      if (route != null) {
        hold = ref.container.listen(_directorHoldProvider(route), (_, _) {});
      }
    });
    ref.onDispose(release);
  }

  // ── Director: publish ─────────────────────────────────────────────────

  bool get _directing =>
      !state.remote && ref.read(liveSyncControllerProvider).isHosting;

  void _onChanged(PerformanceState? prev, PerformanceState next) {
    if (next.remote || next.plan == null) return;
    if (!ref.read(liveSyncControllerProvider).isHosting) return;
    if (prev?.plan != next.plan) _publishSession(next.plan!);
    final navigated = prev == null || prev.navSerial != next.navSerial;
    if (navigated) _progress = 0;
    final moved =
        navigated ||
        prev.songIndex != next.songIndex ||
        prev.cueIndex != next.cueIndex ||
        prev.isScrolling != next.isScrolling ||
        prev.speed != next.speed ||
        prev.finished != next.finished;
    if (moved) _publishPosition(next);
    _syncHeartbeat(next);
  }

  void _publishAll() {
    final current = state;
    if (current.remote || current.plan == null) return;
    // A new connection has not heard the next-cue label yet.
    _sentCue = null;
    _publishSession(current.plan!);
    _publishPosition(current);
    _syncHeartbeat(current);
  }

  void _publishSession(PerformancePlan plan) {
    ref
        .read(liveSyncControllerProvider.notifier)
        .publishSession(sessionFrameOf(plan, ref.read(liveDeviceNameProvider)));
  }

  void _publishPosition(PerformanceState s) {
    if (s.plan == null) return;
    _sentPlace = (s.songIndex, s.cueIndex, _progress);
    final sync = ref.read(liveSyncControllerProvider.notifier);
    sync.publishPosition(
      LivePositionFrame(
        songIndex: s.songIndex,
        cueIndex: s.cueIndex,
        scrolling: s.isScrolling && !s.finished,
        speed: s.speed,
        progress: _progress,
        seq: 0,
        finished: s.finished,
      ),
    );
    final label = s.nextLabel;
    if (label != _sentCue) {
      _sentCue = label;
      sync.publishCue(LiveCueFrame(label));
    }
  }

  void _syncHeartbeat(PerformanceState s) {
    if (s.isScrolling && !s.finished) {
      _heartbeat ??= Timer.periodic(heartbeat, (_) {
        if (_directing) _publishPosition(state);
      });
    } else {
      _stopHeartbeat();
    }
  }

  void _stopHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = null;
  }

  /// The chart reports how far its reading line is through the current
  /// section (0 to 1); the next position the director sends carries it.
  void reportProgress(double value) {
    if (state.remote) return;
    _progress = value.isFinite ? value.clamp(0.0, 1.0) : 0.0;
  }

  /// The director's chart came to rest after a drag or fling: the followers
  /// hear where, unless that is what they heard last.
  void publishPlace() {
    if (!_directing || state.plan == null) return;
    if ((state.songIndex, state.cueIndex, _progress) == _sentPlace) return;
    _publishPosition(state);
  }

  // ── Follower: apply ───────────────────────────────────────────────────

  /// This device mirrors a director. Call once, before the first position.
  void beginRemote() {
    if (state.remote) return;
    state = state.copyWith(remote: true, following: true);
  }

  /// The director's set and place as of now: performs the set from the
  /// director's snapshots and follows its position (unless this device is
  /// looking around). Call it for every session or position heard.
  void mirror(LiveSessionFrame session, LivePositionFrame? position) {
    beginRemote();
    // The set is rebuilt only when a new `session` frame arrived; positions
    // and cues come far more often.
    if (!identical(session, _mirrored)) {
      _mirrored = session;
      setPlan(planFromSession(session));
    }
    if (position != null) applyPosition(position);
  }

  /// The director moved: follows it unless this device is looking around.
  void applyPosition(LivePositionFrame frame) {
    _latest = frame;
    if (state.remote && state.following) _apply(frame, recenter: false);
  }

  void _apply(LivePositionFrame f, {required bool recenter}) {
    final plan = state.plan;
    if (plan == null || f.songIndex < 0 || f.songIndex >= plan.songs.length) {
      return;
    }
    final song = plan.songs[f.songIndex];
    final cue = f.cueIndex.clamp(0, song.stepCount - 1);
    final sameSong = f.songIndex == state.songIndex;
    final placeChanged =
        recenter ||
        !sameSong ||
        cue != state.cueIndex ||
        f.finished != state.finished;
    state = state.copyWith(
      songIndex: f.songIndex,
      cueIndex: cue,
      isScrolling: f.scrolling && !f.finished,
      speed: ScrollPace.normalizeAdjustment(f.speed),
      atEnd: sameSong ? state.atEnd : false,
      finished: f.finished,
      remoteProgress: f.progress,
      remoteSerial: state.remoteSerial + 1,
      navSerial: placeChanged ? state.navSerial + 1 : state.navSerial,
    );
  }

  /// Stops following to look around; the director goes on without us.
  void pauseFollowing() {
    if (state.remote && state.following) {
      state = state.copyWith(following: false);
    }
  }

  /// "Back to live": catches up with where the director is now.
  void resumeFollowing() {
    if (!state.remote || state.following) return;
    state = state.copyWith(following: true);
    final latest = _latest;
    if (latest != null) _apply(latest, recenter: true);
  }

  /// A hand on the chart: auto-scroll stops, and a follower stops following.
  void userScrolled() {
    pauseFollowing();
    pause();
  }

  /// A move the player makes on a mirrored performance stops the following.
  void _takeOver() => pauseFollowing();

  /// Loads or reloads the plan. When the setlist was edited mid-session the
  /// current song stays (found by its item id) if it still exists.
  void setPlan(PerformancePlan plan) {
    if (state.plan == plan) return;
    var songIndex = 0;
    var cueIndex = 0;
    final current = state.currentSong;
    if (current != null) {
      final kept = plan.indexOfItem(current.itemId);
      if (kept >= 0) {
        songIndex = kept;
        cueIndex = state.cueIndex.clamp(0, plan.songs[kept].stepCount - 1);
      }
    }
    // A different set (no song in common): nothing of the old one carries
    // over, not "Set complete", not the scrolling.
    final old = state.plan;
    final sameSet =
        old != null && plan.songs.any((s) => old.indexOfItem(s.itemId) >= 0);
    final fresh = old != null && !sameSet;
    final placeChanged =
        state.plan == null ||
        songIndex != state.songIndex ||
        cueIndex != state.cueIndex;
    state = PerformanceState(
      plan: plan,
      songIndex: songIndex,
      cueIndex: cueIndex,
      isScrolling: fresh ? false : state.isScrolling,
      speed: _savedSpeed(plan, songIndex),
      atEnd: fresh ? false : state.atEnd,
      finished: fresh ? false : state.finished,
      remote: state.remote,
      following: state.following,
      remoteProgress: state.remoteProgress,
      remoteSerial: state.remoteSerial,
      // The chart only moves when the place in the set changed (the song was
      // removed or shifted); an unrelated edit keeps the scroll as it is. A
      // different set always counts as a move, so the followers hear its
      // position and next cue even at the same indices.
      navSerial: placeChanged || fresh ? state.navSerial + 1 : state.navSerial,
    );
  }

  double _savedSpeed(PerformancePlan plan, int songIndex) {
    if (songIndex < 0 || songIndex >= plan.songs.length) {
      return ScrollPace.defaultAdjustment;
    }
    final saved = ref
        .read(stagePreferencesProvider)
        .songSpeeds[plan.songs[songIndex].songId];
    return ScrollPace.normalizeAdjustment(
      saved ?? ScrollPace.defaultAdjustment,
    );
  }

  void _goTo(int songIndex, int cueIndex) {
    final plan = state.plan;
    if (plan == null) return;
    _takeOver();
    final sameSong = songIndex == state.songIndex;
    state = state.copyWith(
      songIndex: songIndex,
      cueIndex: cueIndex,
      speed: sameSong ? state.speed : _savedSpeed(plan, songIndex),
      atEnd: sameSong ? state.atEnd : false,
      finished: false,
      navSerial: state.navSerial + 1,
    );
  }

  /// The next section; past the last one, the next song's first. After the
  /// last section of the set the performance is finished.
  void nextCue() {
    final song = state.currentSong;
    if (song == null || state.finished) return;
    if (state.cueIndex < song.stepCount - 1) {
      _goTo(state.songIndex, state.cueIndex + 1);
    } else {
      nextSong();
    }
  }

  /// The previous section; before the first one, the previous song's last.
  void prevCue() {
    final plan = state.plan;
    if (plan == null) return;
    if (state.finished) {
      _goTo(state.songIndex, state.cueIndex);
      return;
    }
    if (state.cueIndex > 0) {
      _goTo(state.songIndex, state.cueIndex - 1);
    } else if (state.songIndex > 0) {
      final previous = plan.songs[state.songIndex - 1];
      _goTo(state.songIndex - 1, previous.stepCount - 1);
    }
  }

  /// The next song from its first section; after the last song the set is
  /// finished.
  void nextSong() {
    final plan = state.plan;
    if (plan == null || state.finished) return;
    if (state.songIndex < plan.songs.length - 1) {
      _goTo(state.songIndex + 1, 0);
    } else {
      _takeOver();
      state = state.copyWith(finished: true, isScrolling: false);
    }
  }

  /// The previous song from its first section.
  void prevSong() {
    if (state.plan == null || state.songIndex == 0) return;
    _goTo(state.songIndex - 1, 0);
  }

  /// Goes to section [cueIndex] of song [songIndex] (the current one by
  /// default). Out-of-range values are ignored.
  void jumpToCue(int cueIndex, {int? songIndex}) {
    final plan = state.plan;
    if (plan == null) return;
    final song = songIndex ?? state.songIndex;
    if (song < 0 || song >= plan.songs.length) return;
    if (cueIndex < 0 || cueIndex >= plan.songs[song].stepCount) return;
    _goTo(song, cueIndex);
  }

  /// The chart scrolled to section [index]: follows it without moving the
  /// chart again.
  void followScroll(int index) {
    final song = state.currentSong;
    if (song == null || index == state.cueIndex) return;
    if (index < 0 || index >= song.stepCount) return;
    state = state.copyWith(cueIndex: index);
  }

  /// Whether the last section of the current song is fully on screen.
  void setAtEnd(bool value) {
    if (value == state.atEnd) return;
    state = state.copyWith(atEnd: value);
  }

  void toggleScroll() {
    if (state.finished) return;
    _takeOver();
    state = state.copyWith(isScrolling: !state.isScrolling);
  }

  void pause() {
    if (!state.isScrolling) return;
    state = state.copyWith(isScrolling: false);
  }

  /// Sets the speed adjustment (snapped to 0.1 inside 0.5 to 2.0) and keeps it
  /// for this song on this device.
  void setSpeed(double value) {
    final song = state.currentSong;
    final speed = ScrollPace.normalizeAdjustment(value);
    _takeOver();
    state = state.copyWith(speed: speed);
    if (song != null && song.songId.isNotEmpty) {
      ref
          .read(stagePreferencesProvider.notifier)
          .setSongSpeed(song.songId, speed);
    }
  }

  /// One step faster (`1`) or slower (`-1`).
  void stepSpeed(int direction) =>
      setSpeed(state.speed + direction * ScrollPace.adjustmentStep);

  /// Start was tapped for the set a director's performance still holds: its
  /// place is forgotten, so the plan the page loads next opens at the top (even
  /// if the set was reordered in the meantime).
  void startOver() => state = const PerformanceState();

  /// Starts the set again from the first song.
  void restart() {
    final plan = state.plan;
    if (plan == null) return;
    state = PerformanceState(
      plan: plan,
      speed: _savedSpeed(plan, 0),
      navSerial: state.navSerial + 1,
      remote: state.remote,
      following: state.following,
    );
  }
}

final performanceControllerProvider =
    NotifierProvider.autoDispose<PerformanceController, PerformanceState>(
      PerformanceController.new,
    );

/// A follower's copy of the director's performance. Separate from
/// [performanceControllerProvider] so following never touches a set this
/// device performs on its own, and the other way round.
final followerControllerProvider =
    NotifierProvider.autoDispose<PerformanceController, PerformanceState>(
      () => PerformanceController(directs: false),
    );
