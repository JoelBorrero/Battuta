import 'dart:async';
import 'dart:io';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/services/backend_http_client.dart';
import 'package:battuta/features/organizations/data/organization_repertoire_repository_impl.dart';
import 'package:battuta/features/organizations/data/organization_repository_impl.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/organizations/data/organizations_remote_data_source.dart';
import 'package:battuta/features/organizations/data/organizations_sync_coordinator.dart';
import 'package:battuta/features/organizations/data/schedule_repository_impl.dart';
import 'package:battuta/features/organizations/domain/entities/invites.dart';
import 'package:battuta/features/organizations/domain/entities/notification.dart';
import 'package:battuta/features/organizations/domain/entities/organization.dart';
import 'package:battuta/features/organizations/domain/entities/repertoire.dart';
import 'package:battuta/features/organizations/domain/entities/schedule.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'test_support.dart';

class _CountingCoordinator extends OrganizationsSyncCoordinator {
  _CountingCoordinator({
    required super.session,
    required super.cache,
    required super.remote,
    required super.organizations,
    required super.schedules,
  });

  int refreshes = 0;

  @override
  Future<Failure?> refreshAll() {
    refreshes++;
    return super.refreshAll();
  }
}

void main() {
  late AppDatabase db;
  late OrganizationsLocalCache cache;
  late MockOrganizationsRemote remote;
  late MockSchedulesRemote schedulesRemote;
  late FakeSession session;
  late StreamController<BackendChange> changes;
  late OrganizationsSyncCoordinator coordinator;

  const orgA = Organization(id: 'oa', name: 'Alpha');
  const orgB = Organization(id: 'ob', name: 'Beta');

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 80));

  void stubRemoteFor(List<Organization> orgs) {
    when(() => remote.myOrganizations(includeArchived: true))
        .thenAnswer((_) async => orgs);
    when(() => remote.fetchMyMemberships()).thenAnswer((_) async => []);
    when(() => remote.fetchMyInvitations()).thenAnswer((_) async => []);
    when(() => remote.fetchNotifications()).thenAnswer((_) async => []);
    when(() => remote.fetchMembers(any())).thenAnswer((_) async => []);
    when(() => remote.fetchBands(any())).thenAnswer((_) async => []);
    when(() => remote.fetchBandMembers(any())).thenAnswer((_) async => []);
    when(() => remote.fetchInvitations(any())).thenAnswer((_) async => []);
    when(() => remote.fetchArchiveRequest(any())).thenAnswer((_) async => null);
    when(() => remote.fetchInviteLinks(any())).thenAnswer((_) async => []);
    when(() => schedulesRemote.fetchEvents(any())).thenAnswer((_) async => []);
    when(() => schedulesRemote.fetchSchedules(any()))
        .thenAnswer((_) async => []);
    when(() => schedulesRemote.fetchAssignments(any()))
        .thenAnswer((_) async => []);
    when(() => schedulesRemote.fetchAbsences(any()))
        .thenAnswer((_) async => []);
  }

  setUp(() {
    db = newMemoryDb();
    session = FakeSession('a');
    cache = newCache(db, session);
    remote = MockOrganizationsRemote();
    schedulesRemote = MockSchedulesRemote();
    changes = StreamController<BackendChange>.broadcast();
    when(() => remote.changes()).thenAnswer((_) => changes.stream);
    stubRemoteFor([orgA]);
    coordinator = OrganizationsSyncCoordinator(
      session: session,
      cache: cache,
      remote: remote,
      organizations: OrganizationRepositoryImpl(
        remote: remote,
        cache: cache,
        session: session,
      ),
      schedules: ScheduleRepositoryImpl(
        remote: schedulesRemote,
        cache: cache,
        session: session,
      ),
    );
  });
  tearDown(() async {
    await coordinator.stop();
    await changes.close();
    await db.close();
  });

  Future<List<String>> orgIds(String account) async => (await cache.read(
    account,
    CacheKind.organization,
    Organization.fromJson,
  )).map((o) => o.id).toList()..sort();

  group('account changes', () {
    test(
      'start clears every other account and refreshes the current one',
      () async {
        await cache.upsert(
          'stale',
          CacheKind.organization,
          'zz',
          const Organization(id: 'zz', name: 'Z').toJson(),
        );
        await coordinator.start();
        expect(await orgIds('stale'), isEmpty);
        expect(await orgIds('a'), ['oa']);
      },
    );

    test('switching account clears the previous account cache', () async {
      await coordinator.start();
      expect(await orgIds('a'), ['oa']);

      stubRemoteFor([orgB]);
      session.signIn('b');
      await settle();

      expect(await orgIds('a'), isEmpty);
      expect(await orgIds('b'), ['ob']);
    });

    test('signing out clears the cache', () async {
      await coordinator.start();
      session.signIn(null);
      await settle();
      expect(await orgIds('a'), isEmpty);
    });
  });

  test(
    'a deactivated-account realtime error signs out and clears the cache',
    () async {
      await coordinator.start();
      expect(await orgIds('a'), ['oa']);
      changes.addError(
        BackendErrorCode.accountDeactivated.failure(message: 'x'),
      );
      await settle();
      expect(session.userId, isNull);
      expect(await orgIds('a'), isEmpty);
    },
  );

  group('realtime', () {
    setUp(() async {
      await coordinator.start();
    });

    test(
      'calendar events and assignments are applied, updated and removed',
      () async {
        final eventRow = {
          'id': 'e1',
          'organization_id': 'oa',
          'title': 'Sunday',
          'date_time': '2026-11-15T09:00:00+00:00',
        };
        changes.add(
          BackendChange(
            table: 'calendar_events',
            type: BackendChangeType.insert,
            record: eventRow,
          ),
        );
        await settle();
        changes.add(
          BackendChange(
            table: 'calendar_events',
            type: BackendChangeType.update,
            record: {...eventRow, 'title': 'Sunday service'},
          ),
        );
        changes.add(
          const BackendChange(
            table: 'event_assignments',
            type: BackendChangeType.insert,
            record: {
              'id': 'a1',
              'organization_id': 'oa',
              'event_id': 'e1',
              'instrument': 'piano',
              'member_id': 'm1',
            },
          ),
        );
        await settle();

        final events = await cache.read(
          'a',
          CacheKind.event,
          CalendarEvent.fromJson,
        );
        expect(events.single.title, 'Sunday service');
        expect(
          await cache.read('a', CacheKind.assignment, EventAssignment.fromJson),
          hasLength(1),
        );

        changes.add(
          const BackendChange(
            table: 'event_assignments',
            type: BackendChangeType.delete,
            oldRecord: {'id': 'a1'},
          ),
        );
        changes.add(
          const BackendChange(
            table: 'calendar_events',
            type: BackendChangeType.delete,
            oldRecord: {'id': 'e1'},
          ),
        );
        await settle();
        expect(
          await cache.read('a', CacheKind.event, CalendarEvent.fromJson),
          isEmpty,
        );
        expect(
          await cache.read('a', CacheKind.assignment, EventAssignment.fromJson),
          isEmpty,
        );
      },
    );

    test(
      'events of an organization the user does not belong to are ignored',
      () async {
        changes.add(
          const BackendChange(
            table: 'calendar_events',
            type: BackendChangeType.insert,
            record: {
              'id': 'e9',
              'organization_id': 'other',
              'title': 'x',
              'date_time': '2026-11-15T09:00:00Z',
            },
          ),
        );
        await settle();
        expect(
          await cache.read('a', CacheKind.event, CalendarEvent.fromJson),
          isEmpty,
        );
      },
    );

    test('a notification arrives and an invitation for me is cached', () async {
      changes.add(
        const BackendChange(
          table: 'notifications',
          type: BackendChangeType.insert,
          record: {
            'id': 'n1',
            'recipient_id': 'a',
            'type': 'invitation',
            'payload': {'x': 1},
          },
        ),
      );
      changes.add(
        const BackendChange(
          table: 'invitations',
          type: BackendChangeType.insert,
          record: {
            'id': 'i1',
            'organization_id': 'oa',
            'invited_user_id': 'a',
            'status': 'pending',
          },
        ),
      );
      await settle();

      final notes = await cache.read(
        'a',
        CacheKind.notification,
        AppNotification.fromJson,
      );
      expect(notes.single.type, NotificationType.invitation);
      final mine = await cache.read(
        'a',
        CacheKind.myInvitation,
        Invitation.fromJson,
      );
      expect(mine.single.organizationName, 'Alpha');
    });

    test('member insert is cached with the profile kept on update', () async {
      await cache.upsert(
        'a',
        CacheKind.member,
        'm1',
        const OrganizationMember(
          id: 'm1',
          organizationId: 'oa',
          userId: 'u1',
          username: 'jane',
          displayName: 'Jane',
        ).toJson(),
        scopeId: 'oa',
      );
      changes.add(
        const BackendChange(
          table: 'organization_members',
          type: BackendChangeType.update,
          record: {
            'id': 'm1',
            'organization_id': 'oa',
            'user_id': 'u1',
            'role': 'admin',
          },
        ),
      );
      await settle();
      final members = await cache.read(
        'a',
        CacheKind.member,
        OrganizationMember.fromJson,
      );
      expect(members.single.role, OrganizationRole.admin);
      expect(members.single.displayName, 'Jane');
    });

    test(
      'my own membership deleted: the organization leaves the cache',
      () async {
        await cache.upsert(
          'a',
          CacheKind.member,
          'mine',
          const OrganizationMember(
            id: 'mine',
            organizationId: 'oa',
            userId: 'a',
          ).toJson(),
          scopeId: 'oa',
        );
        stubRemoteFor([]); // the server no longer lists oa
        changes.add(
          const BackendChange(
            table: 'organization_members',
            type: BackendChangeType.delete,
            oldRecord: {'id': 'mine'},
          ),
        );
        await settle();
        expect(await orgIds('a'), isEmpty);
      },
    );

    test(
      'resync after a reconnect refreshes everything without duplicates',
      () async {
        when(() => schedulesRemote.fetchEvents('oa')).thenAnswer(
          (_) async => [
            CalendarEvent(
              id: 'e1',
              organizationId: 'oa',
              title: 'Sunday',
              dateTime: DateTime.utc(2026, 11, 15),
            ),
          ],
        );
        changes.add(const BackendChange.resync());
        await settle();
        changes.add(const BackendChange.resync());
        await settle();

        expect(await orgIds('a'), ['oa']);
        expect(
          await cache.read('a', CacheKind.event, CalendarEvent.fromJson),
          hasLength(1),
        );
      },
    );
  });

  test('each refresh also caches the repertoire of every organization', () async {
    final repertoireRemote = MockRepertoireRemote();
    when(() => repertoireRemote.fetchRepertoire(any())).thenAnswer(
      (invocation) async => [
        RepertoireEntry(
          organizationId: invocation.positionalArguments.first as String,
          versionId: 'v1',
          title: 'Amazing Grace',
        ),
      ],
    );
    final withRepertoire = OrganizationsSyncCoordinator(
      session: session,
      cache: cache,
      remote: remote,
      organizations: OrganizationRepositoryImpl(
        remote: remote,
        cache: cache,
        session: session,
      ),
      schedules: ScheduleRepositoryImpl(
        remote: schedulesRemote,
        cache: cache,
        session: session,
      ),
      repertoire: OrganizationRepertoireRepositoryImpl(
        remote: repertoireRemote,
        cache: cache,
        session: session,
      ),
    );

    await withRepertoire.refreshAll();

    final cached = await cache.read(
      'a',
      CacheKind.repertoire,
      RepertoireEntry.fromJson,
      scopeId: 'oa',
    );
    expect(cached.single.title, 'Amazing Grace');
  });

  group('without a connection', () {
    const lost = SocketException('Connection refused');

    /// Waits until [reached]; the quiet tries come 1, 2 and 4 s apart.
    Future<void> until(bool Function() reached) async {
      while (!reached()) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test('offline at the second organization asks nothing more', () async {
      stubRemoteFor([orgA, orgB]);
      final asked = <String>[];
      when(() => remote.fetchMembers(any())).thenAnswer((invocation) async {
        final org = invocation.positionalArguments.first as String;
        asked.add(org);
        if (org == 'ob') throw lost;
        return [];
      });

      final failure = await coordinator.refreshAll();

      expect(failure?.errorCode, BackendErrorCode.offline);
      expect(asked, ['oa', 'ob']);
      verify(() => remote.fetchBands('oa')).called(1);
      verifyNever(() => remote.fetchBands('ob'));
      verifyNever(() => schedulesRemote.fetchEvents(any()));
    });

    test('offline in a schedule stops too', () async {
      stubRemoteFor([orgA, orgB]);
      when(() => schedulesRemote.fetchEvents(any()))
          .thenAnswer((_) async => throw lost);

      final failure = await coordinator.refreshAll();

      expect(failure?.errorCode, BackendErrorCode.offline);
      verify(() => schedulesRemote.fetchEvents(any())).called(1);
    });

    test('a permission error only costs its own step', () async {
      stubRemoteFor([orgA, orgB]);
      when(() => remote.fetchMembers(any())).thenAnswer(
        (_) async => throw BackendErrorCode.permissionDenied.failure(),
      );

      expect(await coordinator.refreshAll(), isNull);
      verify(() => remote.fetchBands(any())).called(2);
      verify(() => schedulesRemote.fetchEvents(any())).called(2);
    });

    test('the first read offline, then online with no resync: all are '
        'refreshed', () async {
      var online = false;
      when(() => remote.myOrganizations(includeArchived: true))
          .thenAnswer((_) async => online ? [orgA, orgB] : throw lost);

      var events = 0;
      when(() => schedulesRemote.fetchEvents(any())).thenAnswer((_) async {
        events++;
        return [];
      });
      await coordinator.start();
      expect(await orgIds('a'), isEmpty);

      online = true;
      await until(() => events == 2);
      expect(await orgIds('a'), ['oa', 'ob']);
    });

    test('a resync during a quiet refresh that then succeeds: the new '
        'refresh, if lost, is still repeated', () async {
      var reads = 0;
      final quiet = Completer<List<Organization>>();
      when(() => remote.myOrganizations(includeArchived: true)).thenAnswer((_) {
        reads++;
        return switch (reads) {
          // The start, and the refresh of the resync.
          1 || 3 => Future.error(lost),
          2 => quiet.future,
          _ => Future.value([orgA]),
        };
      });

      await coordinator.start();
      await until(() => reads == 2);
      changes.add(const BackendChange.resync());
      quiet.complete([orgA]);
      await until(() => reads == 4);
    });

    test('a refresh that timed out waits longer than a lost one', () async {
      var reads = 0;
      when(() => remote.myOrganizations(includeArchived: true))
          .thenAnswer((_) async {
            reads++;
            throw NoConnectionException('silent', null, true);
          });
      await coordinator.start();
      // Longer than the first wait after a lost connection.
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      expect(reads, 1);
    });

    test('a sign-out or another account drops the waiting refresh', () async {
      /// Longer than the first wait of a series: only an absence is waited for.
      Future<void> pastTheFirstWait() =>
          Future<void>.delayed(const Duration(milliseconds: 1300));
      final reads = <String?>[];
      when(() => remote.myOrganizations(includeArchived: true))
          .thenAnswer((_) async {
            reads.add(session.userId);
            if (session.userId == 'a') throw lost;
            return [orgB];
          });
      final counting = _CountingCoordinator(
        session: session,
        cache: cache,
        remote: remote,
        organizations: coordinator.organizations,
        schedules: coordinator.schedules,
      );
      addTearDown(counting.stop);

      await counting.start();
      session.signIn(null);
      await pastTheFirstWait();
      // Nobody signed in reads nothing anyway: count the refreshes themselves.
      expect(counting.refreshes, 1);

      session.signIn('a');
      await until(() => reads.length == 2);
      session.signIn('b');
      await until(() => reads.length == 3);
      await pastTheFirstWait();
      expect(reads, ['a', 'a', 'b']);
      expect(counting.refreshes, 3);
    });

    test('a resync tells first that the connection is back', () async {
      final log = <String>[];
      when(() => remote.myOrganizations(includeArchived: true))
          .thenAnswer((_) async {
            log.add('refresh');
            return [orgA];
          });
      final told = OrganizationsSyncCoordinator(
        session: session,
        cache: cache,
        remote: remote,
        organizations: coordinator.organizations,
        schedules: coordinator.schedules,
        onReconnected: () => log.add('reconnected'),
      );
      await told.applyChange(const BackendChange.resync());
      expect(log, ['reconnected', 'refresh']);
    });
  });
}
