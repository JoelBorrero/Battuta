import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/services/api_key_storage.dart';
import 'package:battuta/core/services/supabase_config_service.dart';
import 'package:battuta/features/auth/presentation/pages/create_account_page.dart';
import 'package:battuta/features/auth/presentation/pages/sign_in_page.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/features/settings/presentation/pages/settings_page.dart';
import 'package:battuta/features/settings/presentation/providers/api_key_provider.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _FakeApiKeyStorage extends ApiKeyStorage {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}

  @override
  Future<bool> containsKey(String key) async => false;
}

class _FakeSupabaseConfigService extends SupabaseConfigService {
  _FakeSupabaseConfigService() : super(storage: _FakeApiKeyStorage());
}

class _Conflicts extends Fake implements ScoreRepository {
  _Conflicts(this.count);

  final int count;

  @override
  Stream<int> watchConflictCount() => Stream.value(count);
}

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildTestApp({String? locale, int conflicts = 0}) {
    return ProviderScope(
      overrides: [
        if (conflicts > 0)
          scoreRepositoryProvider.overrideWithValue(_Conflicts(conflicts)),
        apiKeyStorageProvider.overrideWithValue(_FakeApiKeyStorage()),
        supabaseConfigServiceProvider.overrideWithValue(
          _FakeSupabaseConfigService(),
        ),
        appDatabaseProvider.overrideWithValue(db),
      ],
      child: MaterialApp(
        locale: locale == null ? null : Locale(locale),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SettingsPage(),
      ),
    );
  }

  for (final (locale, text) in [
    ('en', '2 songs have two copies of their notes'),
    ('es', '2 canciones tienen dos copias de sus notas'),
  ]) {
    testWidgets('the sync card counts the notes to decide ($locale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 4000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(buildTestApp(locale: locale, conflicts: 2));
      await tester.pumpAndSettle();

      expect(find.text(text), findsOneWidget);
    });
  }

  testWidgets(
    'SettingsPage renders Cloud Synchronization section and handles Sync Now tap',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildTestApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Verify Cloud Synchronization section
      expect(find.text('ACCOUNT AND SYNC'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      expect(
        find.text('Not signed in — Offline SQLite active'),
        findsOneWidget,
      );
      expect(find.text('Server'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('supabase_sync_status_tile')),
        findsOneWidget,
      );
      expect(find.text('Ready to sync'), findsOneWidget);
      expect(find.byKey(const ValueKey('sync_now_btn')), findsOneWidget);

      // Tap Sync Now
      await tester.tap(find.byKey(const ValueKey('sync_now_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Should handle offline state gracefully without exceptions
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Tapping the signed-out account row opens the sign-in page', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const SettingsPage()),
        GoRoute(path: AppRoutes.signIn, builder: (_, _) => const SignInPage()),
        GoRoute(
          path: AppRoutes.createAccount,
          builder: (_, _) => const CreateAccountPage(),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiKeyStorageProvider.overrideWithValue(_FakeApiKeyStorage()),
          supabaseConfigServiceProvider.overrideWithValue(
            _FakeSupabaseConfigService(),
          ),
          appDatabaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('supabase_account_tile')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('auth_email_field')), findsOneWidget);
    expect(find.byKey(const ValueKey('auth_password_field')), findsOneWidget);
  });

  testWidgets('Tapping Supabase Connection opens SupabaseConfigDialog', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(buildTestApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Scroll to make sure tile is visible
    await tester.drag(find.byType(ListView), const Offset(0, -250));
    await tester.pump();

    // Tap Supabase Connection tile
    await tester.tap(find.byKey(const ValueKey('supabase_config_tile')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // SupabaseConfigDialog should be open
    expect(find.text('Supabase Project Setup'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('supabase_config_url_field')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('supabase_config_key_field')),
      findsOneWidget,
    );

    // Dismiss dialog
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Supabase Project Setup'), findsNothing);
  });

  for (final locale in ['en', 'es']) {
    for (final scale in [1.0, 1.6]) {
      testWidgets('the sync card fits 320 pt ($locale, $scale)', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 3000);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        await tester.pumpWidget(buildTestApp(locale: locale));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(tester.takeException(), isNull);
        if (scale > 1) {
          // The button moved below, so the text keeps a readable width.
          final title = lookupAppLocalizations(Locale(locale)).readyToSync;
          final column = find
              .ancestor(of: find.text(title), matching: find.byType(Column))
              .first;
          expect(tester.getSize(column).width, greaterThan(150));
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      });
    }
  }

  for (final locale in ['en', 'es']) {
    testWidgets('the sync button stays beside the text at 360 pt ($locale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildTestApp(locale: locale));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull);
      final title = lookupAppLocalizations(Locale(locale)).readyToSync;
      final column = tester.getRect(
        find
            .ancestor(of: find.text(title), matching: find.byType(Column))
            .first,
      );
      final button = tester.getRect(find.byKey(const ValueKey('sync_now_btn')));
      expect(button.left, greaterThanOrEqualTo(column.right));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
