/// Quiet retries wait while the app is in the background.
library;

import 'package:battuta/app/app.dart';
import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_harness.dart';
import '../support/fake_auth_repository.dart';

void main() {
  testWidgets('pause holds the retries of sync and refresh, resume runs them', (
    tester,
  ) async {
    final app = AppHarness(
      auth: FakeAuthRepository(
        user: const AuthUser(id: 'user-1', email: 'a@x.com'),
      ),
    );
    addTearDown(app.dispose);
    await tester.pumpWidget(app.build());
    await tester.pumpAndSettle();
    expect(app.cloudSync.syncs, 1);

    // Started once the intro is over: it lasts longer than the first wait.
    app.cloudSync.connection = ConnectionLoss.lost;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BattutaApp)),
    );
    await container.read(cloudSyncProvider.notifier).triggerSync();
    expect(app.cloudSync.syncs, 2);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 1));
    expect(app.cloudSync.syncs, 2);
    expect((app.coordinator.holds, app.coordinator.releases), (1, 0));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(app.cloudSync.syncs, 3);
    expect((app.coordinator.holds, app.coordinator.releases), (1, 1));

    // The series goes on, and ends with the connection.
    app.cloudSync.connection = null;
    await tester.pump(const Duration(seconds: 2));
    expect(app.cloudSync.syncs, 4);
    await tester.pumpAndSettle();
  });
}
