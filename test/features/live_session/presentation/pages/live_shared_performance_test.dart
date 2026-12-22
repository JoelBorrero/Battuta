import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/platform/screen_wake_lock.dart';
import 'package:battuta/core/services/device_preferences_storage.dart';
import 'package:battuta/features/live_session/domain/performance_plan.dart';
import 'package:battuta/features/live_session/domain/performance_sync.dart';
import 'package:battuta/features/live_session/presentation/pages/live_performance_page.dart';
import 'package:battuta/features/live_session/presentation/pages/live_session_page.dart';
import 'package:battuta/features/live_session/presentation/providers/performance_controller.dart';
import 'package:battuta/features/live_session/presentation/widgets/performance_start_card.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/presentation/pages/setlist_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/settings/presentation/providers/stage_preferences_provider.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/models/live_join_address.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:battuta/features/sync/presentation/providers/live_follow_provider.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:battuta/features/team/domain/entities/service_event.dart';
import 'package:battuta/features/team/presentation/providers/calendar_providers.dart';
import 'package:battuta/features/team/presentation/widgets/service_event_card.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' show Either, Left;
import 'package:go_router/go_router.dart';

import '../../../../support/chart_place.dart';
import '../../../../support/device_prefs_fakes.dart';
import '../../../../support/fake_organization_repository.dart';
import '../../../../support/live_fakes.dart';
import '../../../../support/memory_storage.dart';
import '../../../../support/team_fixtures.dart';

String lyrics(String tag, int lines) =>
    [for (var i = 0; i < lines; i++) '[E]$tag $i [A]more'].join('\n');

Song songOf(
  String id,
  String title, {
  String key = 'E',
  int tempo = 120,
  List<(String, int, int)> sections = const [],
}) => Song(
  id: id,
  title: title,
  artist: 'Artist',
  key: key,
  tempo: tempo,
  sections: [
    for (var i = 0; i < sections.length; i++)
      SongSection(
        id: '$id-$i',
        name: sections[i].$1,
        orderIndex: i,
        repeatCount: sections[i].$3,
        lyrics: lyrics(sections[i].$1, sections[i].$2),
        rehearsalNotes: 'private note',
      ),
  ],
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

/// Reads that can be made to fail, and a delete that takes its time: the song
/// stays readable until it is over.
class FailingSongRepository extends InMemorySongRepository {
  FailingSongRepository(List<Song> songs) : super(initialSongs: songs);

  bool failReads = false;
  bool failDelete = false;
  Duration deleteDelay = Duration.zero;

  @override
  Future<Either<Failure, List<Song>>> getAllSongs() async => failReads
      ? const Left(CacheFailure(message: 'read failed'))
      : await super.getAllSongs();

  @override
  Future<Either<Failure, void>> deleteSong(String id) async {
    if (deleteDelay > Duration.zero) await Future<void>.delayed(deleteDelay);
    if (failDelete) return const Left(CacheFailure(message: 'delete failed'));
    return super.deleteSong(id);
  }
}

class FailingSetlistRepository extends InMemorySetlistRepository {
  FailingSetlistRepository(List<Setlist> setlists)
    : super(initialSetlists: setlists);

  bool failReads = false;

  @override
  Future<Either<Failure, List<Setlist>>> getAllSetlists() async => failReads
      ? const Left(CacheFailure(message: 'read failed'))
      : await super.getAllSetlists();

  @override
  Future<Either<Failure, Setlist>> getSetlistById(String id) async => failReads
      ? const Left(CacheFailure(message: 'read failed'))
      : await super.getSetlistById(id);
}

void main() {
  late FakeLiveSyncService service;
  late FakeLiveSessionDiscovery discovery;
  late MemoryStorage storage;

  final wayMaker = songOf(
    'a',
    'Way Maker',
    sections: [('Verse', 8, 1), ('Chorus', 8, 1), ('Bridge', 8, 1)],
  );
  final grace = songOf(
    'b',
    'Amazing Grace',
    key: 'G',
    tempo: 72,
    sections: [('Verse', 4, 1)],
  );
  final setlist = Setlist(
    id: 'set',
    title: 'Sunday',
    items: const [
      SetlistItem(id: 'i1', songId: 'a', orderIndex: 0, keyOverride: 'G'),
      SetlistItem(id: 'i2', songId: 'b', orderIndex: 1),
    ],
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );
  final setlist2 = Setlist(
    id: 'set2',
    title: 'Evening',
    items: const [SetlistItem(id: 'j1', songId: 'b', orderIndex: 0)],
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );
  final directorPlan = PerformancePlan.fromSetlist(setlist, {
    'a': wayMaker,
    'b': grace,
  });
  final session = sessionFrameOf(directorPlan, 'Joel iPad');

  LivePositionFrame position({
    int song = 0,
    int cue = 0,
    bool scrolling = false,
    double speed = 1,
    double progress = 0,
    required int seq,
    bool finished = false,
  }) => LivePositionFrame(
    songIndex: song,
    cueIndex: cue,
    scrolling: scrolling,
    speed: speed,
    progress: progress,
    seq: seq,
    finished: finished,
  );

  ProviderContainer makeContainer({
    bool withSongs = true,
    InMemorySongRepository? songs,
    InMemorySetlistRepository? setlists,
    List<Override> extra = const [],
  }) {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        songRepositoryProvider.overrideWithValue(
          songs ??
              InMemorySongRepository(
                initialSongs: withSongs ? [wayMaker, grace] : const [],
              ),
        ),
        setlistRepositoryProvider.overrideWithValue(
          setlists ??
              InMemorySetlistRepository(initialSetlists: [setlist, setlist2]),
        ),
        screenWakeLockProvider.overrideWithValue(FakeScreenWakeLock()),
        devicePreferencesStorageProvider.overrideWithValue(storage),
        liveSyncServiceProvider.overrideWithValue(service),
        liveSessionDiscoveryProvider.overrideWithValue(discovery),
        liveDeviceNameProvider.overrideWithValue('Test iPad'),
        ...extra,
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Widget app(ProviderContainer container, Widget home) =>
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: home,
        ),
      );

  setUp(() {
    service = FakeLiveSyncService();
    discovery = FakeLiveSessionDiscovery();
    storage = MemoryStorage();
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  double offset(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('performance_chart_scroll')),
          matching: find.byType(Scrollable),
        ),
      )
      .position
      .pixels;

  group('a follower', () {
    late ProviderContainer container;

    Future<void> pumpFollower(WidgetTester tester) async {
      phone(tester);
      service.emitStatus(LiveSyncStatus.connected);
      container = makeContainer(withSongs: false);
      // Connect the sync controller so it hears the service.
      container.read(liveSyncControllerProvider);
      await tester.pumpWidget(
        app(container, const LivePerformancePage(follow: true)),
      );
      await tester.pumpAndSettle();
    }

    PerformanceState state() => container.read(followerControllerProvider);

    testWidgets('waits for the director, then shows its set and place', (
      tester,
    ) async {
      await pumpFollower(tester);
      expect(find.text('Waiting for the director…'), findsOneWidget);

      service.emitFrame(session);
      service.emitFrame(position(cue: 1, seq: 1));
      await tester.pumpAndSettle();

      expect(find.text('Following Joel iPad'), findsOneWidget);
      // The song is not in this device's library, and stays out of it.
      expect(find.text('Song 1 of 2 · Way Maker · G'), findsOneWidget);
      expect(state().cueIndex, 1);
      expect(find.text('Next: Bridge'), findsOneWidget);
      expect(
        await container.read(songRepositoryProvider).watchAllSongs().first,
        isEmpty,
      );
      // The director drives: no transport.
      expect(find.byKey(const ValueKey('perf_next')), findsNothing);

      service.emitFrame(position(song: 1, seq: 2));
      await tester.pumpAndSettle();
      expect(find.text('Song 2 of 2 · Amazing Grace · G'), findsOneWidget);
    });

    testWidgets('keeps its own sharps and flats choice', (tester) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(seq: 1));
      await tester.pumpAndSettle();
      // E up to G: G and C on the chart, never the director's original E.
      expect(find.text('G'), findsWidgets);
      expect(find.text('E'), findsNothing);
    });

    testWidgets('the director speed and play state apply', (tester) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(scrolling: true, speed: 1.3, seq: 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(state().isScrolling, isTrue);
      expect(state().speed, 1.3);

      service.emitFrame(position(speed: 1.3, seq: 2));
      await tester.pumpAndSettle();
      expect(state().isScrolling, isFalse);
    });

    testWidgets('Look around frees the follower, Back to live re-syncs', (
      tester,
    ) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(seq: 1));
      service.emitFrame(const LiveCueFrame('Chorus'));
      await tester.pumpAndSettle();
      expect(find.text('DIRECTOR NEXT'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('perf_look_around')));
      await tester.pumpAndSettle();
      // Own controls and the director's next cue appear.
      expect(find.byKey(const ValueKey('perf_next')), findsOneWidget);
      expect(find.text('DIRECTOR NEXT'), findsOneWidget);
      expect(find.text('CHORUS'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      expect(state().cueIndex, 1);

      // The director moves on while we look around: nothing follows.
      service.emitFrame(position(cue: 2, seq: 2));
      await tester.pumpAndSettle();
      expect(state().cueIndex, 1);

      await tester.tap(find.byKey(const ValueKey('perf_back_to_live')));
      await tester.pumpAndSettle();
      expect(state().cueIndex, 2);
      expect(state().following, isTrue);
      expect(find.text('Following Joel iPad'), findsOneWidget);
      expect(find.byKey(const ValueKey('perf_next')), findsNothing);
    });

    testWidgets('moving the chart by hand stops following', (tester) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(seq: 1));
      await tester.pumpAndSettle();

      await tester.drag(
        find.byKey(const ValueKey('performance_chart_scroll')),
        const Offset(0, -150),
      );
      await tester.pumpAndSettle();
      expect(state().following, isFalse);
      expect(find.byKey(const ValueKey('perf_back_to_live')), findsOneWidget);
    });

    testWidgets('lands at the director\'s place inside a section', (
      tester,
    ) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(cue: 1, seq: 1));
      await tester.pumpAndSettle();
      final atTop = offset(tester);

      service.emitFrame(position(cue: 1, progress: 0.5, seq: 2));
      await tester.pumpAndSettle();
      final inside = offset(tester);
      service.emitFrame(position(cue: 2, seq: 3));
      await tester.pumpAndSettle();
      final next = offset(tester);

      expect(inside, greaterThan(atTop));
      expect(inside, lessThan(next));
    });

    testWidgets('only corrects drift of more than half a line', (tester) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(cue: 1, seq: 1));
      await tester.pumpAndSettle();
      final start = offset(tester);

      // 8 lyric lines: half a line is 1/16 of the section.
      service.emitFrame(position(cue: 1, progress: 0.03, seq: 2));
      await tester.pumpAndSettle();
      expect(offset(tester), start);

      service.emitFrame(position(cue: 1, progress: 0.5, seq: 3));
      await tester.pumpAndSettle();
      expect(offset(tester), greaterThan(start));
    });

    testWidgets('shows Director left while reconnecting, keeps the place', (
      tester,
    ) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(cue: 1, seq: 1));
      await tester.pumpAndSettle();

      service.emitStatus(LiveSyncStatus.reconnecting);
      await tester.pumpAndSettle();
      expect(find.text('Director left'), findsOneWidget);
      expect(state().cueIndex, 1);
      expect(find.text('Song 1 of 2 · Way Maker · G'), findsOneWidget);

      // It came back and said where it is.
      service.emitStatus(LiveSyncStatus.connected);
      service.emitFrame(session);
      service.emitFrame(position(cue: 2, seq: 1));
      await tester.pumpAndSettle();
      expect(find.text('Following Joel iPad'), findsOneWidget);
      expect(state().cueIndex, 2);
    });

    testWidgets('a song the director lacks shows Song unavailable', (
      tester,
    ) async {
      await pumpFollower(tester);
      service.emitFrame(
        LiveSessionFrame(
          directorName: 'Joel iPad',
          setlistTitle: 'Sunday',
          songs: [
            ...session.songs,
            const LiveSongSnapshot(
              itemId: 'i9',
              songId: 'gone',
              title: '',
              key: '',
              songKey: '',
              semitones: 0,
              tempo: 0,
              beats: 4,
              beatValue: 4,
              sections: [],
              missing: true,
            ),
          ],
        ),
      );
      service.emitFrame(position(song: 2, seq: 1));
      await tester.pumpAndSettle();

      expect(find.text('Not on this device'), findsOneWidget);
      // The card's own message, not the header that names the song too.
      expect(
        find.text(
          'Song unavailable\n'
          'This song is not available here. Go to the next one.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a finished set offers only Close', (tester) async {
      await pumpFollower(tester);
      service.emitFrame(session);
      service.emitFrame(position(song: 1, finished: true, seq: 1));
      await tester.pumpAndSettle();

      expect(find.text('Set complete'), findsOneWidget);
      expect(find.byKey(const ValueKey('perf_restart')), findsNothing);
      expect(find.byKey(const ValueKey('perf_done_close')), findsOneWidget);
    });

    testWidgets('lays out at 320 pt without overflow', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      service.emitStatus(LiveSyncStatus.connected);
      container = makeContainer(withSongs: false);
      container.read(liveSyncControllerProvider);
      await tester.pumpWidget(
        app(container, const LivePerformancePage(follow: true)),
      );
      service.emitFrame(session);
      service.emitFrame(position(seq: 1));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_look_around')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('the director', () {
    late ProviderContainer container;

    Future<void> pumpDirector(WidgetTester tester) async {
      phone(tester);
      service = FakeLiveSyncService(
        status: LiveSyncStatus.connected,
        mode: LiveSyncMode.director,
      );
      container = makeContainer();
      container.read(liveSyncControllerProvider);
      await tester.pumpWidget(
        app(container, const LivePerformancePage(setlistId: 'set')),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('publishes the set, its place and what comes next', (
      tester,
    ) async {
      await pumpDirector(tester);

      final sent = service.published.whereType<LiveSessionFrame>().single;
      expect(sent.setlistTitle, 'Sunday');
      expect(sent.directorName, 'Test iPad');
      expect(sent.songs.map((s) => s.title), ['Way Maker', 'Amazing Grace']);
      // The setlist key travels as a shift; private notes stay home.
      expect(sent.songs.first.key, 'G');
      expect(sent.songs.first.semitones, 3);
      expect(sent.songs.first.sections.first['rehearsalNotes'], isNull);
      expect(service.positions.last.cueIndex, 0);
      expect(
        service.published.whereType<LiveCueFrame>().last,
        const LiveCueFrame('Chorus'),
      );

      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      expect(service.positions.last.cueIndex, 1);
      expect(service.positions.last.progress, 0);
      expect(
        service.published.whereType<LiveCueFrame>().last,
        const LiveCueFrame('Bridge'),
      );

      // Section 3 is the last of the song: next is the next song's title.
      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      expect(
        service.published.whereType<LiveCueFrame>().last,
        const LiveCueFrame('Amazing Grace'),
      );
      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      expect(service.positions.last.songIndex, 1);
      expect(service.positions.last.cueIndex, 0);

      final seqs = [for (final p in service.positions) p.seq];
      expect([...seqs]..sort(), seqs);
      expect(seqs.toSet(), hasLength(seqs.length));
    });

    testWidgets('play, pause and speed reach the followers', (tester) async {
      await pumpDirector(tester);

      await tester.tap(find.byKey(const ValueKey('perf_play')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(service.positions.last.scrolling, isTrue);

      await tester.tap(find.byKey(const ValueKey('perf_speed_up')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(service.positions.last.speed, 1.1);

      // While scrolling it repeats its place, with how far through it is.
      final before = service.positions.length;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 100));
      expect(service.positions.length, greaterThan(before));
      expect(service.positions.last.progress, greaterThan(0));
      expect(service.positions.last.progress, lessThanOrEqualTo(1));

      await tester.tap(find.byKey(const ValueKey('perf_play')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(service.positions.last.scrolling, isFalse);
      // Stopped: no more heartbeats.
      final settled = service.positions.length;
      await tester.pump(const Duration(seconds: 5));
      expect(service.positions.length, settled);
    });

    testWidgets('finishing the set tells the followers', (tester) async {
      await pumpDirector(tester);
      container
          .read(performanceControllerProvider.notifier)
          .jumpToCue(0, songIndex: 1);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      expect(service.positions.last.finished, isTrue);
      expect(service.positions.last.scrolling, isFalse);
    });

    testWidgets('closing the page keeps the performance for the Live tab', (
      tester,
    ) async {
      await pumpDirector(tester);
      expect(container.read(liveSyncControllerProvider).performing, isNotNull);
      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      // Still there, at the same place.
      expect(container.read(performanceControllerProvider).cueIndex, 1);
      expect(
        container.read(liveSyncControllerProvider).performing?.title,
        'Sunday',
      );

      // Ending the session releases it.
      await container.read(liveSyncControllerProvider.notifier).disconnect();
      expect(container.read(liveSyncControllerProvider).performing, isNull);
      // Releasing it leaves a zero-length Riverpod timer.
      await tester.pumpAndSettle();
    });

    testWidgets('joining another session forgets the performed set', (
      tester,
    ) async {
      await pumpDirector(tester);
      await tester.pumpWidget(const SizedBox());
      final sync = container.read(liveSyncControllerProvider.notifier);

      await sync.joinAddress(
        const LiveJoinAddress(host: '192.168.1.9', port: 47320),
      );
      await tester.pumpAndSettle();
      expect(container.read(liveSyncControllerProvider).performing, isNull);
      // The released controller is disposed on a zero-length timer.
      await tester.pump(const Duration(milliseconds: 1));

      // Hosting again: no card, and nothing of the old set goes out.
      final sent = service.published.length;
      sync.setSyncMode(LiveSyncMode.director);
      service.emitStatus(LiveSyncStatus.connected);
      await tester.pumpAndSettle();
      expect(container.read(liveSyncControllerProvider).performing, isNull);
      expect(service.published.length, sent);
    });

    testWidgets('a re-hosted session hears the next cue again', (tester) async {
      await pumpDirector(tester);
      final before = service.published.whereType<LiveCueFrame>().length;

      service.emitStatus(LiveSyncStatus.disconnected);
      await tester.pump();
      service.emitStatus(LiveSyncStatus.connected);
      await tester.pump();

      expect(
        service.published.whereType<LiveCueFrame>().length,
        greaterThan(before),
      );
    });

    testWidgets('does not publish when this device is not hosting', (
      tester,
    ) async {
      phone(tester);
      container = makeContainer();
      await tester.pumpWidget(
        app(container, const LivePerformancePage(setlistId: 'set')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      expect(service.published, isEmpty);
      expect(container.read(liveSyncControllerProvider).performing, isNull);
    });
  });

  group('where the director\'s chart comes to rest', () {
    late ProviderContainer container;

    final chartFinder = find.byKey(const ValueKey('performance_chart_scroll'));

    Future<void> pumpDirector(
      WidgetTester tester, {
      bool hosting = true,
    }) async {
      phone(tester);
      service = FakeLiveSyncService(
        status: hosting
            ? LiveSyncStatus.connected
            : LiveSyncStatus.disconnected,
        mode: LiveSyncMode.director,
      );
      container = makeContainer();
      container.read(liveSyncControllerProvider);
      await tester.pumpWidget(
        app(container, const LivePerformancePage(setlistId: 'set')),
      );
      await tester.pumpAndSettle();
    }

    /// Of the positions sent since [from], those that say where the chart is.
    List<LivePositionFrame> atRest(WidgetTester tester, int from) {
      final place = placeOnScreen(tester);
      return [
        for (final p in service.positions.skip(from))
          if (p.cueIndex == place.$1 && (p.progress - place.$2).abs() < 0.001)
            p,
      ];
    }

    void expectSentOnce(WidgetTester tester, int from) {
      expect(atRest(tester, from), hasLength(1));
      expect(service.positions.last, atRest(tester, from).single);
      expect(service.positions.last.scrolling, isFalse);
    }

    testWidgets('a drag inside a section is sent once', (tester) async {
      await pumpDirector(tester);
      final sent = service.positions.length;

      await tester.drag(chartFinder, const Offset(0, -100));
      await tester.pumpAndSettle();

      expect(placeOnScreen(tester).$1, 0);
      expect(placeOnScreen(tester).$2, greaterThan(0.05));
      expect(service.positions.length, sent + 1);
      expectSentOnce(tester, sent);
    });

    testWidgets('a fling inside a section is sent once, when it rests', (
      tester,
    ) async {
      await pumpDirector(tester);
      final sent = service.positions.length;

      await tester.fling(chartFinder, const Offset(0, -50), 600);
      final released = chartPosition(tester).pixels;
      expect(service.positions.length, sent);
      await tester.pumpAndSettle();

      expect(chartPosition(tester).pixels, greaterThan(released + 20));
      expect(placeOnScreen(tester).$1, 0);
      expect(service.positions.length, sent + 1);
      expectSentOnce(tester, sent);
    });

    testWidgets('a fling into another section is sent once', (tester) async {
      await pumpDirector(tester);
      final sent = service.positions.length;

      await tester.fling(chartFinder, const Offset(0, -150), 1800);
      await tester.pumpAndSettle();

      expect(placeOnScreen(tester).$1, greaterThan(0));
      expect(service.positions.length, sent + 1);
      expectSentOnce(tester, sent);
    });

    testWidgets('a drag that ends in another section', (tester) async {
      await pumpDirector(tester);
      final sent = service.positions.length;

      final finger = await tester.startGesture(tester.getCenter(chartFinder));
      for (var i = 0; i < 30; i++) {
        await finger.moveBy(const Offset(0, -20));
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 1));
      await finger.up();
      await tester.pumpAndSettle();

      expect(placeOnScreen(tester).$1, greaterThan(0));
      expectSentOnce(tester, sent);
    });

    testWidgets('a drag back to the exact start sends nothing', (tester) async {
      await pumpDirector(tester);
      final sent = service.positions.length;

      final finger = await tester.startGesture(tester.getCenter(chartFinder));
      await finger.moveBy(const Offset(0, -100));
      await tester.pump();
      await finger.moveBy(const Offset(0, 150));
      await tester.pump(const Duration(seconds: 1));
      await finger.up();
      await tester.pumpAndSettle();

      expect(chartPosition(tester).pixels, 0);
      expect(service.positions.length, sent);
    });

    testWidgets('Next during a fling wins', (tester) async {
      await pumpDirector(tester);
      await tester.fling(chartFinder, const Offset(0, -50), 600);
      await tester.pump(const Duration(milliseconds: 30));
      final sent = service.positions.length;

      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();

      expect(container.read(performanceControllerProvider).cueIndex, 1);
      expect(service.positions.length, sent + 1);
      expect(service.positions.last.cueIndex, 1);
      expect(service.positions.last.progress, 0);
    });

    testWidgets('a resize with the finger down leaves the drag alone', (
      tester,
    ) async {
      await pumpDirector(tester);
      final finger = await tester.startGesture(tester.getCenter(chartFinder));
      await finger.moveBy(const Offset(0, -100));
      await tester.pump();
      final sent = service.positions.length;

      await resizeTo(tester, 360, 700);
      expect(service.positions.length, sent);
      final before = chartPosition(tester).pixels;
      await finger.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(seconds: 1));
      expect(chartPosition(tester).pixels, closeTo(before + 60, 1));
      await finger.up();
      await tester.pumpAndSettle();

      expectSentOnce(tester, sent);
    });

    testWidgets('nothing is sent when this device is not hosting', (
      tester,
    ) async {
      await pumpDirector(tester, hosting: false);
      await tester.drag(chartFinder, const Offset(0, -100));
      await tester.pumpAndSettle();
      await tester.fling(chartFinder, const Offset(0, -100), 1000);
      await tester.pumpAndSettle();
      expect(service.published, isEmpty);
    });
  });

  group('a follower\'s chart and resizes', () {
    late ProviderContainer container;

    final chartFinder = find.byKey(const ValueKey('performance_chart_scroll'));

    final long = Song(
      id: 'a',
      title: 'Long lines',
      artist: 'Artist',
      key: 'E',
      tempo: 120,
      sections: [
        for (var i = 0; i < 3; i++)
          SongSection(
            id: 'long-$i',
            name: 'Part $i',
            orderIndex: i,
            lyrics: wrappingLyrics('Part $i', 6),
          ),
      ],
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final longSession = sessionFrameOf(
      PerformancePlan.fromSong(long),
      'Joel iPad',
    );

    Future<void> pumpFollower(
      WidgetTester tester, {
      required double progress,
      bool scrolling = false,
    }) async {
      phone(tester);
      service.emitStatus(LiveSyncStatus.connected);
      container = makeContainer(withSongs: false);
      container.read(liveSyncControllerProvider);
      await tester.pumpWidget(
        app(container, const LivePerformancePage(follow: true)),
      );
      service.emitFrame(longSession);
      service.emitFrame(
        position(cue: 1, progress: progress, scrolling: scrolling, seq: 1),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    PerformanceState state() => container.read(followerControllerProvider);

    void expectPlace(WidgetTester tester, (int, double) place) {
      final now = placeOnScreen(tester);
      expect(now.$1, place.$1, reason: 'section');
      expect(now.$2, closeTo(place.$2, 0.002), reason: 'place in it');
    }

    testWidgets('following: kept, and the next position moves nothing', (
      tester,
    ) async {
      await pumpFollower(tester, progress: 0.5);
      final place = placeOnScreen(tester);
      expect(place.$1, 1);
      expect(place.$2, closeTo(0.5, 0.02));
      final height = sectionHeight(tester, 0);

      await resizeTo(tester, 800, 500);
      expect(sectionHeight(tester, 0), lessThan(height));
      expectPlace(tester, place);
      expect(state().following, isTrue);

      final offset = chartPosition(tester).pixels;
      service.emitFrame(position(cue: 1, progress: 0.5, seq: 2));
      await tester.pumpAndSettle();
      expect(chartPosition(tester).pixels, offset);
      expect(service.published, isEmpty);
    });

    testWidgets('following a scrolling director: it goes on', (tester) async {
      await pumpFollower(tester, progress: 0.2, scrolling: true);
      final place = placeOnScreen(tester);

      await resizeTo(tester, 800, 500);
      expectPlace(tester, place);
      expect(state().isScrolling, isTrue);
      final offset = chartPosition(tester).pixels;
      await tester.pump(const Duration(seconds: 1));
      expect(chartPosition(tester).pixels, greaterThan(offset));

      service.emitFrame(position(cue: 1, progress: 0.4, seq: 2));
      await tester.pumpAndSettle();
    });

    testWidgets('a drag moves all the way although the bar appears', (
      tester,
    ) async {
      await pumpFollower(tester, progress: 0.2);
      final start = chartPosition(tester).pixels;
      final height = tester.getSize(chartFinder).height;

      final finger = await tester.startGesture(tester.getCenter(chartFinder));
      for (var i = 0; i < 20; i++) {
        await finger.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.getSize(chartFinder).height, lessThan(height));
      expect(chartPosition(tester).pixels - start, greaterThanOrEqualTo(180));
      await tester.pump(const Duration(seconds: 1));
      await finger.up();
      await tester.pumpAndSettle();
      expect(state().following, isFalse);
      expect(chartPosition(tester).pixels - start, greaterThanOrEqualTo(180));
      expect(service.published, isEmpty);
    });

    testWidgets('looking around: its own place is kept', (tester) async {
      await pumpFollower(tester, progress: 0.2);
      await tester.drag(chartFinder, const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(state().following, isFalse);
      final place = placeOnScreen(tester);
      expect(place.$2, greaterThan(0.1), reason: 'mid-section');

      await resizeTo(tester, 800, 500);
      await tester.pumpAndSettle();
      expectPlace(tester, place);
      expect(state().cueIndex, place.$1);
    });
  });

  group('the Live tab', () {
    late GoRouter router;

    Future<ProviderContainer> pumpLive(
      WidgetTester tester, {
      required LiveSyncMode mode,
      bool withSongs = false,
      InMemorySongRepository? songs,
      InMemorySetlistRepository? setlists,
    }) async {
      phone(tester);
      service = FakeLiveSyncService(
        status: LiveSyncStatus.connected,
        mode: mode,
      );
      final container = makeContainer(
        withSongs: withSongs,
        songs: songs,
        setlists: setlists,
      );
      container.read(liveSyncControllerProvider);
      router = GoRouter(
        // As in the app: the tab inside a shell, the performances outside it.
        routes: [
          ShellRoute(
            builder: (_, _, child) => child,
            routes: [
              GoRoute(path: '/', builder: (_, _) => const LiveSessionPage()),
            ],
          ),
          GoRoute(
            path: AppRoutes.liveFollow,
            builder: (_, _) => const LivePerformancePage(follow: true),
          ),
          GoRoute(
            path: AppRoutes.livePerform,
            builder: (_, state) => LivePerformancePage(
              setlistId: state.uri.queryParameters['setlist'],
              songId: state.uri.queryParameters['song'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('a follower\'s view opens by itself and can be reopened', (
      tester,
    ) async {
      await pumpLive(tester, mode: LiveSyncMode.follower);
      expect(find.byKey(const ValueKey('perf_follow_pill')), findsNothing);

      service.emitFrame(session);
      service.emitFrame(position(seq: 1));
      await tester.pumpAndSettle();
      expect(find.text('Following Joel iPad'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('perf_close')));
      await tester.pumpAndSettle();
      // Back on the Live tab, still in the session.
      expect(find.byKey(const ValueKey('live_now_following')), findsOneWidget);
      expect(find.text('Way Maker'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('live_now_following_open')));
      await tester.pumpAndSettle();
      expect(find.text('Following Joel iPad'), findsOneWidget);
    });

    testWidgets('a director sees what it performs and can go back to it', (
      tester,
    ) async {
      final container = await pumpLive(
        tester,
        mode: LiveSyncMode.director,
        withSongs: true,
      );
      expect(find.byKey(const ValueKey('live_now_performing')), findsNothing);

      router.push(AppRoutes.performSetlist('set'));
      await tester.pumpAndSettle();
      expect(
        container.read(liveSyncControllerProvider).performing?.title,
        'Sunday',
      );
      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_end_confirm')));
      await tester.pumpAndSettle();

      expect(find.text('Now performing: Sunday'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('live_now_performing_open')));
      await tester.pumpAndSettle();
      expect(find.text('Song 1 of 2 · Way Maker · G'), findsOneWidget);
      // Back where it was: not restarted.
      expect(container.read(performanceControllerProvider).cueIndex, 1);
      expect(service.positions.last.cueIndex, 1);
    });

    testWidgets('does not open over a performance of the follower\'s own', (
      tester,
    ) async {
      final container = await pumpLive(
        tester,
        mode: LiveSyncMode.follower,
        withSongs: true,
      );
      router.push(AppRoutes.performSetlist('set'));
      await tester.pumpAndSettle();
      container.read(performanceControllerProvider.notifier).nextCue();
      final own = container.read(performanceControllerProvider).plan;

      service.emitFrame(session);
      service.emitFrame(position(cue: 2, seq: 1));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('perf_follow_pill')), findsNothing);
      final after = container.read(performanceControllerProvider);
      expect(after.remote, isFalse);
      expect(identical(after.plan, own), isTrue);
      expect(after.cueIndex, 1);

      // Back on the Live tab the session is there to open, and opening it
      // leaves the own set alone.
      await tester.tap(find.byKey(const ValueKey('perf_close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_end_confirm')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('live_now_following_open')));
      await tester.pumpAndSettle();
      expect(find.text('Following Joel iPad'), findsOneWidget);
      expect(container.read(followerControllerProvider).cueIndex, 2);
      expect(container.read(performanceControllerProvider).remote, isFalse);
    });

    testWidgets('a finished set does not carry over to the next one', (
      tester,
    ) async {
      final container = await pumpLive(
        tester,
        mode: LiveSyncMode.director,
        withSongs: true,
      );
      router.push(AppRoutes.performSetlist('set'));
      await tester.pumpAndSettle();
      container
          .read(performanceControllerProvider.notifier)
          .jumpToCue(0, songIndex: 1);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_next')));
      await tester.pumpAndSettle();
      expect(find.text('Set complete'), findsOneWidget);
      expect(service.positions.last.finished, isTrue);

      // Back out with the system gesture, then start another set.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(container.read(liveSyncControllerProvider).performing, isNull);

      router.push(AppRoutes.performSetlist('set2'));
      await tester.pumpAndSettle();
      expect(find.text('Set complete'), findsNothing);
      expect(find.text('Song 1 of 1 · Amazing Grace · G'), findsOneWidget);
      final state = container.read(performanceControllerProvider);
      expect((state.songIndex, state.cueIndex, state.finished), (0, 0, false));
      expect(service.positions.last.finished, isFalse);
      expect(service.positions.last.songIndex, 0);
    });

    Future<void> endPerformance(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('perf_close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_end_confirm')));
      await tester.pumpAndSettle();
    }

    Future<void> tapStart(WidgetTester tester) async {
      final row = find.byKey(const ValueKey('live_start_setlist_set'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    testWidgets('Start after End begins the set from the beginning', (
      tester,
    ) async {
      final container = await pumpLive(
        tester,
        mode: LiveSyncMode.director,
        withSongs: true,
      );
      PerformanceState state() => container.read(performanceControllerProvider);

      await tapStart(tester);
      container.read(performanceControllerProvider.notifier)
        ..jumpToCue(2)
        ..toggleScroll();
      await tester.pump(const Duration(milliseconds: 100));
      expect(service.positions.last.scrolling, isTrue);
      await endPerformance(tester);

      await tapStart(tester);
      expect(
        (state().songIndex, state().cueIndex, state().finished),
        (0, 0, false),
      );
      expect(state().isScrolling, isFalse);
      final sent = service.positions.last;
      expect(
        (sent.songIndex, sent.cueIndex, sent.scrolling, sent.finished),
        (0, 0, false, false),
      );

      // Reordered while ended: the top is the new first song, not the old one.
      container.read(performanceControllerProvider.notifier).jumpToCue(1);
      await tester.pumpAndSettle();
      await endPerformance(tester);
      await container
          .read(setlistsProvider.notifier)
          .createSetlist(
            setlist.copyWith(
              items: [
                setlist.items[0].copyWith(orderIndex: 1),
                setlist.items[1].copyWith(orderIndex: 0),
              ],
            ),
          );
      await tester.pumpAndSettle();

      await tapStart(tester);
      expect((state().songIndex, state().cueIndex), (0, 0));
      expect(state().currentSong!.itemId, 'i2');
      expect(service.positions.last.songIndex, 0);
      expect(service.positions.last.cueIndex, 0);
    });

    testWidgets('a plan refresh during a performance keeps the place', (
      tester,
    ) async {
      final container = await pumpLive(
        tester,
        mode: LiveSyncMode.director,
        withSongs: true,
      );
      PerformanceState state() => container.read(performanceControllerProvider);
      await tapStart(tester);
      container.read(performanceControllerProvider.notifier).jumpToCue(2);
      await tester.pumpAndSettle();

      // The song is edited, then the set transposes and reorders it.
      await container
          .read(songRepositoryProvider)
          .saveSong(wayMaker.copyWith(title: 'Way Maker (edit)'));
      container.invalidate(repertoireProvider);
      await tester.pumpAndSettle();
      expect(state().currentSong!.title, 'Way Maker (edit)');
      expect((state().songIndex, state().cueIndex), (0, 2));

      await container
          .read(setlistsProvider.notifier)
          .createSetlist(
            setlist.copyWith(
              items: [
                setlist.items[0].copyWith(orderIndex: 1, keyOverride: 'A'),
                setlist.items[1].copyWith(orderIndex: 0),
              ],
            ),
          );
      await tester.pumpAndSettle();
      expect(state().currentSong!.key, 'A');
      expect((state().songIndex, state().cueIndex), (1, 2));
      expect(service.positions.last.songIndex, 1);
      expect(service.positions.last.cueIndex, 2);
    });

    testWidgets('closing a page over the Live tab keeps the screen awake', (
      tester,
    ) async {
      final container = await pumpLive(
        tester,
        mode: LiveSyncMode.director,
        withSongs: true,
      );
      final lock = container.read(screenWakeLockProvider) as FakeScreenWakeLock;
      expect(lock.held, isTrue);
      router.push(AppRoutes.performSetlist('set'));
      await tester.pumpAndSettle();

      // Off and on again with both pages mounted.
      final preferences = container.read(stagePreferencesProvider.notifier);
      await preferences.setKeepScreenAwake(false);
      await tester.pumpAndSettle();
      expect(lock.held, isFalse);
      await preferences.setKeepScreenAwake(true);
      await tester.pumpAndSettle();
      expect(lock.held, isTrue);

      await endPerformance(tester);
      expect(find.byType(LivePerformancePage), findsNothing);
      expect(lock.held, isTrue);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(lock.held, isFalse);
    });

    group('with the performance page closed', () {
      late ProviderContainer container;

      Iterable<LiveSessionFrame> sessions() =>
          service.published.whereType<LiveSessionFrame>();

      Future<void> performAndClose(
        WidgetTester tester, {
        String? route,
        InMemorySongRepository? songs,
        InMemorySetlistRepository? setlists,
      }) async {
        container = await pumpLive(
          tester,
          mode: LiveSyncMode.director,
          withSongs: true,
          songs: songs,
          setlists: setlists,
        );
        router.push(route ?? AppRoutes.performSetlist('set'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('perf_next')));
        await tester.pumpAndSettle();
        await endPerformance(tester);
        expect(find.byType(LivePerformancePage), findsNothing);
      }

      // `read` only: a listener here would keep the controller awake by
      // itself and hide the bug.
      PerformanceState state() => container.read(performanceControllerProvider);

      ({String title, String route})? performing() =>
          container.read(liveSyncControllerProvider).performing;

      testWidgets('editing a song sends the set again', (tester) async {
        await performAndClose(tester);
        final before = sessions().length;

        await container
            .read(repertoireProvider.notifier)
            .updateSong(wayMaker.copyWith(title: 'Way Maker (edit)'));
        await tester.pumpAndSettle();

        expect(sessions().length, before + 1);
        expect(sessions().last.songs.first.title, 'Way Maker (edit)');
        expect((state().songIndex, state().cueIndex), (0, 1));
      });

      testWidgets('editing the setlist keeps the place', (tester) async {
        await performAndClose(tester);
        final before = sessions().length;

        await container
            .read(setlistsProvider.notifier)
            .updateSetlist(
              setlist.copyWith(
                items: [
                  setlist.items[0].copyWith(orderIndex: 1),
                  setlist.items[1].copyWith(orderIndex: 0),
                ],
              ),
            );
        await tester.pumpAndSettle();

        expect(sessions().length, before + 1);
        expect((state().songIndex, state().cueIndex), (1, 1));
        expect(service.positions.last.songIndex, 1);
        expect(service.positions.last.cueIndex, 1);

        // The performed song leaves the set: the followers hear where it is.
        await container
            .read(setlistsProvider.notifier)
            .updateSetlist(setlist.copyWith(items: [setlist.items[1]]));
        await tester.pumpAndSettle();

        expect(sessions().length, before + 2);
        expect(service.positions.last.songIndex, 0);
        expect(service.positions.last.cueIndex, 0);
      });

      testWidgets('renaming the setlist renames the card', (tester) async {
        await performAndClose(tester);
        final before = sessions().length;

        await container
            .read(setlistsProvider.notifier)
            .updateSetlist(setlist.copyWith(title: 'Morning'));
        await tester.pumpAndSettle();

        expect(sessions().length, before + 1);
        expect(performing()?.title, 'Morning');
        expect(find.text('Now performing: Morning'), findsOneWidget);
      });

      testWidgets('deleting the setlist removes the card', (tester) async {
        await performAndClose(tester);
        final sent = service.published.length;

        await container.read(setlistsProvider.notifier).deleteSetlist('set');
        await tester.pumpAndSettle();

        expect(performing(), isNull);
        expect(find.byKey(const ValueKey('live_now_performing')), findsNothing);
        expect(service.published.length, sent);
      });

      testWidgets('switching sets: the old one no longer sends', (
        tester,
      ) async {
        await performAndClose(tester);
        router.push(AppRoutes.performSetlist('set2'));
        await tester.pumpAndSettle();
        await endPerformance(tester);
        final sent = service.published.length;

        await container
            .read(setlistsProvider.notifier)
            .updateSetlist(setlist.copyWith(title: 'Morning'));
        await tester.pumpAndSettle();

        expect(service.published.length, sent);
        expect(performing()?.title, 'Evening');
      });

      testWidgets('a failed read keeps the performance', (tester) async {
        final songs = FailingSongRepository([wayMaker, grace]);
        final setlists = FailingSetlistRepository([setlist, setlist2]);
        await performAndClose(tester, songs: songs, setlists: setlists);

        songs.failReads = true;
        container.invalidate(repertoireProvider);
        await tester.pumpAndSettle();
        expect(performing()?.title, 'Sunday');

        setlists.failReads = true;
        container.invalidate(setlistsProvider);
        await tester.pumpAndSettle();
        expect(performing()?.title, 'Sunday');
        expect(find.text('Now performing: Sunday'), findsOneWidget);
      });

      for (final fails in [false, true]) {
        testWidgets(
          fails
              ? 'a slow delete that fails keeps the performed song'
              : 'deleting the performed song removes the card, even slowly',
          (tester) async {
            final songs = FailingSongRepository([wayMaker, grace])
              ..deleteDelay = const Duration(seconds: 1)
              ..failDelete = fails;
            await performAndClose(
              tester,
              route: AppRoutes.performSong('a'),
              songs: songs,
            );
            expect(performing()?.title, 'Way Maker');

            final deleted = container
                .read(repertoireProvider.notifier)
                .deleteSong('a');
            await tester.pump();
            await tester.pump(const Duration(seconds: 2));
            expect(await deleted, fails ? isNotNull : isNull);
            await tester.pumpAndSettle();

            expect(performing()?.title, fails ? 'Way Maker' : null);
            expect(
              find.byKey(const ValueKey('live_now_performing')),
              fails ? findsOneWidget : findsNothing,
            );
          },
        );
      }

      testWidgets('after hosting ends the set starts from the top', (
        tester,
      ) async {
        await performAndClose(tester);
        await container.read(liveSyncControllerProvider.notifier).disconnect();
        await tester.pumpAndSettle();

        container
            .read(liveSyncControllerProvider.notifier)
            .setSyncMode(LiveSyncMode.director);
        service.emitStatus(LiveSyncStatus.connected);
        await tester.pumpAndSettle();
        router.push(AppRoutes.performSetlist('set'));
        await tester.pumpAndSettle();

        expect((state().songIndex, state().cueIndex), (0, 0));
        expect(service.positions.last.cueIndex, 0);
      });
    });

    testWidgets('does not open over a dialog', (tester) async {
      await pumpLive(tester, mode: LiveSyncMode.follower);
      await tester.tap(find.byKey(const ValueKey('live_end_button')));
      await tester.pumpAndSettle();

      service.emitFrame(session);
      service.emitFrame(position(seq: 1));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('perf_follow_pill')), findsNothing);
      expect(find.byKey(const ValueKey('live_end_confirm')), findsOneWidget);
    });

    testWidgets('names an untitled missing song on stage', (tester) async {
      await pumpLive(tester, mode: LiveSyncMode.follower);
      service.emitFrame(
        const LiveSessionFrame(
          directorName: 'Joel iPad',
          setlistTitle: 'Sunday',
          songs: [
            LiveSongSnapshot(
              itemId: 'i9',
              songId: 'gone',
              title: '',
              key: '',
              songKey: '',
              semitones: 0,
              tempo: 0,
              beats: 4,
              beatValue: 4,
              sections: [],
              missing: true,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_close')));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('live_now_following')),
          matching: find.text('Song unavailable'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a director on another version asks for an update', (
      tester,
    ) async {
      await pumpLive(tester, mode: LiveSyncMode.follower);
      service.emitFrame(const LiveUnsupportedFrame());
      await tester.pumpAndSettle();
      expect(find.text('Update Battuta'), findsOneWidget);
      expect(find.byKey(const ValueKey('perf_follow_pill')), findsNothing);
    });
  });

  group('every Start button begins an ended set from the top', () {
    final service1 = ServiceEvent(
      id: 'e1',
      title: 'Sunday',
      dateTime: DateTime(2026, 11, 15, 10),
      setlistId: 'set',
    );

    Future<void> restartsFrom(
      WidgetTester tester,
      Widget page,
      Finder start,
    ) async {
      phone(tester);
      service = FakeLiveSyncService(
        status: LiveSyncStatus.connected,
        mode: LiveSyncMode.director,
      );
      final container = makeContainer(
        extra: [
          ...signedInOverrides(
            FakeOrganizationRepository(),
            fixedSetlists: false,
          ),
          allServiceEventsProvider.overrideWithValue([service1]),
        ],
      );
      container.read(liveSyncControllerProvider);
      final router = GoRouter(
        routes: [
          ShellRoute(
            builder: (_, _, child) => child,
            routes: [GoRoute(path: '/', builder: (_, _) => page)],
          ),
          GoRoute(
            path: AppRoutes.livePerform,
            builder: (_, state) => LivePerformancePage(
              setlistId: state.uri.queryParameters['setlist'],
              songId: state.uri.queryParameters['song'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> tapStart() async {
        await tester.ensureVisible(start);
        await tester.tap(start);
        await tester.pumpAndSettle();
      }

      await tapStart();
      container.read(performanceControllerProvider.notifier).jumpToCue(2);
      await tester.pumpAndSettle();
      expect(service.positions.last.cueIndex, 2);
      await tester.tap(find.byKey(const ValueKey('perf_close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('perf_end_confirm')));
      await tester.pumpAndSettle();

      await tapStart();
      final state = container.read(performanceControllerProvider);
      expect(
        (state.songIndex, state.cueIndex, state.finished, state.isScrolling),
        (0, 0, false, false),
      );
      final sent = service.positions.last;
      expect(
        (sent.songIndex, sent.cueIndex, sent.finished, sent.scrolling),
        (0, 0, false, false),
      );
    }

    testWidgets('Setlist detail', (tester) async {
      await restartsFrom(
        tester,
        const SetlistDetailPage(setlistId: 'set'),
        find.byKey(const ValueKey('setlist_start_live')),
      );
    });

    testWidgets('Song detail', (tester) async {
      await restartsFrom(
        tester,
        const SongDetailPage(songId: 'a'),
        find.byKey(const ValueKey('song_go_live')),
      );
    });

    testWidgets('an upcoming service on the Start card', (tester) async {
      await restartsFrom(
        tester,
        const Scaffold(
          body: SingleChildScrollView(child: PerformanceStartCard()),
        ),
        find.byKey(const ValueKey('live_start_service_e1')),
      );
    });

    testWidgets('Service event card', (tester) async {
      await restartsFrom(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: ServiceEventCard(
              event: service1,
              isNext: true,
              canEdit: false,
            ),
          ),
        ),
        find.byKey(const ValueKey('go_live_btn_e1')),
      );
    });
  });

  group('switching the director\'s set', () {
    late ProviderContainer container;
    late PerformanceController controller;

    PerformanceState state() => container.read(performanceControllerProvider);

    final evening = PerformancePlan.fromSetlist(setlist2, {'b': grace});

    setUp(() {
      service = FakeLiveSyncService(
        status: LiveSyncStatus.connected,
        mode: LiveSyncMode.director,
      );
      container = makeContainer();
      container.listen(performanceControllerProvider, (_, _) {});
      controller = container.read(performanceControllerProvider.notifier);
      controller.setPlan(directorPlan);
    });

    test('publishes its position and next cue at the same indices', () {
      final before = service.published.length;

      controller.setPlan(evening);

      final sent = service.published.sublist(before);
      expect(sent.whereType<LiveSessionFrame>(), hasLength(1));
      final at = sent.whereType<LivePositionFrame>().single;
      expect((at.songIndex, at.cueIndex), (0, 0));
      expect(sent.whereType<LiveCueFrame>().single, const LiveCueFrame(''));
    });

    test('nothing of a finished set carries over', () {
      controller
        ..setAtEnd(true)
        ..jumpToCue(0, songIndex: 1)
        ..setAtEnd(true)
        ..nextCue();
      expect((state().finished, state().atEnd), (true, true));

      controller.setPlan(evening);

      expect((state().songIndex, state().cueIndex), (0, 0));
      expect((state().finished, state().atEnd), (false, false));
      expect(state().isScrolling, isFalse);
    });

    test('a scrolling set does not leave the next one scrolling', () {
      controller.toggleScroll();
      expect(state().isScrolling, isTrue);

      controller.setPlan(evening);

      expect(state().isScrolling, isFalse);
    });
  });

  test('positions do not rebuild the follower set, a new session does', () {
    final container = makeContainer(withSongs: false);
    final controller = container.read(followerControllerProvider.notifier);
    container.listen(followerControllerProvider, (_, _) {});

    controller.mirror(session, position(seq: 1));
    final built = container.read(followerControllerProvider).plan!;
    // Change what a rebuild would produce: only a rebuild can show it.
    session.songs.first.sections.first['name'] = 'Renamed';

    controller.mirror(session, position(cue: 1, seq: 2));
    final after = container.read(followerControllerProvider);
    expect(identical(after.plan, built), isTrue);
    expect(after.cueIndex, 1);
    expect(after.plan!.songs.first.cues.first.label, 'Verse');

    controller.mirror(
      LiveSessionFrame(
        directorName: session.directorName,
        setlistTitle: session.setlistTitle,
        songs: session.songs,
      ),
      position(cue: 1, seq: 3),
    );
    expect(
      container
          .read(followerControllerProvider)
          .plan!
          .songs
          .first
          .cues
          .first
          .label,
      'Renamed',
    );
  });

  test(
    'leaving the session forgets the director, a dropped link does not',
    () async {
      service = FakeLiveSyncService(status: LiveSyncStatus.connected);
      final container = makeContainer(withSongs: false);
      container.listen(liveFollowProvider, (_, _) {});
      service.emitFrame(session);
      service.emitFrame(position(cue: 1, seq: 1));
      await Future<void>.delayed(Duration.zero);
      expect(container.read(liveFollowProvider).session, isNotNull);

      service.emitStatus(LiveSyncStatus.reconnecting);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(liveFollowProvider).position?.cueIndex, 1);

      service.emitStatus(LiveSyncStatus.disconnected);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(liveFollowProvider).session, isNull);
      expect(container.read(liveFollowProvider).position, isNull);
    },
  );
}
