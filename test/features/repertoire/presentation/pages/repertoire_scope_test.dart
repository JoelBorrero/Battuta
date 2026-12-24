import 'dart:async';

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:battuta/features/organizations/domain/entities/organization.dart';
import 'package:battuta/features/organizations/domain/entities/repertoire.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_visibility.dart';
import 'package:battuta/features/repertoire/presentation/pages/repertoire_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_scope_providers.dart';
import 'package:battuta/features/repertoire/presentation/widgets/org_repertoire_view.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' hide State;
import 'package:go_router/go_router.dart';

import '../../../../support/app_harness.dart' show FakeCloudSyncService;
import '../../../../support/fake_organization_repertoire_repository.dart';
import '../../../../support/fake_organization_repository.dart';
import '../../../../support/team_fixtures.dart';

Song song(String id, String title, {String? owner}) => Song(
  id: id,
  title: title,
  artist: 'Artist',
  key: 'G',
  tempo: 72,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  ownerId: owner,
);

RepertoireEntry entry(
  String version,
  String title, {
  String org = 'org-1',
  String? owner = 'Grace',
  bool deactivated = false,
}) => RepertoireEntry(
  organizationId: org,
  versionId: version,
  title: title,
  artist: 'Artist',
  label: 'Original',
  ownerId: 'u-$version',
  ownerDisplayName: owner,
  ownerDeactivated: deactivated,
);

/// A sync whose [onSync] says what run number [syncs] stores and returns.
class _ScriptedSync extends FakeCloudSyncService {
  _ScriptedSync(this.onSync);

  final Future<CloudSyncResult> Function(int run) onSync;

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) => onSync(++syncs);
}

/// Songs whose list can be held back, as during a reload.
class _SlowListSongs extends InMemorySongRepository {
  _SlowListSongs();

  Completer<void>? gate;

  @override
  Future<Either<Failure, List<Song>>> getAllSongs() async {
    await gate?.future;
    return super.getAllSongs();
  }
}

void main() {
  late FakeOrganizationRepository orgs;
  late FakeOrganizationRepertoireRepository repertoire;
  late InMemorySetlistRepository setlists;

  setUp(() {
    orgs = FakeOrganizationRepository(
      organizations: [
        org('org-1', 'Grace Church'),
        org('org-2', 'Youth Band', role: OrganizationRole.member),
      ],
      members: [
        member(
          'm1',
          'u-me',
          'Me',
          orgId: 'org-1',
          role: OrganizationRole.admin,
        ),
        member('m2', 'u-me', 'Me', orgId: 'org-2'),
      ],
    );
    repertoire = FakeOrganizationRepertoireRepository(
      entries: [
        entry('v1', 'Amazing Grace'),
        entry('v2', 'Way Maker', owner: 'Old Friend', deactivated: true),
        entry('w1', 'Goodness of God', org: 'org-2', owner: null),
      ],
      candidates: [
        const RepertoireCandidate(
          versionId: 'c1',
          title: 'Zion',
          artist: 'Hillsong',
          ownerId: 'u-other',
          ownerDisplayName: 'Someone',
          visibility: SongVisibility.public,
        ),
        const RepertoireCandidate(
          versionId: 'c2',
          title: 'Mine Shared',
          ownerId: 'u-me',
          visibility: SongVisibility.organizations,
          sharedOrganizationIds: ['org-1'],
        ),
        const RepertoireCandidate(
          versionId: 'c3',
          title: 'Shared Elsewhere',
          ownerId: 'u-other',
          visibility: SongVisibility.organizations,
          sharedOrganizationIds: ['org-9'],
        ),
      ],
    );
    setlists = InMemorySetlistRepository(
      initialSetlists: [
        Setlist(
          id: 'personal',
          title: 'My Personal Set',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
        Setlist(
          id: 'org-set',
          title: 'Grace Sunday',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          organizationId: 'org-1',
        ),
        Setlist(
          id: 'youth-set',
          title: 'Youth Night',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          organizationId: 'org-2',
        ),
      ],
    );
  });

  Future<void> pump(
    WidgetTester tester, {
    FakeOrganizationRepository? repo,
    double width = 1024,
    bool signedIn = true,
  }) async {
    tester.view.physicalSize = Size(width, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final songs = InMemorySongRepository(
      initialSongs: [
        song('s-mine', 'My Own Song', owner: 'u-me'),
        song('s-local', 'Local Song'),
        song('s-foreign', 'Cached From Org', owner: 'u-x'),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (signedIn)
            ...signedInOverrides(
              repo ?? orgs,
              repertoire: repertoire,
              fixedSetlists: false,
            ),
          songRepositoryProvider.overrideWithValue(songs),
          setlistRepositoryProvider.overrideWithValue(setlists),
          cloudSyncServiceProvider.overrideWithValue(FakeCloudSyncService()),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: RepertoirePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openPicker(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('scope_picker')));
    await tester.pumpAndSettle();
  }

  Future<void> selectOrg(WidgetTester tester, String id) async {
    await openPicker(tester);
    await tester.tap(find.byKey(ValueKey('scope_org_$id')));
    await tester.pumpAndSettle();
  }

  Future<void> openSetlists(WidgetTester tester) async {
    await tester.tap(find.textContaining('Setlists ('));
    await tester.pumpAndSettle();
  }

  ProviderContainer container(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(RepertoirePage)));

  group('scope switcher', () {
    testWidgets('an organization without a logo shows its initials', (
      tester,
    ) async {
      await pump(tester);
      await openPicker(tester);

      expect(find.text('GC'), findsOneWidget);
      expect(find.text('YB'), findsOneWidget);
    });

    testWidgets('is hidden without organizations', (tester) async {
      await pump(tester, signedIn: false);
      expect(find.byKey(const ValueKey('scope_picker')), findsNothing);
    });

    testWidgets('a pill names the shown repertoire and opens the choices', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('My library'), findsOneWidget);
      expect(find.text('Grace Church repertoire'), findsNothing);

      await openPicker(tester);
      expect(find.byKey(const ValueKey('scope_mine')), findsOneWidget);
      expect(find.text('Grace Church repertoire'), findsOneWidget);
      expect(find.text('Youth Band repertoire'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('scope_org_org-2')));
      await tester.pumpAndSettle();
      // The sheet closed and the pill follows the choice.
      expect(find.byKey(const ValueKey('scope_mine')), findsNothing);
      expect(find.text('Youth Band repertoire'), findsOneWidget);
    });

    testWidgets('the pressable covers the whole 44 pt pill box', (
      tester,
    ) async {
      await pump(tester);
      final size = tester.getSize(find.byKey(const ValueKey('scope_picker')));
      expect(size.height, greaterThanOrEqualTo(44));
      // A tap on the top edge of the 44 pt box (above the 40 pt pill) opens it.
      final rect = tester.getRect(find.byKey(const ValueKey('scope_picker')));
      await tester.tapAt(Offset(rect.left + 20, rect.top + 1));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scope_mine')), findsOneWidget);
    });

    testWidgets('the pill sits at the start and only the pill is tappable', (
      tester,
    ) async {
      await pump(tester);
      final rect = tester.getRect(find.byKey(const ValueKey('scope_picker')));
      final page = tester.getRect(find.byType(RepertoirePage));
      // Start-aligned at the page gutter, not as wide as the screen.
      expect(rect.left, BattutaSpace.lg);
      expect(rect.width, lessThan(page.width / 2));

      // Empty space right of the pill does nothing.
      await tester.tapAt(Offset(rect.right + 5, rect.center.dy));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('scope_mine')), findsNothing);
    });

    testWidgets('my library holds what I own, not other users\' versions', (
      tester,
    ) async {
      await pump(tester);

      expect(find.byKey(const ValueKey('scope_picker')), findsOneWidget);
      expect(find.text('My Own Song'), findsOneWidget);
      expect(find.text('Local Song'), findsOneWidget);
      expect(find.text('Cached From Org'), findsNothing);
      // The library is mine to edit whatever my role is.
      expect(find.byTooltip('Add Song'), findsOneWidget);
    });

    testWidgets('an organization shows its repertoire with owner labels', (
      tester,
    ) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');

      expect(find.text('Amazing Grace'), findsOneWidget);
      expect(find.text('Way Maker'), findsOneWidget);
      expect(find.text('My Own Song'), findsNothing);
      expect(find.textContaining('Owned by Grace'), findsOneWidget);
      expect(
        find.textContaining('Owned by Old Friend (deactivated)'),
        findsOneWidget,
      );
      // The other organization's repertoire stays out.
      expect(find.text('Goodness of God'), findsNothing);
      expect(find.textContaining('Songs (2)'), findsOneWidget);
    });

    testWidgets(
      'an organization I can no longer see falls back to my library',
      (tester) async {
        await pump(tester);
        await selectOrg(tester, 'org-1');
        expect(find.text('Amazing Grace'), findsOneWidget);

        orgs.setOrganizations([
          org('org-2', 'Youth Band', role: OrganizationRole.member),
        ]);
        await tester.pumpAndSettle();

        expect(container(tester).read(scopeOrganizationProvider), isNull);
        expect(find.text('Amazing Grace'), findsNothing);
        expect(find.text('My Own Song'), findsOneWidget);
      },
    );
  });

  group('versions not on this device yet', () {
    testWidgets('show a hint and do not open "Song not found"', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');

      // v1 and v2 are in the repertoire but not in the local songs.
      expect(find.byKey(const ValueKey('entry_pending_v1')), findsOneWidget);
      expect(find.text('Available after the next sync'), findsNWidgets(2));

      await tester.tap(find.text('Amazing Grace'));
      await tester.pumpAndSettle();
      expect(find.text('Song not found in repertoire'), findsNothing);
      expect(find.byType(RepertoirePage), findsOneWidget);
    });

    testWidgets('tapping one pulls it with a sync', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      final sync = container(tester).read(cloudSyncServiceProvider);

      await tester.tap(find.text('Amazing Grace'));
      await tester.pumpAndSettle();

      expect((sync as FakeCloudSyncService).syncs, 1);
    });

    testWidgets('versions already local carry no hint', (tester) async {
      repertoire.setEntries([entry('s-foreign', 'Cached From Org')]);
      await pump(tester);
      await selectOrg(tester, 'org-1');

      expect(find.text('Cached From Org'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('entry_pending_s-foreign')),
        findsNothing,
      );
    });
  });

  group('tapping a version that is not on this device', () {
    final pulled = song('v1', 'Amazing Grace', owner: 'u-v1');
    final success = CloudSyncResult.success();
    CloudSyncResult failure() => CloudSyncResult.failure(error: 'row refused');

    late _SlowListSongs songs;

    Future<_ScriptedSync> pumpRouted(
      WidgetTester tester,
      Future<CloudSyncResult> Function(int run) onSync, {
      Locale? locale,
      double width = 1024,
    }) async {
      tester.view.physicalSize = Size(width, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final sync = _ScriptedSync(onSync);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const RepertoirePage()),
          GoRoute(path: '/other', builder: (_, _) => const Scaffold()),
          GoRoute(
            path: '/repertoire/:songId',
            builder: (_, state) => Scaffold(
              body: Text('viewer:${state.pathParameters['songId']}'),
            ),
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...signedInOverrides(
              orgs,
              repertoire: repertoire,
              fixedSetlists: false,
            ),
            songRepositoryProvider.overrideWithValue(songs),
            setlistRepositoryProvider.overrideWithValue(setlists),
            cloudSyncServiceProvider.overrideWithValue(sync),
          ],
          child: MaterialApp.router(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await selectOrg(tester, 'org-1');
      return sync;
    }

    Future<void> tapEntry(WidgetTester tester) async {
      await tester.tap(find.text('Amazing Grace'));
      await tester.pumpAndSettle();
    }

    setUp(() => songs = _SlowListSongs());

    testWidgets('opens it when the sync stored it but reported an error', (
      tester,
    ) async {
      await pumpRouted(tester, (_) async {
        await songs.saveSong(pulled);
        return failure();
      });

      await tapEntry(tester);

      expect(find.text('viewer:v1'), findsOneWidget);
    });

    testWidgets('opens it while the list is still reloading', (tester) async {
      await pumpRouted(tester, (_) async {
        await songs.saveSong(pulled);
        songs.gate = Completer<void>();
        return CloudSyncResult.success(pulledCount: 1);
      });
      addTearDown(() => songs.gate?.complete());

      await tester.tap(find.text('Amazing Grace'));
      // The list never comes back, so its spinner never settles.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(find.text('viewer:v1'), findsOneWidget);
    });

    testWidgets('says it is gone when a sync succeeds without it', (
      tester,
    ) async {
      final sync = await pumpRouted(tester, (_) async => success);

      await tapEntry(tester);

      expect(find.text('That version is no longer available.'), findsOneWidget);
      expect(find.text('viewer:v1'), findsNothing);
      expect(sync.syncs, 1);
    });

    for (final (name, first) in [('succeeds', success), ('fails', failure())]) {
      testWidgets('runs once more when the sync it joined $name without it', (
        tester,
      ) async {
        final running = Completer<CloudSyncResult>();
        final sync = await pumpRouted(tester, (run) async {
          if (run == 1) return running.future;
          await songs.saveSong(pulled);
          return success;
        });
        unawaited(
          container(tester).read(cloudSyncProvider.notifier).triggerSync(),
        );
        await tester.pump();

        await tester.tap(find.text('Amazing Grace'));
        await tester.pump();
        running.complete(first);
        await tester.pumpAndSettle();

        expect(sync.syncs, 2);
        expect(find.text('viewer:v1'), findsOneWidget);
      });
    }

    testWidgets('runs once more when the sync it joined was a quiet retry', (
      tester,
    ) async {
      final quiet = Completer<CloudSyncResult>();
      final sync = await pumpRouted(tester, (run) async {
        if (run == 1) {
          return CloudSyncResult.offline(connection: ConnectionLoss.lost);
        }
        if (run == 2) return quiet.future;
        await songs.saveSong(pulled);
        return success;
      });
      unawaited(
        container(tester).read(cloudSyncProvider.notifier).triggerSync(),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(sync.syncs, 2);
      expect(container(tester).read(cloudSyncProvider).isSyncing, isFalse);

      await tester.tap(find.text('Amazing Grace'));
      await tester.pump();
      quiet.complete(success);
      await tester.pumpAndSettle();

      expect(sync.syncs, 3);
      expect(find.text('viewer:v1'), findsOneWidget);
    });

    testWidgets('does not run again when the joined sync ended offline', (
      tester,
    ) async {
      final running = Completer<CloudSyncResult>();
      final sync = await pumpRouted(tester, (_) => running.future);
      unawaited(
        container(tester).read(cloudSyncProvider.notifier).triggerSync(),
      );
      await tester.pump();

      await tester.tap(find.text('Amazing Grace'));
      await tester.pump();
      running.complete(CloudSyncResult.offline());
      await tester.pumpAndSettle();

      expect(sync.syncs, 1);
      expect(find.textContaining("You're offline"), findsOneWidget);
    });

    testWidgets('a failed sync says something went wrong', (tester) async {
      await pumpRouted(tester, (_) async => failure());

      await tapEntry(tester);

      expect(
        find.text('Something went wrong. Please try again.'),
        findsOneWidget,
      );
    });

    for (final (locale, message) in [
      ('en', "You're offline. Connect to the internet and try again."),
      ('es', null),
    ]) {
      testWidgets('offline says so in "$locale" at 320 px', (tester) async {
        await pumpRouted(
          tester,
          (_) async => CloudSyncResult.offline(),
          locale: Locale(locale),
          width: 320,
        );

        await tapEntry(tester);

        final l10n = AppLocalizations.of(
          tester.element(find.byType(RepertoirePage)),
        )!;
        expect(find.text(message ?? l10n.backendErrorOffline), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('closing the page during the sync does no harm', (
      tester,
    ) async {
      final running = Completer<CloudSyncResult>();
      await pumpRouted(tester, (_) => running.future);
      await tester.tap(find.text('Amazing Grace'));
      await tester.pump();

      GoRouter.of(tester.element(find.byType(RepertoirePage))).go('/other');
      await tester.pumpAndSettle();
      expect(find.byType(RepertoirePage), findsNothing);
      running.complete(success);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('viewer:'), findsNothing);
    });

    testWidgets('signed out it asks to sign in, without a sync', (
      tester,
    ) async {
      final sync = _ScriptedSync((_) async => CloudSyncResult.offline());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentAccountIdProvider.overrideWithValue(null),
            organizationRepertoireRepositoryProvider.overrideWithValue(
              repertoire,
            ),
            songRepositoryProvider.overrideWithValue(songs),
            cloudSyncServiceProvider.overrideWithValue(sync),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  OrgRepertoireView(organization: org('org-1', 'Grace Church')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tapEntry(tester);

      expect(find.text('Sign in to do this.'), findsOneWidget);
      expect(sync.syncs, 0);
    });
  });

  group('curation', () {
    testWidgets('a member reads the repertoire without curation actions', (
      tester,
    ) async {
      await pump(tester);
      await selectOrg(tester, 'org-2');

      expect(find.text('Goodness of God'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byIcon(Icons.remove_circle_outline), findsNothing);
    });

    testWidgets('a member sees the guidance of an empty repertoire', (
      tester,
    ) async {
      repertoire.setEntries([]);
      await pump(tester);
      await selectOrg(tester, 'org-2');

      expect(find.text('No songs in this repertoire yet'), findsOneWidget);
      expect(
        find.text('Your admins have not added any songs yet.'),
        findsOneWidget,
      );
      expect(find.text('Add to repertoire'), findsNothing);
    });

    testWidgets('an admin removes a version after confirming', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');

      await tester.tap(find.byKey(const ValueKey('remove_entry_v1')));
      await tester.pumpAndSettle();
      expect(find.text('Remove from repertoire?'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('confirm_remove_from_repertoire')),
      );
      await tester.pumpAndSettle();

      expect(repertoire.calls, contains('remove:org-1:v1'));
      expect(find.text('Amazing Grace'), findsNothing);
      expect(find.text('Way Maker'), findsOneWidget);
    });

    testWidgets('cancelling the confirmation removes nothing', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');

      await tester.tap(find.byKey(const ValueKey('remove_entry_v1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(repertoire.calls.where((c) => c.startsWith('remove')), isEmpty);
      expect(find.text('Amazing Grace'), findsOneWidget);
    });

    testWidgets('a refused removal says why', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      repertoire.nextFailure = BackendErrorCode.notAdmin.failure();

      await tester.tap(find.byKey(const ValueKey('remove_entry_v1')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('confirm_remove_from_repertoire')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('admin'), findsWidgets);
      expect(find.text('Amazing Grace'), findsOneWidget);
    });

    testWidgets('an admin adds a version visible to the organization', (
      tester,
    ) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('candidate_c1')), findsOneWidget);
      expect(find.byKey(const ValueKey('candidate_c2')), findsOneWidget);
      // Shared only with another organization: not offered.
      expect(find.byKey(const ValueKey('candidate_c3')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('add_candidate_c1')));
      await tester.pumpAndSettle();

      expect(repertoire.calls, contains('add:org-1:c1'));
      expect(find.text('Added'), findsOneWidget);
      // The added version is pulled so that it can be opened.
      expect(
        (container(
          tester,
        ).read(cloudSyncServiceProvider) as FakeCloudSyncService).syncs,
        1,
      );
    });

    testWidgets('the picker searches by title', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('picker_search_field')),
        'zion',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(repertoire.calls, contains('search:org-1:zion'));
      expect(find.byKey(const ValueKey('candidate_c1')), findsOneWidget);
      expect(find.byKey(const ValueKey('candidate_c2')), findsNothing);
    });

    testWidgets('offline, the picker says so and can retry', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      repertoire.nextFailure = BackendErrorCode.offline.failure();

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('picker_error')), findsOneWidget);
      expect(find.textContaining('offline'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('candidate_c1')), findsOneWidget);
    });

    testWidgets('a version that is no longer visible is refused', (
      tester,
    ) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      repertoire.nextFailure = BackendErrorCode.permissionDenied.failure();
      await tester.tap(find.byKey(const ValueKey('add_candidate_c1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('picker_add_error')), findsOneWidget);
      expect(find.textContaining('no longer available'), findsOneWidget);
      expect(find.text('Added'), findsNothing);
    });

    testWidgets('curation appears and disappears when my role changes', (
      tester,
    ) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      expect(find.byType(FloatingActionButton), findsOneWidget);

      orgs.setOrganizations([
        org('org-1', 'Grace Church', role: OrganizationRole.member),
        org('org-2', 'Youth Band', role: OrganizationRole.member),
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byIcon(Icons.remove_circle_outline), findsNothing);

      orgs.setOrganizations([
        org('org-1', 'Grace Church'),
        org('org-2', 'Youth Band', role: OrganizationRole.member),
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(FloatingActionButton), findsOneWidget);
    });

    testWidgets('search looks inside the shown repertoire', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');

      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'maker');
      await tester.pumpAndSettle();

      expect(find.text('Way Maker'), findsOneWidget);
      expect(find.text('Amazing Grace'), findsNothing);
    });
  });

  group('organization setlists', () {
    testWidgets('each scope lists its own setlists', (tester) async {
      await pump(tester);
      await openSetlists(tester);
      expect(find.text('My Personal Set'), findsOneWidget);
      expect(find.text('Grace Sunday'), findsNothing);

      await selectOrg(tester, 'org-1');
      expect(find.text('Grace Sunday'), findsOneWidget);
      expect(find.text('My Personal Set'), findsNothing);
      expect(find.text('Youth Night'), findsNothing);
    });

    testWidgets('an admin creates a setlist that belongs to the organization', (
      tester,
    ) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      await openSetlists(tester);

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Easter');
      await tester.tap(find.text('Create Setlist'));
      await tester.pumpAndSettle();

      final saved = (await setlists.getAllSetlists()).getOrElse((_) => []);
      expect(
        saved.firstWhere((s) => s.title == 'Easter').organizationId,
        'org-1',
      );
      expect(find.text('Easter'), findsOneWidget);
    });

    testWidgets('an admin deletes an organization setlist', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-1');
      await openSetlists(tester);

      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();

      expect(find.text('Grace Sunday'), findsNothing);
      expect(
        (await setlists.getAllSetlists())
            .getOrElse((_) => [])
            .any((s) => s.id == 'org-set'),
        isFalse,
      );
    });

    testWidgets('a member reads them without create or delete', (tester) async {
      await pump(tester);
      await selectOrg(tester, 'org-2');
      await openSetlists(tester);

      expect(find.text('Youth Night'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byIcon(Icons.delete_outline), findsNothing);
    });

    testWidgets('a personal setlist is created without an organization', (
      tester,
    ) async {
      await pump(tester);
      await openSetlists(tester);

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Rehearsal');
      await tester.tap(find.text('Create Setlist'));
      await tester.pumpAndSettle();

      final saved = (await setlists.getAllSetlists()).getOrElse((_) => []);
      expect(
        saved.firstWhere((s) => s.title == 'Rehearsal').organizationId,
        isNull,
      );
    });
  });

  group('layout', () {
    testWidgets('an organization at 320 x 700 scrolls instead of overflowing', (
      tester,
    ) async {
      await pump(tester, width: 320);
      tester.view.physicalSize = const Size(320, 700);
      await tester.pumpAndSettle();
      await selectOrg(tester, 'org-1');
      expect(tester.takeException(), isNull);

      // The header scrolls away with the list: the last row is reachable.
      repertoire.setEntries([
        for (var i = 0; i < 8; i++) entry('v$i', 'Song number $i'),
      ]);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Song number 7'), findsOneWidget);
    });

    testWidgets('setlists show a date stamp, or a list tile without a date', (
      tester,
    ) async {
      await setlists.saveSetlist(
        Setlist(
          id: 'dated',
          title: 'Dated Set',
          eventDate: DateTime(2026, 3, 15),
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      );
      await pump(tester);
      await openSetlists(tester);

      expect(find.text('Dated Set'), findsOneWidget);
      expect(find.text('MAR'), findsOneWidget);
      expect(find.text('15'), findsOneWidget);
      // "My Personal Set" has no date.
      expect(find.byIcon(Icons.format_list_bulleted), findsOneWidget);
    });

    for (final width in [320.0, 375.0, 768.0, 1024.0, 1440.0]) {
      testWidgets('has no overflow at ${width.toInt()} px', (tester) async {
        orgs = FakeOrganizationRepository(
          organizations: [
            org('org-1', 'An organization with a really very long name indeed'),
            org('org-2', 'Another long organization name for wrapping'),
            org('org-3', 'Third', role: OrganizationRole.member),
          ],
        );
        repertoire.setEntries([
          for (var i = 0; i < 6; i++)
            entry(
              'v$i',
              'A very long song title that has to be ellipsized number $i',
              owner: 'An owner with a very long display name number $i',
              deactivated: i.isEven,
            ),
        ]);
        await pump(tester, width: width);
        expect(tester.takeException(), isNull);

        await selectOrg(tester, 'org-1');
        expect(tester.takeException(), isNull);

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('picker_search_field')),
          findsOneWidget,
        );
      });
    }
  });
}
