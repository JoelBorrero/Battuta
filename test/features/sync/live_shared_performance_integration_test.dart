import 'dart:io';

import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/services/device_preferences_storage.dart';
import 'package:battuta/features/live_session/presentation/providers/performance_controller.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/sync/data/lan_websocket_sync_service.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/models/live_join_address.dart';
import 'package:battuta/features/sync/presentation/providers/live_follow_provider.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_fakes.dart';
import '../../support/memory_storage.dart';

/// Two (and three) real services over loopback, each in its own app
/// container: what the director does on one device the followers see on the
/// others. Waits are generous and polled, never fixed.
void main() {
  Song songOf(String id, String title, List<String> sections) => Song(
    id: id,
    title: title,
    artist: 'Artist',
    key: 'E',
    tempo: 100,
    sections: [
      for (var i = 0; i < sections.length; i++)
        SongSection(
          id: '$id-$i',
          name: sections[i],
          orderIndex: i,
          lyrics: '[E]${sections[i]} line',
        ),
    ],
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );

  final wayMaker = songOf('a', 'Way Maker', ['Verse', 'Chorus', 'Bridge']);
  final grace = songOf('b', 'Amazing Grace', ['Verse']);
  final setlist = Setlist(
    id: 'set',
    title: 'Sunday',
    items: const [
      SetlistItem(id: 'i1', songId: 'a', orderIndex: 0),
      SetlistItem(id: 'i2', songId: 'b', orderIndex: 1),
    ],
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );

  Future<void> eventually(
    bool Function() condition, {
    String? reason,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final end = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(end)) {
        fail('Timed out waiting for ${reason ?? 'the condition'}.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  ProviderContainer makeContainer(
    LanWebSocketSyncService service,
    String name,
  ) {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        songRepositoryProvider.overrideWithValue(
          InMemorySongRepository(initialSongs: [wayMaker, grace]),
        ),
        setlistRepositoryProvider.overrideWithValue(
          InMemorySetlistRepository(initialSetlists: [setlist]),
        ),
        devicePreferencesStorageProvider.overrideWithValue(MemoryStorage()),
        liveSyncServiceProvider.overrideWithValue(service),
        liveSessionDiscoveryProvider.overrideWithValue(
          FakeLiveSessionDiscovery(),
        ),
        lanAddressResolverProvider.overrideWithValue(
          FakeLanAddressResolver('127.0.0.1'),
        ),
        liveDeviceNameProvider.overrideWithValue(name),
      ],
    );
    addTearDown(c.dispose);
    addTearDown(service.dispose);
    return c;
  }

  /// A follower device: joins and mirrors the director like the page does.
  Future<ProviderContainer> joinFollower(String name, int port) async {
    final c = makeContainer(LanWebSocketSyncService(deviceName: name), name);
    c.listen(followerControllerProvider, (_, _) {});
    c.listen(liveFollowProvider, (_, next) {
      final session = next.session;
      if (session != null) {
        c
            .read(followerControllerProvider.notifier)
            .mirror(session, next.position);
      }
    });
    final joined = await c
        .read(liveSyncControllerProvider.notifier)
        .joinAddress(LiveJoinAddress(host: '127.0.0.1', port: port));
    expect(joined, isTrue);
    return c;
  }

  test(
    'followers perform in step with the director, and a late joiner catches up',
    () async {
      final director = makeContainer(
        LanWebSocketSyncService(deviceName: 'Director'),
        'Director',
      );
      director.listen(performanceControllerProvider, (_, _) {});
      final hosted = await director
          .read(liveSyncControllerProvider.notifier)
          .startHosting(sessionName: 'Sunday');
      expect(hosted, isTrue);
      final port = director.read(liveSyncControllerProvider).serverPort!;

      final follower = await joinFollower('Ana', port);
      PerformanceState fs() => follower.read(followerControllerProvider);
      PerformanceState ds() => director.read(performanceControllerProvider);
      final directorController = director.read(
        performanceControllerProvider.notifier,
      );

      // The director starts the set: the follower gets it without having the
      // songs in its own library (its song repository is not even asked).
      final planProvider = performancePlanProvider((
        setlistId: 'set',
        songId: null,
      ));
      director.listen(planProvider, (_, _) {});
      await eventually(
        () => director.read(planProvider).value != null,
        reason: 'the director plan',
      );
      directorController.setPlan(director.read(planProvider).value!);
      await eventually(() => fs().plan != null, reason: 'the set to arrive');
      expect(fs().plan!.title, 'Sunday');
      expect(fs().plan!.songs.map((s) => s.title), [
        'Way Maker',
        'Amazing Grace',
      ]);
      expect(fs().remote, isTrue);
      expect((fs().songIndex, fs().cueIndex), (0, 0));

      // Next, next, next: the follower lands on the same song and section.
      directorController.nextCue();
      await eventually(() => fs().cueIndex == 1, reason: 'cue 1');
      directorController.nextCue();
      directorController.nextCue();
      await eventually(
        () => fs().songIndex == 1 && fs().cueIndex == 0,
        reason: 'the next song',
      );
      expect((fs().songIndex, fs().cueIndex), (ds().songIndex, ds().cueIndex));

      // Play and speed.
      directorController.toggleScroll();
      directorController.setSpeed(1.4);
      await eventually(
        () => fs().isScrolling && fs().speed == 1.4,
        reason: 'play and speed',
      );
      directorController.toggleScroll();
      await eventually(() => !fs().isScrolling, reason: 'pause');

      // A late joiner gets the set and the latest place right away.
      directorController.prevCue();
      await eventually(() => fs().songIndex == 0, reason: 'back a song');
      final late = await joinFollower('Beto', port);
      PerformanceState ls() => late.read(followerControllerProvider);
      await eventually(
        () => ls().plan != null && ls().songIndex == 0 && ls().cueIndex == 2,
        reason: 'the late joiner to catch up',
      );
      expect(ls().plan!.songs, hasLength(2));

      // The director finishes: everyone sees the set complete.
      directorController.jumpToCue(0, songIndex: 1);
      directorController.nextCue();
      await eventually(
        () => fs().finished && ls().finished,
        reason: 'the end of the set',
      );
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test('a follower drops a position older than one it already heard', () async {
    // A bare director that sends positions out of order.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final sockets = <WebSocket>[];
    server.transform(WebSocketTransformer()).listen((s) => sockets.add(s));

    final follower = LanWebSocketSyncService(deviceName: 'Ana');
    addTearDown(follower.dispose);
    final heard = <LiveFrame>[];
    final sub = follower.frames.listen(heard.add);
    addTearDown(sub.cancel);
    await follower.connect('127.0.0.1', server.port);
    await eventually(() => sockets.isNotEmpty, reason: 'the socket');

    LivePositionFrame at(int cue, int seq) => LivePositionFrame(
      songIndex: 0,
      cueIndex: cue,
      scrolling: false,
      speed: 1,
      progress: 0,
      seq: seq,
    );
    for (final f in [at(2, 5), at(1, 3), at(2, 5), at(3, 6)]) {
      sockets.single.add(LiveFrames.encode(f));
    }
    // A frame of another version, and noise.
    sockets.single.add('{"type":"jump","sectionId":"coro"}');
    sockets.single.add('nonsense');
    sockets.single.add(LiveFrames.encode(const LiveCueFrame('end')));

    await eventually(
      () => heard.any((f) => f is LiveCueFrame),
      reason: 'the last frame',
    );
    final positions = heard.whereType<LivePositionFrame>().toList();
    expect([for (final p in positions) p.seq], [5, 6]);
    expect(heard.whereType<LiveUnsupportedFrame>(), hasLength(1));
  });

  test(
    'a follower hears the set again after the director reconnects',
    () async {
      final director = LanWebSocketSyncService(deviceName: 'Director');
      addTearDown(director.dispose);
      final port = await director.startDirectorServer(port: 0);
      director.publishSession(
        const LiveSessionFrame(
          directorName: 'Director',
          setlistTitle: 'Sunday',
          songs: [],
        ),
      );
      director.publishPosition(
        const LivePositionFrame(
          songIndex: 0,
          cueIndex: 4,
          scrolling: false,
          speed: 1,
          progress: 0,
          seq: 0,
        ),
      );

      final follower = LanWebSocketSyncService(
        deviceName: 'Ana',
        reconnectDelays: const [Duration(milliseconds: 50)],
      );
      addTearDown(follower.dispose);
      final positions = <LivePositionFrame>[];
      final sessions = <LiveSessionFrame>[];
      final sub = follower.frames.listen((f) {
        if (f is LivePositionFrame) positions.add(f);
        if (f is LiveSessionFrame) sessions.add(f);
      });
      addTearDown(sub.cancel);
      await follower.connect('127.0.0.1', port);
      await eventually(
        () => sessions.isNotEmpty && positions.isNotEmpty,
        reason: 'the catch-up',
      );
      expect(positions.single.cueIndex, 4);

      // The server restarts (the app came back from the background): what was
      // published survives, and the numbering goes on.
      await director.startDirectorServer(port: port);
      await eventually(
        () => positions.length == 2 && sessions.length == 2,
        reason: 'the catch-up after the restart',
      );
      expect(positions.last.cueIndex, 4);
      director.publishPosition(
        const LivePositionFrame(
          songIndex: 0,
          cueIndex: 5,
          scrolling: false,
          speed: 1,
          progress: 0,
          seq: 0,
        ),
      );
      await eventually(
        () => positions.length == 3,
        reason: 'the next position',
      );
      expect(positions.last.cueIndex, 5);
    },
  );
}
