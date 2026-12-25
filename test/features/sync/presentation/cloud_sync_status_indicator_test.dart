/// The sync snackbar and sheet on a narrow screen with large text.
library;

import 'dart:async';
import 'dart:io';

import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/features/sync/domain/services/cloud_sync_service.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:battuta/features/sync/presentation/widgets/cloud_sync_status_indicator.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fake_auth_repository.dart';

/// Ends each sync when the test says so.
class _Service implements CloudSyncService {
  final answer = Completer<CloudSyncResult>();

  @override
  bool get isSyncing => false;

  @override
  DateTime? get lastSyncedAt => null;

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) => answer.future;

  @override
  Future<CloudSyncResult> pushLocalChanges() => answer.future;

  @override
  Future<CloudSyncResult> pullRemoteChanges({String? teamId}) => answer.future;
}

void main() {
  // The test font's glyphs are far wider than real ones: measure with a real
  // font, the one Flutter ships.
  setUpAll(() async {
    final bytes = File(
      '${Platform.environment['FLUTTER_ROOT']}'
      '/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    ).readAsBytesSync();
    await (FontLoader(
      'SF Pro Display',
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  });

  for (final language in ['en', 'es']) {
    testWidgets(
      'the syncing snackbar and the offline sheet fit 320 pt at 160% text, '
      'in the language of the app ($language)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);

        final service = _Service();
        final db = AppDatabase(
          DatabaseConnection(
            NativeDatabase.memory(),
            closeStreamsSynchronously: true,
          ),
        );
        addTearDown(db.close);
        final l10n = lookupAppLocalizations(Locale(language));

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              authRepositoryProvider.overrideWithValue(
                FakeAuthRepository(
                  user: const AuthUser(id: 'u-me', email: 'me@example.com'),
                ),
              ),
              cloudSyncServiceProvider.overrideWithValue(service),
              notesConflictCountProvider.overrideWith((ref) => Stream.value(0)),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              locale: Locale(language),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(
                body: Center(child: CloudSyncStatusIndicator()),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(IconButton));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(
            of: find.byType(SnackBar),
            matching: find.text(l10n.syncingChangesTooltip),
          ),
          findsOneWidget,
        );

        // What the sync itself answers when the connection is lost.
        service.answer.complete(
          CloudSyncResult.offline(connection: ConnectionLoss.lost),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text(l10n.cloudOfflineMode), findsOneWidget);
        expect(find.textContaining('Device is offline'), findsNothing);
      },
    );
  }
}
