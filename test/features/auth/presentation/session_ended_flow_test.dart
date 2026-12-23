/// A session that ends by itself never takes the user out of what they are
/// doing: the message waits for the starting location.
library;

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/app/routes/app_router.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/auth/presentation/providers/app_entry_provider.dart';
import 'package:battuta/features/live_session/presentation/pages/live_performance_page.dart';
import 'package:battuta/features/live_session/presentation/pages/live_session_page.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/repertoire/presentation/pages/repertoire_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_editor_page.dart';
import 'package:battuta/features/score/presentation/pages/score_editor_page.dart';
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

const _welcome = 'Welcome to Battuta';
const _message = 'Your session ended. Sign in again.';

void main() {
  late FakeAccountSession session;
  late FakeLiveSyncService live;
  late AppHarness h;
  late ProviderContainer container;

  /// The app of somebody who once chose "Continue offline" and signed in.
  Future<void> start(WidgetTester tester) async {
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
