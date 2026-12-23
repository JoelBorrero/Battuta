import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/domain/entities/user_profile.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/organizations/data/schedule_repository_impl.dart';
import 'package:battuta/features/organizations/domain/entities/organization.dart';
import 'package:battuta/features/organizations/domain/entities/schedule.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_profile_providers.dart';
import 'package:battuta/features/profile/presentation/pages/profile_page.dart';
import 'package:battuta/features/profile/presentation/providers/photo_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/team/presentation/providers/calendar_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';

import '../../../support/fake_auth_repository.dart';
import '../../../support/fake_organization_repository.dart';
import '../../../support/fake_profile_image_picker.dart';
import '../../../support/profile_harness.dart';
import '../../../support/team_fixtures.dart';
import '../../organizations/data/test_support.dart';

void main() {
  late FakeAuthRepository auth;

  setUp(() {
    auth = FakeAuthRepository(
      user: const AuthUser(id: 'u-me', email: 'maria@example.com'),
      profile: const UserProfile(
        id: 'u-me',
        username: 'maria_l',
        displayName: 'Maria Lopez',
      ),
    );
  });

  FakeOrganizationRepository repo() => FakeOrganizationRepository(
    organizations: [
      org('org-1', 'Grace Church'),
      org('org-2', 'Youth Band', role: OrganizationRole.member),
    ],
    members: [
      member(
        'm1',
        'u-me',
        'Maria Lopez',
        instruments: ['keys', 'leadVocal', 'theremin'],
      ),
      member(
        'm2',
        'u-me',
        'Maria Lopez',
        orgId: 'org-2',
        role: OrganizationRole.member,
      ),
      member('m3', 'u-other', 'Other Person'),
    ],
  );

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    FakeOrganizationRepository? organizations,
    List<Override> overrides = const [],
    double width = 800,
  }) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      profileApp(
        auth: auth,
        organizations: organizations ?? repo(),
        overrides: overrides,
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(ProfilePage)));
  }

  Finder byKey(String key) => find.byKey(ValueKey(key));

  Future<void> openMenu(WidgetTester tester, String orgId) async {
    await tester.ensureVisible(byKey('profile_org_menu_$orgId'));
    await tester.tap(byKey('profile_org_menu_$orgId'));
    await tester.pumpAndSettle();
  }

  group('header', () {
    testWidgets('shows initials, name, username and email', (tester) async {
      await pump(tester);

      expect(find.text('ML'), findsOneWidget);
      expect(find.text('Maria Lopez'), findsOneWidget);
      expect(find.text('@maria_l · maria@example.com'), findsOneWidget);
    });

    testWidgets('instrument chips are the union across organizations', (
      tester,
    ) async {
      await pump(tester);

      final chips = byKey('profile_instruments');
      expect(chips, findsOneWidget);
      expect(
        find.descendant(of: chips, matching: find.text('Keys / Piano')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: chips, matching: find.text('Lead Vocalist')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: chips, matching: find.text('theremin')),
        findsOneWidget,
      );
    });

    testWidgets('stat tiles count organizations, versions and upcoming', (
      tester,
    ) async {
      await pump(tester);

      Finder value(String key) =>
          find.descendant(of: byKey(key), matching: find.byType(Text));
      expect(
        tester.widget<Text>(value('profile_stat_organizations').first).data,
        '2',
      );
      expect(
        tester.widget<Text>(value('profile_stat_versions').first).data,
        '0',
      );
      expect(
        tester.widget<Text>(value('profile_stat_upcoming').first).data,
        '0',
      );
    });

    testWidgets('two short instrument chips share a row at 390 pt', (
      tester,
    ) async {
      final organizations = FakeOrganizationRepository(
        organizations: [org('org-1', 'Grace Church')],
        members: [
          member('m1', 'u-me', 'Maria Lopez', instruments: ['oud', 'kazoo']),
        ],
      );
      await pump(tester, organizations: organizations, width: 390);

      final chips = byKey('profile_instruments');
      Offset chip(String label) => tester.getTopLeft(
        find.descendant(of: chips, matching: find.text(label)),
      );
      expect(chip('kazoo').dy, chip('oud').dy);
    });

    testWidgets('an organization without a logo shows its initials', (
      tester,
    ) async {
      await pump(tester);

      expect(find.text('GC'), findsOneWidget);
      expect(find.text('YB'), findsOneWidget);
    });

    testWidgets('the deactivate hint points at the menu', (tester) async {
      await pump(tester);
      await tester.ensureVisible(byKey('profile_sign_out_btn'));

      expect(
        find.text('Deactivate account is in the ⋮ menu above'),
        findsOneWidget,
      );
    });

    testWidgets('app settings row opens the settings tab', (tester) async {
      await pump(tester);

      await tester.ensureVisible(byKey('profile_app_settings_row'));
      await tester.tap(byKey('profile_app_settings_row'));
      await tester.pumpAndSettle();

      expect(find.text('app settings page'), findsOneWidget);
    });

    testWidgets('without a loaded profile: falls back to the email, no edit', (
      tester,
    ) async {
      auth.profile = null;
      await pump(tester);

      expect(byKey('profile_name'), findsOneWidget);
      expect(
        tester.widget<Text>(byKey('profile_name')).data,
        'maria@example.com',
      );
      expect(
        tester.widget<Text>(byKey('profile_handle')).data,
        'maria@example.com',
      );
      expect(
        tester.widget<OutlinedButton>(byKey('profile_edit_btn')).onPressed,
        isNull,
      );
      expect(byKey('profile_edit_hint'), findsOneWidget);
    });
  });

  group('profile photo', () {
    late FakePicker picker;

    setUp(() => picker = FakePicker()..result = pixel);

    List<Override> withPicker() => [
      profileImagePickerProvider.overrideWithValue(picker),
    ];

    testWidgets('the camera button opens the sheet; saving shows the photo', (
      tester,
    ) async {
      await pump(tester, overrides: withPicker());

      await tester.tap(byKey('profile_photo_btn'));
      await tester.pumpAndSettle();
      expect(find.text('Profile photo'), findsOneWidget);
      // No photo yet: nothing to remove.
      expect(byKey('photo_remove_btn'), findsNothing);

      await tester.tap(byKey('photo_choose_btn'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('photo_save_btn'));
      await tester.pumpAndSettle();

      expect(auth.calls, contains('setAvatar:${pixel.length}'));
      expect(auth.profile?.avatarPath, 'u-me/new.jpg');
      expect(find.text('Photo updated'), findsOneWidget);
    });

    testWidgets('tapping the avatar opens the sheet too', (tester) async {
      await pump(tester, overrides: withPicker());

      await tester.tap(byKey('profile_photo'));
      await tester.pumpAndSettle();

      expect(find.text('Profile photo'), findsOneWidget);
    });

    testWidgets('remove clears the photo', (tester) async {
      auth.profile = const UserProfile(
        id: 'u-me',
        username: 'maria_l',
        displayName: 'Maria Lopez',
        avatarPath: 'u-me/old.jpg',
      );
      await pump(tester, overrides: withPicker());

      await tester.tap(byKey('profile_photo_btn'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('photo_remove_btn'));
      await tester.pumpAndSettle();

      expect(auth.calls, contains('removeAvatar'));
      expect(auth.profile?.avatarPath, isNull);
      expect(find.text('Photo removed'), findsOneWidget);
    });

    testWidgets('a failed upload keeps the old photo and says why', (
      tester,
    ) async {
      auth.profile = const UserProfile(
        id: 'u-me',
        username: 'maria_l',
        displayName: 'Maria Lopez',
        avatarPath: 'u-me/old.jpg',
      );
      auth.avatarError = BackendErrorCode.offline.failure();
      await pump(tester, overrides: withPicker());

      await tester.tap(byKey('profile_photo_btn'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('photo_choose_btn'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('photo_save_btn'));
      await tester.pumpAndSettle();

      expect(byKey('photo_sheet_error'), findsOneWidget);
      expect(auth.profile?.avatarPath, 'u-me/old.jpg');
      expect(find.text('Photo updated'), findsNothing);
    });

    testWidgets('the camera button is at least 44 px', (tester) async {
      await pump(tester);
      final size = tester.getSize(byKey('profile_photo_btn'));
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
    });
  });

  group('edit profile', () {
    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(byKey('profile_edit_btn'));
      await tester.pumpAndSettle();
    }

    testWidgets('saves the name and a free username, and the page updates', (
      tester,
    ) async {
      await pump(tester);
      await openSheet(tester);

      await tester.enterText(byKey('profile_name_field'), 'Maria L. Perez');
      await tester.enterText(byKey('profile_username_field'), 'Maria_P');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.text('Username is available'), findsOneWidget);

      await tester.tap(byKey('profile_save_btn'));
      await tester.pumpAndSettle();

      expect(auth.calls, contains('updateProfile:Maria L. Perez:maria_p'));
      expect(byKey('profile_save_btn'), findsNothing);
      expect(find.text('Profile updated'), findsOneWidget);
      expect(find.text('Maria L. Perez'), findsOneWidget);
      expect(find.text('@maria_p · maria@example.com'), findsOneWidget);
    });

    testWidgets('my current username counts as available (no lookup)', (
      tester,
    ) async {
      await pump(tester);
      await openSheet(tester);

      await tester.enterText(byKey('profile_username_field'), 'MARIA_L');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      expect(find.text('Username is available'), findsOneWidget);
      expect(auth.calls.where((c) => c.startsWith('available')), isEmpty);
    });

    testWidgets('a taken username is flagged live and cannot be saved', (
      tester,
    ) async {
      auth.takenUsernames = {'raul'};
      await pump(tester);
      await openSheet(tester);

      await tester.enterText(byKey('profile_username_field'), 'raul');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.text('That username is already taken.'), findsOneWidget);

      await tester.tap(byKey('profile_save_btn'));
      await tester.pumpAndSettle();
      expect(auth.calls.where((c) => c.startsWith('updateProfile')), isEmpty);
      expect(byKey('profile_save_btn'), findsOneWidget);
    });

    testWidgets('a unique violation on save shows on the field', (
      tester,
    ) async {
      auth.updateProfileError = BackendErrorCode.usernameTaken.failure();
      await pump(tester);
      await openSheet(tester);

      await tester.enterText(byKey('profile_username_field'), 'raul');
      await tester.tap(byKey('profile_save_btn'));
      await tester.pumpAndSettle();

      expect(find.text('That username is already taken.'), findsOneWidget);
      expect(byKey('profile_save_btn'), findsOneWidget);
    });

    testWidgets('offline keeps the form open with the offline message', (
      tester,
    ) async {
      auth.updateProfileError = BackendErrorCode.offline.failure();
      await pump(tester);
      await openSheet(tester);

      await tester.enterText(byKey('profile_name_field'), 'Maria Perez');
      await tester.tap(byKey('profile_save_btn'));
      await tester.pumpAndSettle();

      expect(byKey('profile_edit_error'), findsOneWidget);
      expect(find.textContaining('offline'), findsOneWidget);
      expect(byKey('profile_save_btn'), findsOneWidget);
      expect(find.text('Maria Lopez'), findsOneWidget);
    });

    testWidgets('rejects an empty name and a malformed username', (
      tester,
    ) async {
      await pump(tester);
      await openSheet(tester);

      await tester.enterText(byKey('profile_name_field'), '   ');
      await tester.tap(byKey('profile_save_btn'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a name of up to 80 characters.'), findsOneWidget);

      await tester.enterText(byKey('profile_name_field'), 'Maria');
      await tester.enterText(byKey('profile_username_field'), 'no');
      await tester.tap(byKey('profile_save_btn'));
      await tester.pumpAndSettle();
      expect(byKey('profile_edit_error'), findsOneWidget);
      expect(auth.calls.where((c) => c.startsWith('updateProfile')), isEmpty);
    });
  });

  group('my organizations', () {
    testWidgets('lists every organization with role and my instruments', (
      tester,
    ) async {
      await pump(tester);

      expect(find.text('Grace Church'), findsOneWidget);
      expect(find.text('Youth Band'), findsOneWidget);
      expect(find.text('ADMIN'), findsOneWidget);
      expect(find.text('MEMBER'), findsOneWidget);
      // Known roles by name, unknown instruments as stored.
      expect(
        find.text('Keys / Piano · Lead Vocalist · theremin'),
        findsOneWidget,
      );
      expect(find.text('No instruments yet'), findsOneWidget);
    });

    testWidgets('tapping a card opens the organization profile', (
      tester,
    ) async {
      await pump(tester);

      await tester.tap(byKey('profile_org_org-2'));
      await tester.pumpAndSettle();

      expect(byKey('org_profile_name'), findsOneWidget);
      expect(tester.widget<Text>(byKey('org_profile_name')).data, 'Youth Band');
    });

    testWidgets('the menu switches the active organization', (tester) async {
      final container = await pump(tester);
      expect(container.read(activeOrganizationProvider)?.id, 'org-1');

      await openMenu(tester, 'org-2');
      await tester.tap(find.text('Switch to this organization'));
      await tester.pumpAndSettle();

      expect(container.read(activeOrganizationProvider)?.id, 'org-2');
    });

    testWidgets('the active organization has no switch item', (tester) async {
      await pump(tester);

      await openMenu(tester, 'org-1');
      final disabled = find.byWidgetPredicate(
        (w) => w is PopupMenuItem && !w.enabled,
      );
      expect(
        find.descendant(
          of: disabled,
          matching: find.text('Switch to this organization'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('edit my instruments saves the chips and keeps unknown ones', (
      tester,
    ) async {
      final organizations = repo();
      await pump(tester, organizations: organizations);

      await openMenu(tester, 'org-1');
      await tester.tap(find.text('Edit my instruments'));
      await tester.pumpAndSettle();
      expect(find.text('My instruments in Grace Church'), findsOneWidget);

      await tester.tap(byKey('instrument_chip_keys'));
      await tester.tap(byKey('instrument_chip_drums'));
      await tester.tap(byKey('instruments_save_btn'));
      await tester.pumpAndSettle();

      expect(
        organizations.calls,
        contains(
          'updateMusicianProfile:m1:leadVocal,drums,theremin:null:null:null',
        ),
      );
      expect(find.text('Instruments updated'), findsOneWidget);
      expect(
        find.text('Lead Vocalist · Drums / Percussion · theremin'),
        findsOneWidget,
      );
      expect(find.text('Keys / Piano'), findsNothing);
    });

    testWidgets('a failed instruments save keeps the sheet open', (
      tester,
    ) async {
      final organizations = repo();
      await pump(tester, organizations: organizations);

      await openMenu(tester, 'org-1');
      await tester.tap(find.text('Edit my instruments'));
      await tester.pumpAndSettle();
      organizations.nextFailure = BackendErrorCode.offline.failure();
      await tester.tap(byKey('instruments_save_btn'));
      await tester.pumpAndSettle();

      expect(byKey('instruments_error'), findsOneWidget);
      expect(byKey('instruments_save_btn'), findsOneWidget);
    });

    testWidgets('admins open the organization settings and cannot leave', (
      tester,
    ) async {
      await pump(tester);

      await openMenu(tester, 'org-1');
      expect(byKey('profile_leave_hint_org-1'), findsOneWidget);
      await tester.tap(find.text('Leave organization'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(byKey('confirm_leave_org_btn'), findsNothing);

      await tester.tap(find.text('Organization settings'));
      await tester.pumpAndSettle();
      expect(find.text('settings of org-1'), findsOneWidget);
    });

    testWidgets('members have no organization settings item', (tester) async {
      await pump(tester);

      await openMenu(tester, 'org-2');
      expect(find.text('Organization settings'), findsNothing);
      expect(byKey('profile_leave_hint_org-2'), findsNothing);
    });

    testWidgets('a member leaves after confirming', (tester) async {
      final organizations = repo();
      await pump(tester, organizations: organizations);

      await openMenu(tester, 'org-2');
      await tester.tap(find.text('Leave organization'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('confirm_leave_org_btn'));
      await tester.pumpAndSettle();

      expect(organizations.calls, contains('leaveOrganization:org-2'));
      expect(find.text('Youth Band'), findsNothing);
      expect(find.text('Grace Church'), findsOneWidget);
    });

    testWidgets('cancelling the leave changes nothing', (tester) async {
      final organizations = repo();
      await pump(tester, organizations: organizations);

      await openMenu(tester, 'org-2');
      await tester.tap(find.text('Leave organization'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(organizations.calls, isEmpty);
      expect(find.text('Youth Band'), findsOneWidget);
    });

    testWidgets('a failed leave (offline) is reported', (tester) async {
      final organizations = repo();
      await pump(tester, organizations: organizations);

      await openMenu(tester, 'org-2');
      await tester.tap(find.text('Leave organization'));
      await tester.pumpAndSettle();
      organizations.nextFailure = BackendErrorCode.offline.failure();
      await tester.tap(byKey('confirm_leave_org_btn'));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Youth Band'), findsOneWidget);
    });

    testWidgets('an organization that disappears leaves the list', (
      tester,
    ) async {
      final organizations = repo();
      await pump(tester, organizations: organizations);

      await organizations.leaveOrganization('org-2');
      await tester.pumpAndSettle();

      expect(find.text('Youth Band'), findsNothing);
    });

    testWidgets('no organizations: empty state with the join action', (
      tester,
    ) async {
      await pump(tester, organizations: FakeOrganizationRepository());

      expect(byKey('profile_no_organizations'), findsOneWidget);
      expect(find.text('No organization yet'), findsOneWidget);
      expect(byKey('profile_join_org_btn'), findsOneWidget);
    });
  });

  group('account actions', () {
    testWidgets('sign out ends the session and returns to the app', (
      tester,
    ) async {
      await pump(tester);

      await tester.ensureVisible(byKey('profile_sign_out_btn'));
      await tester.tap(byKey('profile_sign_out_btn'));
      await tester.pumpAndSettle();

      expect(auth.calls, contains('signOut'));
      expect(find.text('tab page'), findsOneWidget);
      expect(byKey('profile_sign_out_btn'), findsNothing);
    });

    Future<void> startDeactivation(WidgetTester tester) async {
      await tester.tap(byKey('profile_menu_btn'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('profile_deactivate_item'));
      await tester.pumpAndSettle();
    }

    testWidgets('deactivating needs the typed username', (tester) async {
      final container = await pump(tester);

      await startDeactivation(tester);
      expect(find.text('Deactivate account?'), findsOneWidget);
      expect(find.textContaining('Type maria_l to confirm'), findsOneWidget);

      FilledButton confirm() =>
          tester.widget<FilledButton>(byKey('deactivate_confirm_btn'));
      expect(confirm().onPressed, isNull);

      await tester.enterText(byKey('deactivate_confirm_field'), 'wrong');
      await tester.pump();
      expect(confirm().onPressed, isNull);

      await tester.enterText(byKey('deactivate_confirm_field'), 'maria_l');
      await tester.pump();
      expect(confirm().onPressed, isNotNull);

      await tester.tap(byKey('deactivate_confirm_btn'));
      await tester.pumpAndSettle();

      expect(auth.deactivated, isTrue);
      expect(container.read(accountNoticeProvider), AccountNotice.deactivated);
    });

    testWidgets('cancelling the deactivation changes nothing', (tester) async {
      await pump(tester);

      await startDeactivation(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(auth.deactivated, isFalse);
      expect(auth.user, isNotNull);
    });

    testWidgets('a failed deactivation (offline) is reported', (tester) async {
      auth = _FailingDeactivation(auth.user, auth.profile);
      await pump(tester);

      await startDeactivation(tester);
      await tester.enterText(byKey('deactivate_confirm_field'), 'maria_l');
      await tester.pump();
      await tester.tap(byKey('deactivate_confirm_btn'));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(auth.user, isNotNull);
    });

    testWidgets('does not crash when the user disappears', (tester) async {
      await pump(tester);

      auth.emit(null);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });

  group('counts', () {
    Finder valueOf(String key) =>
        find.descendant(of: byKey(key), matching: find.byType(Text)).first;

    String shown(WidgetTester tester, String key) =>
        tester.widget<Text>(valueOf(key)).data!;

    /// The database reads of the providers run between frames.
    Future<void> settle(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
    }

    testWidgets('upcoming adds up every organization, whichever is active', (
      tester,
    ) async {
      // Not closed: `close` never returns under the test's fake clock once a
      // stream was open. The database is in memory.
      final db = newMemoryDb();
      final session = FakeSession('u-me');
      final cache = newCache(db, session);
      // Offline: every refresh fails, the downloaded calendars stay.
      final remote = MockSchedulesRemote();
      final offline = BackendErrorCode.offline.failure();
      when(() => remote.fetchEvents(any())).thenThrow(offline);
      when(() => remote.fetchSchedules(any())).thenThrow(offline);
      when(() => remote.fetchAssignments(any())).thenThrow(offline);
      when(() => remote.fetchAbsences(any())).thenThrow(offline);
      final schedules = ScheduleRepositoryImpl(
        remote: remote,
        cache: cache,
        session: session,
      );

      Future<void> service(
        String id,
        String organizationId,
        DateTime at, {
        String memberId = '',
        AssignmentResponse response = AssignmentResponse.pending,
      }) async {
        await cache.upsert(
          'u-me',
          CacheKind.event,
          id,
          CalendarEvent(
            id: id,
            organizationId: organizationId,
            title: id,
            dateTime: at,
          ).toJson(),
          scopeId: organizationId,
        );
        await cache.upsert(
          'u-me',
          CacheKind.assignment,
          'a-$id',
          EventAssignment(
            id: 'a-$id',
            organizationId: organizationId,
            eventId: id,
            instrument: 'keys',
            memberId: memberId,
            response: response,
          ).toJson(),
          scopeId: organizationId,
        );
      }

      // Today is 2026-12-22, 15:00.
      await service(
        'earlier-today',
        'org-1',
        DateTime(2026, 12, 22, 9),
        memberId: 'm1',
      );
      await service(
        'yesterday',
        'org-1',
        DateTime(2026, 12, 21, 9),
        memberId: 'm1',
      );
      await service(
        'declined',
        'org-2',
        DateTime(2027, 1, 3, 9),
        memberId: 'm2',
        response: AssignmentResponse.declined,
      );
      await service(
        'next-week',
        'org-2',
        DateTime(2026, 12, 29, 9),
        memberId: 'm2',
      );
      await service(
        'not-me',
        'org-2',
        DateTime(2026, 12, 30, 9),
        memberId: 'm9',
      );
      await service(
        'archived',
        'org-3',
        DateTime(2026, 12, 30, 9),
        memberId: 'm3',
      );

      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        profileApp(
          auth: auth,
          organizations: FakeOrganizationRepository(
            organizations: [
              org('org-1', 'Grace Church'),
              org('org-2', 'Youth Band', role: OrganizationRole.member),
              org('org-3', 'Old Choir', archivedAt: DateTime(2026)),
            ],
            members: [
              member('m1', 'u-me', 'Maria Lopez'),
              member('m2', 'u-me', 'Maria Lopez', orgId: 'org-2'),
              member('m3', 'u-me', 'Maria Lopez', orgId: 'org-3'),
            ],
          ),
          schedules: schedules,
          overrides: [
            calendarClockProvider.overrideWithValue(
              () => DateTime(2026, 12, 22, 15),
            ),
          ],
        ),
      );
      await settle(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ProfilePage)),
      );

      expect(shown(tester, 'profile_stat_upcoming'), '3');
      await container
          .read(activeOrganizationSelectionProvider.notifier)
          .select('org-2');
      await settle(tester);
      expect(container.read(activeOrganizationIdProvider), 'org-2');
      expect(shown(tester, 'profile_stat_upcoming'), '3');

      // The page is left: its calendars are let go.
      expect(container.exists(organizationServicesProvider('org-1')), isTrue);
      GoRouter.of(tester.element(find.byType(ProfilePage)))
          .go(AppRoutes.initial);
      await settle(tester);
      for (final id in ['org-1', 'org-2']) {
        expect(container.exists(organizationServicesProvider(id)), isFalse);
      }

      await tester.pumpWidget(const SizedBox());
      // Drift closes a stream on a zero timer.
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('versions counts mine that reached the server', (tester) async {
      // Not closed: `close` never returns under the test's fake clock once a
      // stream was open. The database is in memory.
      final db = newMemoryDb();
      final songs = DriftSongRepository(db, session: FakeSession('u-me'));

      Future<void> song(
        String id, {
        bool uploaded = false,
        SongsCompanion also = const SongsCompanion(),
      }) async {
        await songs.saveSong(
          Song(
            id: id,
            title: id,
            artist: 'Artist',
            key: 'G',
            tempo: 72,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ),
        );
        await (db.update(db.songs)..where((t) => t.id.equals(id))).write(
          also.copyWith(
            remoteUpdatedAt: uploaded
                ? const Value('2026-12-01T00:00:00Z')
                : null,
          ),
        );
      }

      await song(
        'uploaded',
        uploaded: true,
        also: const SongsCompanion(isDirty: Value(false)),
      );
      await song('edited-since', uploaded: true);
      await song('never-uploaded');
      await song(
        'linked-not-uploaded',
        also: const SongsCompanion(songWorkId: Value('work-1')),
      );
      await song(
        'deleted',
        uploaded: true,
        also: SongsCompanion(deletedAt: Value(DateTime(2026))),
      );
      await song(
        'somebody-elses',
        uploaded: true,
        also: const SongsCompanion(ownerId: Value('u-x')),
      );
      await song('seed-sample');

      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        profileApp(auth: auth, organizations: repo(), songs: songs),
      );
      await settle(tester);

      expect(shown(tester, 'profile_stat_versions'), '2');

      // Its first upload counts at once.
      await (db.update(
        db.songs,
      )..where((t) => t.id.equals('never-uploaded'))).write(
        const SongsCompanion(remoteUpdatedAt: Value('2026-12-02T00:00:00Z')),
      );
      await settle(tester);
      expect(shown(tester, 'profile_stat_versions'), '3');

      // Cancels the database stream before the test ends.
      await tester.pumpWidget(const SizedBox());
      // Drift closes a stream on a zero timer.
      await tester.pump(const Duration(seconds: 1));
    });
  });
}

class _FailingDeactivation extends FakeAuthRepository {
  _FailingDeactivation(AuthUser? user, UserProfile? profile)
    : super(user: user, profile: profile);

  @override
  Future<void> deactivateAccount() async => throw StateError('offline');
}
