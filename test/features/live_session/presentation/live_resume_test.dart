import 'dart:io';

import 'package:battuta/app/routes/app_router.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/live_session/presentation/pages/live_session_page.dart';
import 'package:battuta/features/sync/data/lan_websocket_sync_service.dart';
import 'package:battuta/features/sync/domain/models/live_join_address.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/app_harness.dart';
import '../../../support/fake_auth_repository.dart';
import '../../../support/fake_organization_repository.dart';
import '../../../support/live_fakes.dart';
import '../../../support/team_fixtures.dart';

void main() {
  late AppHarness h;
  late ProviderContainer container;

  LiveSyncNotifier notifier() =>
      container.read(liveSyncControllerProvider.notifier);
  LiveSyncUiState state() => container.read(liveSyncControllerProvider);
  LanWebSocketSyncService service() =>
      container.read(liveSyncServiceProvider) as LanWebSocketSyncService;

  Future<bool> answers(int port) async {
    try {
      final probe = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 1),
      );
      probe.destroy();
      return true;
    } on SocketException {
      return false;
    }
  }

  /// Hosts while the default port is taken, so the server gets a port of its
  /// own. Other test files host on the default one at the same time and would
  /// answer for this server once it is gone.
  Future<void> hostOnOwnPort() async {
    ServerSocket? blocker;
    try {
      blocker = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        liveDefaultPort,
      );
    } on SocketException {
      // Already taken: the server falls back all the same.
    }
    await notifier().startHosting(sessionName: 'Sunday');
    await blocker?.close();
  }

  /// Hosts from the Repertoire tab: the Live page is never mounted.
  Future<int> hostAway(WidgetTester tester) async {
    h = AppHarness(
      auth: FakeAuthRepository(
        user: const AuthUser(id: 'u-me', email: 'me@example.com'),
      ),
      organizations: FakeOrganizationRepository(
        organizations: [org('org-1', 'Grace')],
        members: [member('m1', 'u-me', 'Me', orgId: 'org-1')],
      ),
    );
    addTearDown(h.dispose);
    tester.view.physicalSize = const Size(1024, 2048);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    container.read(appRouterProvider).go(AppRoutes.repertoire);
    await tester.pumpAndSettle();
    expect(find.byType(LiveSessionPage, skipOffstage: false), findsNothing);
    await tester.runAsync(hostOnOwnPort);
    await tester.pumpAndSettle();
    expect(state().isHosting, isTrue);
    expect(state().serverPort, isNot(liveDefaultPort));
    return state().serverPort!;
  }

  /// Sends the app to the background and back. Call inside `runAsync`.
  void resume(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  Future<void> end(WidgetTester tester) async {
    await tester.runAsync(notifier().disconnect);
    await tester.pumpAndSettle();
  }

  Future<void> pause(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pumpAndSettle();
  }

  /// Waits for something to answer on [port] again.
  Future<void> expectRevived(WidgetTester tester, int port) async {
    for (var i = 0; i < 100; i++) {
      if (await tester.runAsync(() => answers(port)) ?? false) {
        await pause(tester);
        return;
      }
      await pause(tester);
    }
    fail('The server did not come back on $port');
  }

  testWidgets('resuming shows the new address', (tester) async {
    final port = await hostAway(tester);
    h.liveResolver.address = '192.168.7.7';

    await tester.runAsync(() async => resume(tester));
    await pumpUntil(
      tester,
      () => state().joinAddress?.host == '192.168.7.7',
      what: 'the new address',
    );

    expect(
      state().joinAddress,
      LiveJoinAddress(host: '192.168.7.7', port: port),
    );
    expect(state().isHosting, isTrue);
    expect(h.liveDiscovery.advertised?.port, port);
    await end(tester);
  });

  testWidgets('resuming restarts a closed server on its port', (tester) async {
    final port = await hostAway(tester);
    await tester.runAsync(service().closeServerSocket);
    expect(await tester.runAsync(() => answers(port)), isFalse);

    await tester.runAsync(() async => resume(tester));
    await expectRevived(tester, port);

    expect(state().isHosting, isTrue);
    expect(state().serverPort, port);
    expect(h.liveDiscovery.advertised?.port, port);
    await end(tester);
  });

  testWidgets('restarts a closed server with no Wi-Fi address yet', (
    tester,
  ) async {
    final port = await hostAway(tester);
    final shown = state().joinAddress;
    await tester.runAsync(service().closeServerSocket);
    h.liveResolver.address = null;

    await tester.runAsync(() async => resume(tester));
    await expectRevived(tester, port);

    expect(state().isHosting, isTrue);
    expect(state().joinAddress, shown);
    expect(state().issue, isNull);
    await end(tester);
  });

  testWidgets('resuming while a Leave runs stays ended', (tester) async {
    final port = await hostAway(tester);
    late void Function() drop;
    await tester.runAsync(() async {
      drop = await connectStuckFollower(port);
      await waitUntil(
        () => service().connectedFollowersCount == 1,
        what: 'the stuck follower',
      );
      fillStuckFollowers(service());
    });
    addTearDown(drop);

    await tester.runAsync(() async {
      final left = notifier().disconnect();
      resume(tester);
      await left;
    });
    await pause(tester);

    expect(state().isHosting, isFalse);
    expect(h.liveDiscovery.advertised, isNull);
    expect(await tester.runAsync(() => answers(port)), isFalse);
  });

  testWidgets('resuming while a join leaves the old session does not revive '
      'it', (tester) async {
    final port = await hostAway(tester);
    final other = LanWebSocketSyncService();
    addTearDown(other.dispose);
    late LiveJoinAddress address;
    await tester.runAsync(() async {
      address = LiveJoinAddress(
        host: '127.0.0.1',
        port: await other.startDirectorServer(
          address: InternetAddress.loopbackIPv4,
          port: 0,
        ),
      );
      await service().closeServerSocket();
    });
    h.liveDiscovery.delay = const Duration(milliseconds: 1500);

    await tester.runAsync(() async {
      final joined = notifier().joinAddress(address);
      resume(tester);
      expect(await joined, isTrue);
    });
    await pause(tester);

    expect(state().isDirector, isFalse);
    expect(state().isConnected, isTrue);
    expect(state().followingAddress, address);
    expect(h.liveDiscovery.advertised, isNull);
    expect(await tester.runAsync(() => answers(port)), isFalse);
    await end(tester);
    // The socket close handshake leaves a timer on the fake clock.
    await tester.pump(const Duration(seconds: 6));
  });
}
