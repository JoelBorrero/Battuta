/// The messages for a gone account and an ended session in the whole app, on a
/// narrow screen with large text.
library;

import 'dart:io';

import 'package:battuta/app/routes/app_router.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/app_harness.dart';
import '../../../support/fake_account_session.dart';
import '../../../support/fake_auth_repository.dart';

void main() {
  // The test font's square glyphs are far wider than real ones, and overflow
  // the wordmark here: measure with a real font, the one Flutter ships.
  setUpAll(() async {
    final bytes = File(
      '${Platform.environment['FLUTTER_ROOT']}'
      '/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    ).readAsBytesSync();
    await (FontLoader(
      'SF Pro Display',
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  });

  Future<void> pumpApp(WidgetTester tester, AppHarness h) async {
    tester.view.physicalSize = const Size(1024, 2048);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
  }

  ProviderContainer container(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

  for (final (notice, english, spanish) in [
    (
      AccountNotice.gone,
      'This account no longer exists, so you were signed out. Its songs are '
          "still stored on this device, but they can't be opened.",
      'Esta cuenta ya no existe, por eso se cerró la sesión. Sus canciones '
          'siguen guardadas en este dispositivo, pero no se pueden abrir.',
    ),
    (
      AccountNotice.sessionEnded,
      'Your session ended. Sign in again.',
      'Tu sesión terminó. Vuelve a iniciar sesión.',
    ),
  ]) {
    for (final (language, text) in [('en', english), ('es', spanish)]) {
      testWidgets(
        'the ${notice.name} message fits 320 pt at 160% text ($language, '
        'dark), and continuing offline lists none of the old songs',
        (tester) async {
          tester.platformDispatcher
            ..localesTestValue = [Locale(language)]
            ..textScaleFactorTestValue = 1.6
            ..platformBrightnessTestValue = Brightness.dark;
          addTearDown(tester.platformDispatcher.clearAllTestValues);
          final session = FakeAccountSession('u-me');
          final h = AppHarness(
            auth: FakeAuthRepository(
              user: const AuthUser(id: 'u-me', email: 'me@example.com'),
            ),
            // The song list asks the session whose songs to show.
            overrides: [accountSessionProvider.overrideWithValue(session)],
          );
          addTearDown(h.dispose);
          for (final (title, account) in [
            ('Old account song', 'u-me'),
            ('Device song', null),
          ]) {
            await h.db
                .into(h.db.songs)
                .insert(
                  SongsCompanion.insert(
                    id: title,
                    title: title,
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
          await pumpApp(tester, h);
          expect(find.text('Old account song'), findsOneWidget);
          tester.view.physicalSize = const Size(320, 700);
          await tester.pumpAndSettle();

          container(tester).read(accountNoticeProvider.notifier).show(notice);
          session.signInAs(null);
          h.auth.emit(null);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.text(text), findsOneWidget);

          final signIn = find.byKey(const ValueKey('welcome_sign_in_btn'));
          await tester.ensureVisible(signIn);
          await tester.tap(signIn);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(ValueKey('auth_${notice.name}_message')),
            findsOneWidget,
          );

          container(tester).read(appRouterProvider).pop();
          await tester.pumpAndSettle();
          final offline = find.byKey(
            const ValueKey('welcome_continue_offline_btn'),
          );
          await tester.ensureVisible(offline);
          await tester.tap(offline);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(container(tester).read(accountNoticeProvider), isNull);
          expect(find.text('Device song'), findsOneWidget);
          expect(find.text('Old account song'), findsNothing);
        },
      );
    }
  }
}
