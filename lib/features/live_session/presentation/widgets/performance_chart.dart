/// Battuta — the chart of the song on stage: its sections in performance
/// order, scrolling by itself at the song's tempo.
library;

import 'dart:math' as math;

import 'package:battuta/features/live_session/domain/performance_plan.dart';
import 'package:battuta/features/live_session/domain/scroll_pace.dart';
import 'package:battuta/features/live_session/presentation/providers/performance_controller.dart';
import 'package:battuta/features/live_session/presentation/widgets/auto_scroll_controller.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/services/song_transposer.dart';
import 'package:battuta/features/repertoire/presentation/widgets/chord_lyrics_view.dart';
import 'package:battuta/features/settings/presentation/providers/stage_preferences_provider.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One song's chart. Give it a `ValueKey` of the song so each song starts at
/// the top with its own scroll position.
class PerformanceChart extends ConsumerStatefulWidget {
  const PerformanceChart({required this.song, this.follow = false, super.key});

  /// Whether this chart shows a director's performance (the follower's
  /// controller) instead of one this device leads.
  final bool follow;

  /// The song to show; never a missing one.
  final PerformanceSong song;

  /// The section that crosses this fraction of the viewport (from the top) is
  /// the current one.
  static const double readingLine = 0.3;

  @override
  ConsumerState<PerformanceChart> createState() => _PerformanceChartState();
}

class _PerformanceChartState extends ConsumerState<PerformanceChart>
    with SingleTickerProviderStateMixin {
  /// The controller of the performance this chart belongs to.
  NotifierProvider<PerformanceController, PerformanceState> get _provider =>
      widget.follow
      ? followerControllerProvider
      : performanceControllerProvider;

  final _scroll = ScrollController();
  late final AutoScrollController _auto;
  late List<GlobalKey> _keys;
  Size? _viewport;
  int _navToken = 0;

  /// The section at the reading line and how far through it, as last seen. A
  /// resize goes back to it, and never measures it again from the result, so
  /// resizing over and over does not drift.
  (int, double)? _kept;

  /// A move to a section is animating.
  bool _moving = false;

  /// A finger, wheel or fling is moving the chart and it has not rested yet.
  bool _userScrolling = false;

  @override
  void initState() {
    super.initState();
    _keys = List.generate(widget.song.cues.length, (_) => GlobalKey());
    _auto = AutoScrollController(
      vsync: this,
      scroll: _scroll,
      pointsPerSecond: _pointsPerSecond,
      onTick: _sync,
      onEnd: () => ref.read(_provider.notifier).pause(),
    );
    ref.listenManual(
      _provider.select((s) => s.isScrolling),
      (_, playing) => playing ? _auto.start() : _auto.stop(),
      fireImmediately: true,
    );
    ref.listenManual(_provider.select((s) => (s.navSerial, s.remoteSerial)), (
      prev,
      next,
    ) {
      if (prev == null || next.$1 != prev.$1) {
        // The player (or the director) moved to a section.
        _goToCue(animate: true);
      } else {
        // The director sent a position without changing section.
        _correctDrift();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cue = ref.read(_provider).cueIndex;
      if (cue > 0) {
        _goToCue(animate: false);
      } else {
        _updateAtEnd();
      }
    });
  }

  @override
  void didUpdateWidget(PerformanceChart old) {
    super.didUpdateWidget(old);
    final count = widget.song.cues.length;
    if (_keys.length != count) {
      _keys = List.generate(count, (_) => GlobalKey());
    }
    // The setlist was edited under the chart: sections may have moved.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateAtEnd();
    });
  }

  @override
  void dispose() {
    _auto.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ── Geometry ──────────────────────────────────────────────────────────

  /// Scroll offset at which section [i] starts, or `null` before layout.
  double? _top(int i) {
    if (i < 0 || i >= _keys.length) return null;
    final box = _keys[i].currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    return viewport?.getOffsetToReveal(box, 0).offset;
  }

  double? _height(int i) {
    if (i < 0 || i >= _keys.length) return null;
    final box = _keys[i].currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size.height : null;
  }

  /// Where the reading line is at scroll offset [pixels]. It starts at the top
  /// of the first card and moves down twice as fast as the chart until it
  /// reaches its place, so a short first section stays current on Play.
  static double _lineAt(double pixels, double viewport) =>
      pixels +
      math.min(viewport * PerformanceChart.readingLine, pixels + _topPadding);

  static const double _topPadding = 8;

  /// Scroll offset at which the reading line sits just under [top].
  static double _offsetFor(double top, double viewport) {
    final settled = viewport * PerformanceChart.readingLine;
    final ramp = (top + 2 - _topPadding) / 2;
    return ramp + _topPadding <= settled ? ramp : top + 2 - settled;
  }

  /// The distance from the top of section [i] to the top of the next one (or
  /// to its own bottom for the last), or `null` before layout.
  double? _span(int i) {
    final top = _top(i);
    if (top == null) return null;
    final next = i + 1 < _keys.length ? _top(i + 1) : null;
    if (next != null) return next - top;
    return _height(i);
  }

  /// The section at scroll offset [pixels] and how far through it (0 to 1)
  /// the reading line is. Sizes differ between devices, so positions travel
  /// as fractions of a section, never as pixels.
  (int, double)? _placeAt(double pixels, double viewport) {
    if (_keys.isEmpty) return null;
    final line = _lineAt(pixels, viewport);
    var current = 0;
    for (var i = 0; i < _keys.length; i++) {
      final top = _top(i);
      if (top != null && top <= line + 0.5) current = i;
    }
    final top = _top(current);
    final span = _span(current);
    if (top == null || span == null || span <= 0) return (current, 0);
    return (current, ((line - top) / span).clamp(0.0, 1.0));
  }

  /// Follows the chart: the section at the reading line becomes current.
  void _sync() {
    if (!_scroll.hasClients || widget.song.cues.isEmpty) return;
    final position = _scroll.position;
    final place = _placeAt(position.pixels, position.viewportDimension);
    if (place == null) return;
    _kept = place;
    final notifier = ref.read(_provider.notifier);
    notifier.reportProgress(place.$2);
    notifier.followScroll(place.$1);
    _updateAtEnd();
  }

  /// A follower's chart drifts from the director's (different screens, a
  /// stalled frame). It only snaps back when the gap is over half a line, so
  /// the chart never twitches.
  void _correctDrift() {
    if (!_scroll.hasClients) return;
    final s = ref.read(_provider);
    if (!s.remote || !s.following) return;
    final cue = s.cueIndex;
    final top = _top(cue);
    final span = _span(cue);
    if (top == null || span == null || cue >= widget.song.cues.length) return;
    final position = _scroll.position;
    final place = _placeAt(position.pixels, position.viewportDimension);
    if (place == null) return;
    final lines = math.max(
      1,
      widget.song.cues[cue].isWholeSong
          ? 1
          : ScrollPace.lyricLineCount(widget.song.cues[cue].section.lyrics),
    );
    final drift = (place.$1 + place.$2) - (cue + s.remoteProgress);
    if (drift.abs() <= 0.5 / lines) return;
    final target = _offsetFor(
      top + s.remoteProgress * span,
      position.viewportDimension,
    ).clamp(0.0, position.maxScrollExtent);
    _scroll.jumpTo(target);
    _keepPlace();
    _updateAtEnd();
  }

  void _keepPlace() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    _kept = _placeAt(position.pixels, position.viewportDimension) ?? _kept;
  }

  /// Puts [kept] back on the reading line after the chart changed size (a
  /// rotated screen, a resized window). The auto-scroll goes on.
  void _restore((int, double)? kept) {
    // A jump would cancel the drag in progress; the place is measured again
    // when the scroll rests.
    if (_userScrolling || !_scroll.hasClients) return;
    if (kept == null || _moving || kept.$1 >= widget.song.cues.length) {
      _goToCue(animate: false);
      return;
    }
    final top = _top(kept.$1);
    final span = _span(kept.$1);
    if (top == null || span == null) return;
    final position = _scroll.position;
    _scroll.jumpTo(
      // [_offsetFor] puts the line 2 points under what it is given.
      _offsetFor(
        top + kept.$2 * span - 2,
        position.viewportDimension,
      ).clamp(0.0, position.maxScrollExtent),
    );
    _updateAtEnd();
  }

  /// Whether the last section is fully on screen.
  void _updateAtEnd() {
    final notifier = ref.read(_provider.notifier);
    if (!_scroll.hasClients || _keys.isEmpty) {
      notifier.setAtEnd(true);
      return;
    }
    final last = _keys.length - 1;
    final top = _top(last);
    final height = _height(last);
    if (top == null || height == null) return;
    final position = _scroll.position;
    notifier.setAtEnd(
      top + height <= position.pixels + position.viewportDimension + 1,
    );
  }

  Future<void> _goToCue({required bool animate}) async {
    // This move wins over a fling that has not rested yet.
    _userScrolling = false;
    if (!_scroll.hasClients) return;
    final cue = ref.read(_provider).cueIndex;
    final top = _top(cue);
    if (top == null) return;
    final position = _scroll.position;
    // The cue's top sits just under the reading line, so following the scroll
    // agrees with where the player asked to be.
    // A follower lands where the director's reading line is within the cue.
    final state = ref.read(_provider);
    final progress = state.remote && state.following
        ? state.remoteProgress
        : 0.0;
    final into = progress > 0 ? progress * (_span(cue) ?? 0) : 0.0;
    final target = cue == 0 && into == 0
        ? 0.0
        : _offsetFor(
            top + into,
            position.viewportDimension,
          ).clamp(0.0, position.maxScrollExtent);
    final token = ++_navToken;
    final wasPlaying = _auto.isRunning;
    _auto.stop();
    final reduce = MediaQuery.disableAnimationsOf(context);
    _moving = animate && !reduce && (target - position.pixels).abs() > 1;
    if (_moving) {
      await _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scroll.jumpTo(target);
    }
    if (!mounted || token != _navToken) return;
    _moving = false;
    _keepPlace();
    _updateAtEnd();
    if (wasPlaying || ref.read(_provider).isScrolling) {
      _auto.start();
    }
  }

  // ── Pace ──────────────────────────────────────────────────────────────

  /// Scroll speed at the current offset. It depends on the offset alone: the
  /// section whose span holds the reading line sets it, and the span (from
  /// its top to the next section's top, or its own height for the last) is
  /// covered in that section's duration. While the line is still ramping down
  /// it moves faster than the chart, so the chart is slowed to match.
  double _pointsPerSecond() {
    if (!_scroll.hasClients || widget.song.cues.isEmpty) return 0;
    final prefs = ref.read(stagePreferencesProvider);
    final speed = ref.read(_provider).speed;
    final song = widget.song;
    final position = _scroll.position;
    final index =
        _placeAt(position.pixels, position.viewportDimension)?.$1 ?? 0;
    final span = _span(index);
    if (span == null) return 0;
    final cue = song.cues[index];
    final seconds = ScrollPace.sectionSeconds(
      lyricLines: cue.isWholeSong
          ? 0
          : ScrollPace.lyricLineCount(cue.section.lyrics),
      chords: cue.isWholeSong ? const [] : cue.section.chords,
      bpm: song.tempo,
      timeSignature: song.timeSignature,
      barsPerLine: prefs.barsPerLine,
    );
    final lineSpeed = ScrollPace.pointsPerSecond(
      height: span,
      seconds: seconds,
      adjustment: speed,
    );
    final ramping =
        position.pixels + _topPadding <
        position.viewportDimension * PerformanceChart.readingLine;
    return ramping ? lineSpeed / 2 : lineSpeed;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification is UserScrollNotification) {
      if (notification.direction != ScrollDirection.idle) {
        // Set first: the takeover below can resize the chart.
        _userScrolling = true;
        // A hand on the chart takes over from the auto-scroll (and a follower
        // stops following).
        ref.read(_provider.notifier).userScrolled();
      } else if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        // A resize ended the fling during layout: nothing can be measured
        // or sent until the frame is over.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _onRest();
        });
      } else {
        _onRest();
      }
    } else if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      _sync();
    }
    return false;
  }

  /// The drag or fling came to rest: the followers hear where.
  void _onRest() {
    if (!_userScrolling) return;
    _userScrolling = false;
    _sync();
    ref.read(_provider.notifier).publishPlace();
  }

  // ── Build ─────────────────────────────────────────────────────────────

  Map<String, SongSection> _shownSections(bool preferFlats) {
    final PerformanceSong perf = widget.song;
    final Song? song = perf.song;
    if (song == null) return const {};
    final shown = perf.semitones == 0
        ? song
        : SongTransposer.transposeSong(
            song,
            perf.semitones,
            preferSharps: preferFlats ? false : null,
          );
    return {for (final s in shown.sections) s.id: s};
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final prefs = ref.watch(stagePreferencesProvider);
    final sections = _shownSections(prefs.preferFlats);
    final cues = widget.song.cues;

    return LayoutBuilder(
      builder: (context, constraints) {
        final previous = _viewport;
        _viewport = constraints.biggest;
        if (previous != null && previous != _viewport) {
          // Rotated or resized: keep the place on screen. Taken now, before
          // the new layout.
          final kept = _kept;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _restore(kept);
          });
        }
        return NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: SingleChildScrollView(
            key: const ValueKey('performance_chart_scroll'),
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < cues.length; i++)
                  KeyedSubtree(
                    key: _keys[i],
                    child: ChordSectionCard(
                      section: (sections[cues[i].section.id] ?? cues[i].section)
                          .copyWith(
                            name: cues[i].isWholeSong
                                ? (l10n?.livePerfWholeSong ?? 'Whole song')
                                : cues[i].label,
                            repeatCount: 1,
                          ),
                      transpositionSemitones: 0,
                      viewMode: SongViewMode.both,
                      chartTextScale: prefs.chartTextScale,
                      preferSharps: !prefs.preferFlats,
                    ),
                  ),
                // Room for the last section to rise to the reading line.
                SizedBox(height: constraints.maxHeight * 0.7),
              ],
            ),
          ),
        );
      },
    );
  }
}
