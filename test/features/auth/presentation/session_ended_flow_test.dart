/// A session that ends by itself never takes the user out of what they are
/// doing: the message waits for the starting location.
library;

import 'dart:async';
import 'dart:convert';

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/app/routes/app_router.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/auth/presentation/providers/app_entry_provider.dart';
import 'package:battuta/features/live_session/presentation/pages/live_performance_page.dart';
import 'package:battuta/features/live_session/presentation/pages/live_session_page.dart';
import 'package:battuta/features/live_session/presentation/providers/performance_controller.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/presentation/pages/repertoire_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_editor_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/score/presentation/pages/score_editor_page.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/models/live_join_address.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/app_harness.dart';
import '../../../support/fake_account_session.dart';
import '../../../support/fake_auth_repository.dart';
import '../../../support/live_fakes.dart';
import '../../../support/memory_storage.dart';
import '../../../support/open_song_harness.dart' show GatedSongs;

const _welcome = 'Welcome to Battuta';
const _message = 'Your session ended. Sign in again.';

void main() {
  late FakeAccountSession session;
  late FakeLiveSyncService live;
  late AppHarness h;
  late ProviderContainer container;
  late GatedSongs songs;

  /// The app of somebody who once chose "Continue offline" and signed in.
  Future<void> start(WidgetTester tester, {bool gatedSongs = false}) async {
    session = FakeAccountSession('u-me');
    live = FakeLiveSyncService();
    h = AppHarness(
      auth: FakeAuthRepository(
        user: const AuthUser(id: 'u-me', email: 'me@example.com'),
      ),
      entryStorage: MemoryStorage({
        AppEntryStorageKeys.continueOffline: 'true',
      }),
      overrides: [
        accountSessionProvider.overrideWithValue(session),
        liveSyncServiceProvider.overrideWithValue(live),
        if (gatedSongs)
          songRepositoryProvider.overrideWith(
            (ref) => songs = GatedSongs(
              ref.watch(appDatabaseProvider),
              session: session,
            ),
          ),
      ],
    );
    addTearDown(h.dispose);
    for (final (id, account) in [('mine', 'u-me'), ('device', null)]) {
      await h.db
          .into(h.db.songs)
          .insert(
            SongsCompanion.insert(
              id: id,
              title: 'Song $id',
              artist: 'a',
              key: 'C',
              tempo: 100,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
              accountId: Value(account),
              ownerId: Value(account),
            ),
          );
    }
    tester.view.physicalSize = const Size(1024, 2048);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
  }

  GoRouter router() => container.read(appRouterProvider);

  Future<void> go(WidgetTester tester, String location) async {
    router().go(location);
    await tester.pumpAndSettle();
  }

  Future<void> push(WidgetTester tester, String location) async {
    router().push(location);
    await tester.pumpAndSettle();
  }

  Future<void> pop(WidgetTester tester) async {
    router().pop();
    await tester.pumpAndSettle();
  }

  /// What the app does when the SDK ends the session.
  Future<void> endSession(WidgetTester tester) async {
    container
        .read(accountNoticeProvider.notifier)
        .show(AccountNotice.sessionEnded);
    session.signInAs(null);
    h.auth.emit(null);
    await tester.pumpAndSettle();
  }

  Future<void> tapTab(WidgetTester tester, IconData icon) async {
    await tester.tap(
      find.descendant(
        of: find.byType(StageNavigationRail),
        matching: find.byIcon(icon),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> signIn(WidgetTester tester, String id) async {
    session.signInAs(id);
    h.auth.emit(AuthUser(id: id, email: '$id@example.com'));
    await tester.pumpAndSettle();
  }

  /// A write to the stored songs: the song [id], or all of them.
  Future<void> write(
    WidgetTester tester,
    SongsCompanion row, [
    String? id,
  ]) async {
    final update = h.db.update(h.db.songs);
    if (id != null) update.where((t) => t.id.equals(id));
    await update.write(row);
    await tester.pumpAndSettle();
  }

  Future<void> addSong(
    WidgetTester tester,
    String id, {
    String? account,
  }) async {
    await h.db
        .into(h.db.songs)
        .insert(
          SongsCompanion.insert(
            id: id,
            title: 'Song $id',
            artist: 'a',
            key: 'C',
            tempo: 100,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            accountId: Value(account),
            ownerId: Value(account),
          ),
        );
    await tester.pumpAndSettle();
  }

  Future<SongEntry> row(String id) =>
      (h.db.select(h.db.songs)..where((t) => t.id.equals(id))).getSingle();

  const broken = SongsCompanion(sectionsJson: Value('not json'));
  const signInBody = 'If it belongs to your account, sign in to see it again.';

  void host() => live
    ..mode = LiveSyncMode.director
    ..status = LiveSyncStatus.connected;

  String? performing() =>
      container.read(liveSyncControllerProvider).performing?.route;

  void expectWaiting() {
    expect(find.text(_welcome), findsNothing);
    expect(container.read(accountNoticeProvider), AccountNotice.sessionEnded);
  }

  void expectShown() {
    expect(find.text(_welcome), findsOneWidget);
    expect(find.text(_message), findsOneWidget);
  }

  testWidgets('a start with an ended session shows the welcome screen', (
    tester,
  ) async {
    await start(tester);

    await endSession(tester);

    expectShown();
  });

  testWidgets('a new song being typed stays, can be saved, and the message '
      'follows', (tester) async {
    await start(tester);
    await push(tester, '/repertoire/new');
    await tester.enterText(find.byType(TextFormField).at(0), 'Typed title');
    await tester.enterText(find.byType(TextFormField).at(1), 'Typed artist');

    await endSession(tester);

    expectWaiting();
    expect(find.text('Typed title'), findsOneWidget);
    expect(find.text('Typed artist'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = (await h.db.select(h.db.songs).get()).singleWhere(
      (song) => song.title == 'Typed title',
    );
    expect(saved.accountId, isNull);
    // The editor closed, back at the start.
    expect(find.byType(SongEditorPage), findsNothing);
    expectShown();
  });

  for (final (name, id) in [('a device', 'device'), ('an account', 'mine')]) {
    testWidgets('the editor of $name song stays with its text', (tester) async {
      await start(tester);
      await push(tester, AppRoutes.songDetail(id));
      await push(tester, AppRoutes.songEditor(id));
      await tester.enterText(find.byType(TextFormField).at(0), 'Edited title');

      await endSession(tester);

      expectWaiting();
      expect(find.byType(SongEditorPage), findsOneWidget);
      expect(find.text('Edited title'), findsOneWidget);
    });

    testWidgets('the notation editor of $name song stays', (tester) async {
      await start(tester);
      await push(tester, AppRoutes.songDetail(id));
      await push(tester, '/repertoire/$id/notation');
      final editor = tester.state(find.byType(ScoreEditorPage));

      await endSession(tester);

      expectWaiting();
      expect(tester.state(find.byType(ScoreEditorPage)), same(editor));
    });

    testWidgets('a performance of $name song stays on stage', (tester) async {
      await start(tester);
      await push(tester, AppRoutes.performSong(id));
      expect(find.textContaining('Song $id'), findsWidgets);

      await endSession(tester);

      expectWaiting();
      expect(find.byType(LivePerformancePage), findsOneWidget);
      expect(find.textContaining('Song $id'), findsWidgets);
    });
  }

  testWidgets('a hosted Live session goes on, on the starting screen too', (
    tester,
  ) async {
    await start(tester);
    live
      ..mode = LiveSyncMode.director
      ..status = LiveSyncStatus.connected;
    await go(tester, AppRoutes.live);
    expect(container.read(liveSyncControllerProvider).isHosting, isTrue);

    await endSession(tester);

    expectWaiting();
    expect(find.byType(LiveSessionPage), findsOneWidget);

    await tapTab(tester, Icons.music_note_outlined);
    expectWaiting();
    expect(find.byType(RepertoirePage), findsOneWidget);
    expect(container.read(liveSyncControllerProvider).isHosting, isTrue);

    // Over: the next time at the start, the message shows.
    await go(tester, AppRoutes.live);
    await tester.runAsync(
      container.read(liveSyncControllerProvider.notifier).disconnect,
    );
    await tester.pumpAndSettle();
    expectWaiting();
    await go(tester, AppRoutes.initial);
    expectShown();
  });

  testWidgets('a followed Live session goes on, on the starting screen too', (
    tester,
  ) async {
    await start(tester);
    await tester.runAsync(
      () => container
          .read(liveSyncControllerProvider.notifier)
          .joinAddress(const LiveJoinAddress(host: '192.168.1.2', port: 8080)),
    );
    await push(tester, AppRoutes.liveFollow);

    await endSession(tester);

    expectWaiting();
    expect(find.byType(LivePerformancePage), findsOneWidget);
    await pop(tester);
    expectWaiting();
    expect(live.status, LiveSyncStatus.connected);
  });

  for (final (what, location, page, gone) in [
    (
      'the song page',
      AppRoutes.songDetail,
      SongDetailPage,
      find.byKey(const ValueKey('version_unavailable')),
    ),
    (
      'a performance',
      AppRoutes.performSong,
      LivePerformancePage,
      find.text('Nothing to play here'),
    ),
  ]) {
    testWidgets('$what of a song stays at a sign-out, and another account '
        'never sees it', (tester) async {
      await start(tester);
      await push(tester, location('mine'));
      final before = await row('mine');

      await endSession(tester);
      await addSong(tester, 'another');
      expect(find.byType(page), findsOneWidget);
      expect(find.textContaining('Song mine'), findsWidgets);
      expect(find.byKey(const ValueKey('song_edit')), findsNothing);

      await signIn(tester, 'u-b');
      expect(find.textContaining('Song mine'), findsNothing);
      expect(gone, findsOneWidget);

      await endSession(tester);
      expect(find.textContaining('Song mine'), findsNothing);
      expect(await row('mine'), before);
    });

    testWidgets('$what keeps a song whose row stops being readable, and shows '
        'a later good one', (tester) async {
      await start(tester);
      host();
      await go(tester, AppRoutes.live);
      await push(tester, location('mine'));

      await write(tester, broken, 'mine');
      expect(find.textContaining('Song mine'), findsWidgets);
      expect(gone, findsNothing);
      if (page == LivePerformancePage) {
        expect(performing(), location('mine'));
      }

      await write(
        tester,
        const SongsCompanion(
          sectionsJson: Value('[]'),
          title: Value('Renamed'),
        ),
        'mine',
      );
      expect(find.textContaining('Renamed'), findsWidgets);
    });

    testWidgets('$what drops the song when the first read of another account '
        'fails', (tester) async {
      await start(tester);
      host();
      await go(tester, AppRoutes.live);
      await push(tester, location('mine'));
      // A row every account sees, unreadable.
      await write(
        tester,
        broken.copyWith(accountId: const Value(null)),
        'mine',
      );
      expect(find.textContaining('Song mine'), findsWidgets);

      await signIn(tester, 'u-b');

      expect(find.textContaining('Song mine'), findsNothing);
      // It is not left on air either.
      expect(performing(), isNull);
    });

    testWidgets('$what of a claimed device song stays when the session ends', (
      tester,
    ) async {
      await start(tester);
      host();
      await go(tester, AppRoutes.live);
      await push(tester, location('device'));

      await claimLocalData(h.db, 'u-me');
      await tester.pumpAndSettle();
      await endSession(tester);
      await addSong(tester, 'another');

      expect(find.byType(page), findsOneWidget);
      expect(find.textContaining('Song device'), findsWidgets);
      if (page == LivePerformancePage) {
        expect(performing(), location('device'));
      }
    });
  }

  testWidgets('a performed song with an old id keeps its place through the '
      'rename of the first sync, for the followers too', (tester) async {
    await start(tester);
    await go(tester, AppRoutes.settings);
    await endSession(tester);
    await addSong(tester, 'song_1');
    await write(
      tester,
      SongsCompanion(
        sectionsJson: Value(
          jsonEncode([
            for (var i = 0; i < 4; i++)
              SongSection(
                id: 'sec-$i',
                name: 'Part $i',
                orderIndex: i,
              ).toJson(),
          ]),
        ),
      ),
      'song_1',
    );
    host();
    await go(tester, AppRoutes.live);
    await push(tester, AppRoutes.performSong('song_1'));
    container.read(performanceControllerProvider.notifier).jumpToCue(3);
    await tester.pumpAndSettle();

    await signIn(tester, 'u-me');
    await claimLocalData(h.db, 'u-me');
    await migrateLegacySongIds(h.db, 'u-me');
    await tester.pumpAndSettle();

    final state = container.read(performanceControllerProvider);
    expect(state.plan!.songs.single.songId, isNot('song_1'));
    expect(state.cueIndex, 3);
    final follower = ProviderContainer();
    follower.listen(followerControllerProvider, (_, _) {});
    follower
        .read(followerControllerProvider.notifier)
        .mirror(
          live.published.whereType<LiveSessionFrame>().last,
          live.positions.last,
        );
    expect(follower.read(followerControllerProvider).cueIndex, 3);
    follower.dispose();
  });

  /// Saves what was typed in the alignment sheet of 'mine', closes the sheet
  /// and holds the save.
  Future<void> closeDuringSave(WidgetTester tester) async {
    await start(tester, gatedSongs: true);
    await write(
      tester,
      SongsCompanion(
        sectionsJson: Value(
          jsonEncode([
            const SongSection(
              id: 'sec',
              name: 'Verse',
              orderIndex: 0,
              lyrics: 'old words',
            ).toJson(),
          ]),
        ),
      ),
      'mine',
    );
    await push(tester, AppRoutes.songDetail('mine'));
    await tester.tap(find.text('Align Chords'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ChordPro Text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'typed');
    songs.gate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('save_alignment_btn')));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> failSave(WidgetTester tester) async {
    songs.readFailure = const CacheFailure(message: 'disk gone');
    songs.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
    await tester.pumpAndSettle();
  }

  testWidgets('a closed sheet whose save fails after a sign-out comes back', (
    tester,
  ) async {
    await closeDuringSave(tester);

    await endSession(tester);
    await failSave(tester);

    expect(find.byKey(const ValueKey('save_alignment_btn')), findsOneWidget);
  });

  testWidgets('it does not come back over another account', (tester) async {
    await closeDuringSave(tester);

    await endSession(tester);
    await signIn(tester, 'u-b');
    await failSave(tester);

    expect(find.byKey(const ValueKey('save_alignment_btn')), findsNothing);
  });

  testWidgets('a page that did not have the song before the sign-out does not '
      'get it after', (tester) async {
    await start(tester);
    await push(tester, AppRoutes.songDetail('later'));
    await endSession(tester);

    await addSong(tester, 'later', account: 'u-me');

    expect(find.textContaining('Song later'), findsNothing);
    expect(find.byKey(const ValueKey('version_unavailable')), findsOneWidget);
  });

  testWidgets('an account song opened while signed out asks to sign in', (
    tester,
  ) async {
    await start(tester);
    await endSession(tester);
    await go(tester, AppRoutes.settings);

    await push(tester, AppRoutes.songDetail('mine'));

    expect(find.text(signInBody), findsOneWidget);
  });

  for (final hosting in [false, true]) {
    testWidgets(
      'the system Back from a song opened by a link '
      '${hosting ? 'keeps waiting during a Live session' : 'shows the message'}',
      (tester) async {
        await start(tester);
        if (hosting) {
          host();
          await go(tester, AppRoutes.live);
        }
        await go(tester, AppRoutes.songDetail('mine'));
        await endSession(tester);
        expectWaiting();

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        expect(find.byType(SongDetailPage), findsNothing);
        if (hosting) {
          expectWaiting();
          expect(find.byType(RepertoirePage), findsOneWidget);
        } else {
          expectShown();
        }
      },
    );
  }

  testWidgets('popping back to the start shows the message', (tester) async {
    await start(tester);
    await push(tester, AppRoutes.songDetail('device'));
    await endSession(tester);
    expectWaiting();

    await pop(tester);

    expectShown();
  });

  // Unlike `router.pop`, the back button and the swipe run no redirect.
  testWidgets('going back to the start by the system shows the message', (
    tester,
  ) async {
    await start(tester);
    await push(tester, AppRoutes.songDetail('device'));
    await endSession(tester);
    expectWaiting();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expectShown();
  });

  testWidgets('going to the start from a pushed page shows the message', (
    tester,
  ) async {
    await start(tester);
    await push(tester, AppRoutes.songDetail('device'));
    await endSession(tester);

    await go(tester, AppRoutes.initial);

    expectShown();
  });

  testWidgets('the tab bar keeps other tabs, and leads to the message', (
    tester,
  ) async {
    await start(tester);
    await go(tester, AppRoutes.team);

    await endSession(tester);
    expectWaiting();
    await tapTab(tester, Icons.tune);
    expectWaiting();

    await tapTab(tester, Icons.music_note_outlined);
    expectShown();
  });

  testWidgets('a dialog on the starting screen stays', (tester) async {
    await start(tester);
    showDialog<void>(
      context: tester.element(find.byType(RepertoirePage)),
      builder: (_) => const AlertDialog(content: TextField()),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'half typed');

    await endSession(tester);

    expectWaiting();
    expect(find.text('half typed'), findsOneWidget);
  });

  testWidgets('the sign-in page shows the message whenever it is opened', (
    tester,
  ) async {
    await start(tester);
    await go(tester, AppRoutes.settings);
    await endSession(tester);

    for (var i = 0; i < 2; i++) {
      await push(tester, AppRoutes.signIn);
      expect(find.text(_message), findsOneWidget);
      await pop(tester);
      expectWaiting();
    }
  });
}
