/// Undo of a removal and the order of writes to a setlist: the whole app, with
/// the real router, setlist pages and Drift repositories.
library;

import 'dart:async';
import 'dart:convert';

import 'package:battuta/app/routes/app_router.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/presentation/pages/setlist_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/widgets/setlist_item_row.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' show Either, Left;

import '../../../../support/app_harness.dart';
import '../../../../support/fake_auth_repository.dart';
import '../../../../support/fake_organization_repertoire_repository.dart';
import '../../../../support/fake_organization_repository.dart';
import '../../../../support/team_fixtures.dart';
import '../../../organizations/data/test_support.dart' show FakeSession;

/// The real repository, whose saves a test can count, hold or fail.
class _Setlists extends DriftSetlistRepository {
  _Setlists(super.db, {super.session, super.canAdministerOrganization});

  int saves = 0;
  bool failSaves = false;
  int failNext = 0;
  Completer<void>? gate;

  @override
  Future<Either<Failure, Setlist>> saveSetlist(Setlist setlist) async {
    await gate?.future;
    if (failSaves || failNext-- > 0) {
      return const Left(CacheFailure(message: 'disk full'));
    }
    saves++;
    return super.saveSetlist(setlist);
  }
}

const _titles = ['Alpha', 'Bravo', 'Charlie', 'Delta'];

/// Song ids as the app makes them now.
String _songId(String title) =>
    '00000000-0000-4000-8000-00000000000${_titles.indexOf(title)}';

void main() {
  late AppHarness h;
  late _Setlists repo;
  late FakeSession session;
  late bool admin;
  late ProviderContainer container;

  Finder byKey(String key) => find.byKey(ValueKey(key));

  Future<void> start(
    WidgetTester tester, {
    Size size = const Size(400, 1000),
  }) async {
    admin = true;
    session = FakeSession('u-me');
    h = AppHarness(
      auth: FakeAuthRepository(
        user: const AuthUser(id: 'u-me', email: 'me@example.com'),
      ),
      organizations: FakeOrganizationRepository(
        organizations: [org('org-1', 'Grace')],
        members: [member('m1', 'u-me', 'Me', orgId: 'org-1')],
      ),
      overrides: [
        accountSessionProvider.overrideWithValue(session),
        organizationRepertoireRepositoryProvider.overrideWithValue(
          FakeOrganizationRepertoireRepository(),
        ),
        setlistRepositoryProvider.overrideWith(
          (ref) => repo = _Setlists(
            ref.watch(appDatabaseProvider),
            session: session,
            canAdministerOrganization: (_) => admin,
          ),
        ),
      ],
    );
    addTearDown(h.dispose);
    final songs = DriftSongRepository(h.db, session: session);
    for (final title in _titles) {
      await songs.saveSong(
        Song(
          id: _songId(title),
          title: title,
          artist: 'Artist',
          key: 'G',
          tempo: 72,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      );
    }
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
  }

  Future<void> go(WidgetTester tester, String route) async {
    container.read(appRouterProvider).go(route);
    await tester.pumpAndSettle();
  }

  Future<List<Setlist>> allStored() async => (await repo.getAllSetlists())
      .getOrElse((failure) => fail(failure.message));

  Future<Setlist> stored(String title) async =>
      (await allStored()).singleWhere((s) => s.title == title);

  Future<List<SetlistItem>> items([String title = 'Sunday']) async =>
      (await stored(title)).items;

  Future<List<String>> songsOf([String title = 'Sunday']) async => [
    for (final item in await items(title))
      _titles.singleWhere((t) => _songId(t) == item.songId),
  ];

  List<String> shown(WidgetTester tester) => [
    for (final row in tester.widgetList<SetlistItemRow>(
      find.byType(SetlistItemRow),
    ))
      row.title,
  ];

  /// Creates a setlist on the Repertoire page and opens it.
  Future<void> create(WidgetTester tester, String title) async {
    await go(tester, AppRoutes.repertoire);
    await tester.tap(find.textContaining('Setlists ('));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, title);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();
    // "Created setlist" would cover the foot of the add sheet.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
    expect(find.byType(SetlistDetailPage), findsOneWidget);
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(byKey('setlist_add_songs'));
    await tester.pumpAndSettle();
  }

  Future<void> add(WidgetTester tester, String title) async {
    await openSheet(tester);
    await tester.tap(byKey('add_song_${_songId(title)}'));
    await tester.pumpAndSettle();
  }

  /// A setlist made on the pages, holding [songs].
  Future<void> setUpSet(
    WidgetTester tester,
    List<String> songs, {
    String title = 'Sunday',
  }) async {
    await create(tester, title);
    for (final song in songs) {
      await add(tester, song);
    }
  }

  Finder removeButton(String title) => find.descendant(
    of: find.widgetWithText(SetlistItemRow, title),
    matching: find.byTooltip('Remove from setlist'),
  );

  Future<void> remove(WidgetTester tester, String title) async {
    await tester.tap(removeButton(title));
    await tester.pumpAndSettle();
  }

  Future<void> undo(WidgetTester tester) async {
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
  }

  /// Writes [change] straight to the database, as another screen or a sync
  /// would, and reloads the list.
  Future<void> behind(
    WidgetTester tester,
    Setlist Function(Setlist) change, {
    String title = 'Sunday',
    bool reload = true,
  }) async {
    final changed = change(await stored(title));
    expect((await repo.saveSetlist(changed)).isRight(), isTrue);
    if (reload) container.invalidate(setlistsProvider);
    await tester.pumpAndSettle();
  }

  group('Undo', () {
    testWidgets('puts the same entry back in the same place', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      // Ids the first sync keeps.
      expect(SyncPolicy.isUuid((await stored('Sunday')).id), isTrue);
      for (final item in await items()) {
        expect(SyncPolicy.isUuid(item.id), isTrue);
      }
      await behind(
        tester,
        (s) => s.copyWith(
          items: [
            s.items[0],
            s.items[1].copyWith(
              keyOverride: 'Bb',
              tempoOverride: 90,
              notes: 'Capo 3',
              titleSnapshot: 'Bravo',
              artistSnapshot: 'Artist',
              labelSnapshot: 'Original',
              keySnapshot: 'G',
            ),
            s.items[2],
          ],
        ),
      );
      final before = await items();

      await remove(tester, 'Bravo');

      expect(find.text('Removed “Bravo”'), findsOneWidget);
      expect(await songsOf(), ['Alpha', 'Charlie']);
      await undo(tester);

      final after = await items();
      expect(after, before);
      expect(after[1].id, before[1].id);
      expect(after[1].labelSnapshot, 'Original');
      expect(shown(tester), ['Alpha', 'Bravo', 'Charlie']);
    });

    testWidgets('is offered for 10 seconds', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await remove(tester, 'Bravo');

      await tester.pump(const Duration(seconds: 9));
      expect(find.text('Undo'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(find.text('Undo'), findsNothing);
      expect(await songsOf(), ['Alpha']);
    });

    testWidgets('does not wait behind the messages already up', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      final messenger = ScaffoldMessenger.of(
        tester.element(find.byType(SetlistDetailPage)),
      );
      messenger
        ..showSnackBar(const SnackBar(content: Text('first')))
        ..showSnackBar(const SnackBar(content: Text('second')));
      await tester.pumpAndSettle();

      await remove(tester, 'Bravo');

      expect(find.text('Undo'), findsOneWidget);
    });

    testWidgets('works after the page was left', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Bravo');

      await go(tester, AppRoutes.settings);
      expect(find.byType(SetlistDetailPage), findsNothing);
      await undo(tester);

      expect(tester.takeException(), isNull);
      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie']);
    });

    testWidgets('keeps another edit: after the old previous neighbour', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Bravo');
      await behind(
        tester,
        (s) => s.copyWith(
          title: 'Sunday',
          description: 'Kept',
          items: s.items.reversed.toList(),
        ),
      );

      await undo(tester);

      expect(await songsOf(), ['Charlie', 'Alpha', 'Bravo']);
      expect((await stored('Sunday')).description, 'Kept');
    });

    /// An entry [behind] can put in that was never a neighbour of another.
    SetlistItem stranger(int n, String title) => SetlistItem(
      id: '44444444-0000-4000-8000-00000000000$n',
      songId: _songId(title),
      orderIndex: 0,
    );

    testWidgets('else before the old next one', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie', 'Delta']);
      await remove(tester, 'Bravo');
      // The previous one is gone; "before Charlie" is not the old number.
      await behind(
        tester,
        (s) =>
            s.copyWith(items: [stranger(1, 'Alpha'), s.items[2], s.items[1]]),
      );

      await undo(tester);

      expect(await songsOf(), ['Alpha', 'Delta', 'Bravo', 'Charlie']);
    });

    testWidgets('else at its old number', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await remove(tester, 'Bravo');
      // Both neighbours are gone; the old number is neither end.
      await behind(
        tester,
        (s) =>
            s.copyWith(items: [stranger(1, 'Charlie'), stranger(2, 'Delta')]),
      );

      await undo(tester);

      expect(await songsOf(), ['Charlie', 'Bravo', 'Delta']);
    });

    testWidgets('a removal after the message is gone starts a new one', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Alpha');
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();

      await remove(tester, 'Bravo');
      expect(find.text('Removed “Bravo”'), findsOneWidget);
      await undo(tester);

      expect(await songsOf(), ['Bravo', 'Charlie']);
    });

    testWidgets('keeps the song added again by hand', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      final old = (await items())[1];
      await remove(tester, 'Bravo');
      await add(tester, 'Bravo');

      await undo(tester);

      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie', 'Bravo']);
      expect((await items())[1].id, old.id);
      expect((await items())[3].id, isNot(old.id));
    });

    testWidgets('after a sync: on what is stored now', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await behind(
        tester,
        (s) => s.copyWith(
          items: [
            s.items[0],
            s.items[1].copyWith(keyOverride: 'D', tempoOverride: 100),
            s.items[2],
          ],
        ),
      );
      final removed = (await items())[1];
      await remove(tester, 'Bravo');

      // The first sync renames what it can't upload, then pulls a change.
      await migrateLegacySongIds(h.db, 'u-me');
      final SetlistEntry row = await h.db.select(h.db.setlists).getSingle();
      await migrateSetlistIds(h.db, row);
      final SetlistEntry pushed = await h.db.select(h.db.setlists).getSingle();
      final pulled = (jsonDecode(pushed.itemsJson) as List<dynamic>)
        ..add(
          SetlistItem(
            id: '11111111-0000-4000-8000-000000000000',
            songId: _songId('Delta'),
            orderIndex: 2,
          ).toJson(),
        );
      await h.db
          .update(h.db.setlists)
          .write(
            SetlistsCompanion(
              title: const Value('Sunday'),
              description: const Value('From the server'),
              itemsJson: Value(jsonEncode(pulled)),
              isDirty: const Value(false),
              remoteUpdatedAt: const Value('2026-12-22T00:00:00Z'),
            ),
          );
      container
        ..invalidate(repertoireProvider)
        ..invalidate(setlistsProvider);
      await tester.pumpAndSettle();

      await undo(tester);

      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie', 'Delta']);
      expect((await items())[1], removed);
      expect((await stored('Sunday')).description, 'From the server');
      // The next sync sends it.
      final after = await h.db.select(h.db.setlists).getSingle();
      expect(after.isDirty, isTrue);
    });

    testWidgets('never doubles an entry that is back already', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      final before = await items();
      await remove(tester, 'Bravo');
      // A sync brought the entry back.
      await behind(tester, (s) => s.copyWith(items: before));

      await undo(tester);

      expect(await items(), before);
    });

    testWidgets('two removals share one message and one write', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Alpha');
      await remove(tester, 'Bravo');
      expect(find.text('2 songs removed'), findsOneWidget);
      final saves = repo.saves;

      await undo(tester);

      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie']);
      expect(repo.saves, saves + 1);
    });

    testWidgets('a removal in another setlist starts a new message', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await go(tester, AppRoutes.repertoire);
      await setUpSet(tester, ['Charlie', 'Delta'], title: 'Monday');
      await go(tester, AppRoutes.setlistDetail((await stored('Sunday')).id));
      await remove(tester, 'Alpha');
      await go(tester, AppRoutes.setlistDetail((await stored('Monday')).id));
      await remove(tester, 'Charlie');

      expect(find.text('Removed “Charlie”'), findsOneWidget);
      await undo(tester);

      expect(await songsOf('Monday'), ['Charlie', 'Delta']);
      expect(await songsOf(), ['Bravo']);
    });

    testWidgets('coming back to the page starts a new message', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Alpha');
      final id = (await stored('Sunday')).id;
      await go(tester, AppRoutes.settings);
      await go(tester, AppRoutes.setlistDetail(id));

      await remove(tester, 'Charlie');
      expect(find.text('Removed “Charlie”'), findsOneWidget);
      await undo(tester);

      expect(await songsOf(), ['Bravo', 'Charlie']);
    });

    testWidgets('a removal that fails keeps the song and offers none', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      repo.failSaves = true;

      await remove(tester, 'Bravo');

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      expect(shown(tester), ['Alpha', 'Bravo']);
      expect(await songsOf(), ['Alpha', 'Bravo']);
    });

    const failed = 'Something went wrong. Please try again.';

    testWidgets('a removal that fails says so at once and keeps the Undo', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Alpha');
      repo.failNext = 1;

      await remove(tester, 'Bravo');

      expect(find.text(failed), findsOneWidget);
      expect(shown(tester), ['Bravo', 'Charlie']);
      await undo(tester);
      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie']);
    });

    testWidgets('a removal after a failed one still undoes the earlier ones', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Alpha');
      repo.failNext = 1;
      await remove(tester, 'Bravo');

      // The error was read: it is not repeated.
      await remove(tester, 'Charlie');
      expect(find.text('2 songs removed'), findsOneWidget);
      await undo(tester);

      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie']);
    });

    for (final earlier in [false, true]) {
      testWidgets('an error nobody could read yet is not dropped by the next '
          'removal (${earlier ? 'with' : 'without'} an earlier one)', (
        tester,
      ) async {
        await start(tester);
        await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
        if (earlier) await remove(tester, 'Alpha');
        // Two taps before the first save ends; only the first one fails.
        final gate = Completer<void>();
        repo
          ..gate = gate
          ..failNext = 1;
        await tester.tap(removeButton('Bravo'));
        await tester.pump();
        await tester.tap(removeButton('Charlie'));
        await tester.pump();

        gate.complete();
        await tester.pumpAndSettle();

        final summary = earlier ? '2 songs removed' : 'Removed “Charlie”';
        expect(find.text('$failed\n$summary'), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);
      });
    }

    testWidgets('a failure does not wait behind the messages already up', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      ScaffoldMessenger.of(tester.element(find.byType(SetlistDetailPage)))
        ..showSnackBar(const SnackBar(content: Text('first')))
        ..showSnackBar(const SnackBar(content: Text('second')));
      await tester.pumpAndSettle();
      repo.failNext = 1;

      await remove(tester, 'Bravo');

      expect(find.text(failed), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
    });

    testWidgets('a failure in another setlist keeps the Undo', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await go(tester, AppRoutes.repertoire);
      await setUpSet(tester, ['Charlie', 'Delta'], title: 'Monday');
      await go(tester, AppRoutes.setlistDetail((await stored('Sunday')).id));
      await remove(tester, 'Alpha');
      await go(tester, AppRoutes.setlistDetail((await stored('Monday')).id));
      repo.failNext = 1;

      await remove(tester, 'Charlie');

      expect(find.text(failed), findsOneWidget);
      await undo(tester);
      expect(await songsOf(), ['Alpha', 'Bravo']);
      expect(await songsOf('Monday'), ['Charlie', 'Delta']);
    });

    testWidgets('a refused removal offers no Undo of that setlist', (
      tester,
    ) async {
      await start(tester);
      await go(tester, AppRoutes.repertoire);
      await repo.saveSetlist(
        Setlist(
          id: '22222222-0000-4000-8000-000000000000',
          title: 'Org',
          items: [
            for (final (i, title) in ['Alpha', 'Bravo'].indexed)
              SetlistItem(
                id: '33333333-0000-4000-8000-00000000000$i',
                songId: _songId(title),
                orderIndex: i,
              ),
          ],
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          organizationId: 'org-1',
        ),
      );
      container.invalidate(setlistsProvider);
      await go(
        tester,
        AppRoutes.setlistDetail('22222222-0000-4000-8000-000000000000'),
      );
      await remove(tester, 'Alpha');
      admin = false;

      await remove(tester, 'Bravo');

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      expect(await songsOf('Org'), ['Bravo']);
    });

    testWidgets('a failed Undo is offered again', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Bravo');
      repo.failSaves = true;
      await undo(tester);

      expect(
        find.text('Something went wrong. Please try again.'),
        findsOneWidget,
      );
      expect(await songsOf(), ['Alpha', 'Charlie']);
      // A removal made now joins the one still to be undone.
      repo.failSaves = false;
      await remove(tester, 'Charlie');
      expect(find.text('2 songs removed'), findsOneWidget);
      await undo(tester);

      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie']);
    });

    testWidgets('a refused Undo offers no other', (tester) async {
      await start(tester);
      await go(tester, AppRoutes.repertoire);
      await repo.saveSetlist(
        Setlist(
          id: '22222222-0000-4000-8000-000000000000',
          title: 'Org',
          items: [
            SetlistItem(
              id: '33333333-0000-4000-8000-000000000000',
              songId: _songId('Alpha'),
              orderIndex: 0,
            ),
          ],
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          organizationId: 'org-1',
        ),
      );
      container.invalidate(setlistsProvider);
      await go(
        tester,
        AppRoutes.setlistDetail('22222222-0000-4000-8000-000000000000'),
      );
      await remove(tester, 'Alpha');
      admin = false;

      await undo(tester);

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      expect(await songsOf('Org'), isEmpty);
    });

    testWidgets('never creates a deleted setlist again', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await remove(tester, 'Bravo');
      await tester.tap(byKey('setlist_menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete setlist'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(await allStored(), isEmpty);

      await undo(tester);

      expect(find.text('This setlist no longer exists.'), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      expect(await allStored(), isEmpty);
    });
  });

  group('no write undoes another', () {
    testWidgets('two removals with no frame between them', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);

      await tester.tap(removeButton('Alpha'));
      await tester.tap(removeButton('Bravo'));
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Charlie']);
      expect(shown(tester), ['Charlie']);
    });

    testWidgets('a second removal waits for the first one', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      // The first save is still under way when the second song is tapped.
      final gate = Completer<void>();
      repo.gate = gate;
      await tester.tap(removeButton('Alpha'));
      await tester.pump();
      await tester.tap(removeButton('Bravo'));
      await tester.pump();

      gate.complete();
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Charlie']);
      expect(find.text('2 songs removed'), findsOneWidget);
    });

    testWidgets('a sheet opened before an Undo adds to what is stored', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await remove(tester, 'Bravo');
      await openSheet(tester);
      await undo(tester);

      await tester.tap(byKey('add_song_${_songId('Charlie')}'));
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Alpha', 'Bravo', 'Charlie']);
    });

    testWidgets('a sheet does not add a song that came back', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await remove(tester, 'Bravo');
      await openSheet(tester);
      await undo(tester);

      await tester.tap(byKey('add_song_${_songId('Bravo')}'));
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Alpha', 'Bravo']);
    });

    testWidgets('a reorder drawn before an Undo keeps the song', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
      await remove(tester, 'Bravo');
      // Drawn as Alpha, Charlie.
      final reorder = tester
          .widget<SliverReorderableList>(find.byType(SliverReorderableList))
          .onReorderItem!;
      await undo(tester);

      // Charlie is dropped on top.
      reorder(1, 0);
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Charlie', 'Alpha', 'Bravo']);
      expect([for (final i in await items()) i.orderIndex], [0, 1, 2]);
    });

    testWidgets('dragging moves a song', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);

      final drag = await tester.startGesture(
        tester.getCenter(byKey('setlist_drag_handle_0')),
      );
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await drag.up();
      await tester.pumpAndSettle();

      expect(await songsOf(), isNot(['Alpha', 'Bravo', 'Charlie']));
      expect(await songsOf(), unorderedEquals(['Alpha', 'Bravo', 'Charlie']));
      expect(shown(tester), await songsOf());
    });

    testWidgets('edit info changes only the title and description', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      await behind(tester, (s) => s.copyWith(description: 'Old'));
      await tester.tap(byKey('setlist_menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit setlist info'));
      await tester.pumpAndSettle();
      // Removed by someone else while the dialog is open.
      await behind(tester, (s) => s.copyWith(items: [s.items[1]]));

      await tester.enterText(find.byType(TextField).first, 'Renamed');
      await tester.enterText(find.byType(TextField).last, '');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(await songsOf('Renamed'), ['Bravo']);
      expect((await stored('Renamed')).description, isNull);
    });

    testWidgets('the song page adds to what is stored', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      final id = (await stored('Sunday')).id;
      await go(tester, AppRoutes.songDetail(_songId('Charlie')));
      await tester.tap(byKey('add_to_setlist'));
      await tester.pumpAndSettle();
      await behind(
        tester,
        (s) => s.copyWith(items: [s.items[1]]),
        reload: false,
      );

      await tester.tap(byKey('add_to_setlist_$id'));
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Bravo', 'Charlie']);
      expect(SyncPolicy.isUuid((await items()).last.id), isTrue);
    });

    testWidgets('the song page does not add a song added meanwhile', (
      tester,
    ) async {
      await start(tester);
      await setUpSet(tester, ['Alpha']);
      final id = (await stored('Sunday')).id;
      await go(tester, AppRoutes.songDetail(_songId('Charlie')));
      await tester.tap(byKey('add_to_setlist'));
      await tester.pumpAndSettle();
      // Added elsewhere since the sheet was drawn.
      await behind(
        tester,
        (s) => s.copyWith(
          items: [
            ...s.items,
            SetlistItem(
              id: '55555555-0000-4000-8000-000000000000',
              songId: _songId('Charlie'),
              orderIndex: 1,
            ),
          ],
        ),
        reload: false,
      );

      await tester.tap(byKey('add_to_setlist_$id'));
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Alpha', 'Charlie']);
    });

    testWidgets('a removal still being saved does not bring back a deleted '
        'setlist', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      final gate = Completer<void>();
      repo.gate = gate;
      await tester.tap(removeButton('Bravo'));
      await tester.pump();

      await tester.tap(byKey('setlist_menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete setlist'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pumpAndSettle();

      expect(await allStored(), isEmpty);
    });

    testWidgets('a failed write does not stop the next one', (tester) async {
      await start(tester);
      await setUpSet(tester, ['Alpha', 'Bravo']);
      final notifier = container.read(setlistsProvider.notifier);
      final id = (await stored('Sunday')).id;

      final failed = notifier.change(id, (_) => throw StateError('no'));
      final next = notifier.changeItems(id, (items) => [items.last]);
      await expectLater(failed, throwsStateError);
      await next;
      await tester.pumpAndSettle();

      expect(await songsOf(), ['Bravo']);
    });

    for (final uploaded in [false, true]) {
      testWidgets('a page with old ids reloads and offers no Undo '
          '(${uploaded ? 'entries' : 'setlist and entries'} renamed)', (
        tester,
      ) async {
        await start(tester);
        await go(tester, AppRoutes.repertoire);
        await repo.saveSetlist(
          Setlist(
            id: 'setlist_1',
            title: 'Sunday',
            items: [
              for (final (i, title) in ['Alpha', 'Bravo'].indexed)
                SetlistItem(
                  id: 'item_$i',
                  songId: _songId(title),
                  orderIndex: i,
                ),
            ],
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ),
        );
        if (uploaded) {
          await h.db
              .update(h.db.setlists)
              .write(
                const SetlistsCompanion(
                  remoteUpdatedAt: Value('2026-01-01T00:00:00Z'),
                ),
              );
        }
        container.invalidate(setlistsProvider);
        await go(tester, AppRoutes.setlistDetail('setlist_1'));
        expect(shown(tester), ['Alpha', 'Bravo']);
        // A first sync that renamed them and then failed: nothing reloads.
        await migrateSetlistIds(
          h.db,
          await h.db.select(h.db.setlists).getSingle(),
        );

        // Not `pumpAndSettle`: a setlist that is gone shows a spinner while
        // its read is retried, which outlasts the message.
        await tester.tap(removeButton('Bravo'));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(find.text('Undo'), findsNothing);
        expect(await songsOf(), ['Alpha', 'Bravo']);
        if (uploaded) {
          expect(find.byType(SnackBar), findsNothing);
          // The list was reloaded: the next tap works.
          await remove(tester, 'Bravo');
          expect(await songsOf(), ['Alpha']);
          expect(find.text('Undo'), findsOneWidget);
        } else {
          expect(find.text('This setlist no longer exists.'), findsOneWidget);
          expect(await allStored(), hasLength(1));
        }
      });
    }
  });

  group('at 320 pt with 160% text', () {
    for (final (locale, one, two, header) in [
      ('en', 'Removed “Alpha”', '2 songs removed', 24),
      ('es', 'Se quitó “Alpha”', 'Se quitaron 2 canciones', 190),
    ]) {
      for (final (name, theme) in [
        ('light', AppTheme.light),
        ('dark', AppTheme.dark),
      ]) {
        testWidgets('both messages fit ($locale, $name)', (tester) async {
          await start(tester);
          await setUpSet(tester, ['Alpha', 'Bravo', 'Charlie']);
          final id = (await stored('Sunday')).id;
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(h.db),
                accountSessionProvider.overrideWithValue(session),
                setlistRepositoryProvider.overrideWithValue(repo),
              ],
              child: MaterialApp(
                theme: theme,
                locale: Locale(locale),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(1.6)),
                  child: child!,
                ),
                home: SetlistDetailPage(setlistId: id),
              ),
            ),
          );
          tester.view.physicalSize = const Size(320, 900);
          await tester.pumpAndSettle();
          // Before any message, the page's "Order" header overflows with the
          // test font (wider than any real one): that, and nothing else.
          expect(
            '${tester.takeException()}',
            'A RenderFlex overflowed by $header pixels on the right.',
          );

          Future<void> tapRemove() async {
            await tester.tap(
              find
                  .byTooltip(
                    locale == 'en'
                        ? 'Remove from setlist'
                        : 'Quitar de la lista',
                  )
                  .first,
            );
            await tester.pumpAndSettle();
          }

          await tapRemove();
          expect(find.text(one), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tapRemove();
          expect(find.text(two), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });
}
