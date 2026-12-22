import 'dart:async';
import 'dart:io';

import 'package:battuta/features/sync/data/lan_websocket_sync_service.dart';
import 'package:battuta/features/sync/domain/models/live_join_address.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/live_fakes.dart';

void main() {
  test('two concurrent startHosting calls share one server', () async {
    final discovery = FakeLiveSessionDiscovery();
    final container = ProviderContainer(
      overrides: [
        liveSessionDiscoveryProvider.overrideWithValue(discovery),
        lanAddressResolverProvider.overrideWithValue(FakeLanAddressResolver()),
        liveDeviceNameProvider.overrideWithValue('Test iPad'),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(liveSyncControllerProvider.notifier);

    final results = await Future.wait([
      notifier.startHosting(sessionName: 'Sunday'),
      notifier.startHosting(sessionName: 'Sunday'),
    ]);

    expect(results, [true, true]);
    final state = container.read(liveSyncControllerProvider);
    expect(state.isConnected, isTrue);
    // The advertised port is the one the single server is bound to.
    expect(discovery.advertised?.port, state.serverPort);
    expect(state.joinAddress?.port, state.serverPort);

    await notifier.disconnect();
    expect(discovery.advertised, isNull);
    // Another test process may hold the default port for a moment.
    ServerSocket? again;
    final watch = Stopwatch()..start();
    while (again == null) {
      try {
        again = await ServerSocket.bind(
          InternetAddress.anyIPv4,
          state.serverPort!,
        );
      } on SocketException {
        if (watch.elapsed > const Duration(seconds: 10)) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    await again.close();
  });

  group('overlapping Host, Leave and join', () {
    late FakeLiveSessionDiscovery discovery;
    late FakeLanAddressResolver resolver;
    late ProviderContainer container;
    late LiveSyncNotifier notifier;
    late LanWebSocketSyncService other;
    late LiveJoinAddress otherAddress;

    setUp(() async {
      discovery = FakeLiveSessionDiscovery();
      resolver = FakeLanAddressResolver();
      container = ProviderContainer(
        overrides: [
          liveSessionDiscoveryProvider.overrideWithValue(discovery),
          lanAddressResolverProvider.overrideWithValue(resolver),
          liveDeviceNameProvider.overrideWithValue('Test iPad'),
        ],
      );
      notifier = container.read(liveSyncControllerProvider.notifier);
      other = LanWebSocketSyncService();
      final port = await other.startDirectorServer(port: 0);
      otherAddress = LiveJoinAddress(host: '127.0.0.1', port: port);
    });

    tearDown(() async {
      await notifier.disconnect();
      container.dispose();
      await other.dispose();
    });

    LiveSyncUiState state() => container.read(liveSyncControllerProvider);
    LanWebSocketSyncService service() =>
        container.read(liveSyncServiceProvider) as LanWebSocketSyncService;

    /// Lets every delayed call and socket event land.
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 500));

    Future<void> expectHosting() async {
      expect(state().isHosting, isTrue);
      expect(state().serverPort, service().serverPort);
      expect(discovery.advertised?.port, state().serverPort);
      final probe = await Socket.connect(
        InternetAddress.loopbackIPv4,
        state().serverPort!,
      );
      probe.destroy();
    }

    Future<void> expectJoined() async {
      expect(state().isDirector, isFalse);
      expect(state().isConnected, isTrue);
      expect(state().followingAddress, otherAddress);
      expect(state().serverPort, isNull);
      expect(state().joinAddress, isNull);
      expect(discovery.advertised, isNull);
      expect(service().serverPort, isNull);
      await waitUntil(
        () => other.connectedFollowersCount == 1,
        what: 'the join',
      );
    }

    void expectNothing() {
      expect(state().isConnected, isFalse);
      expect(state().joinAddress, isNull);
      expect(state().serverPort, isNull);
      expect(state().followingAddress, isNull);
      expect(discovery.advertised, isNull);
      expect(service().serverPort, isNull);
    }

    /// Hosting and performing, with slow mDNS calls from here on.
    Future<void> hostSlowly() async {
      expect(await notifier.startHosting(sessionName: 'Sunday'), isTrue);
      notifier.beginPerforming(title: 'Sunday', route: '/live/perform');
      discovery.delay = const Duration(milliseconds: 200);
    }

    test('Leave while a start looks for the address', () async {
      resolver.gate = Completer<void>();
      final start = notifier.startHosting(sessionName: 'Sunday');
      await notifier.disconnect();
      resolver.gate!.complete();

      expect(await start, isFalse);
      await settle();
      expectNothing();
    });

    test('join while a start looks for the address', () async {
      resolver.gate = Completer<void>();
      final start = notifier.startHosting(sessionName: 'Sunday');
      expect(await notifier.joinAddress(otherAddress), isTrue);
      resolver.gate!.complete();

      expect(await start, isFalse);
      await settle();
      await expectJoined();
    });

    test('hosting again right after Leave is a fresh start', () async {
      resolver.gate = Completer<void>();
      final first = notifier.startHosting(sessionName: 'Sunday');
      final left = notifier.disconnect();
      final second = notifier.startHosting(sessionName: 'Sunday');
      resolver.gate!.complete();

      expect(await first, isFalse);
      expect(await second, isTrue);
      await left;
      await expectHosting();
    });

    test('Leave then join: the join stays', () async {
      await hostSlowly();

      final left = notifier.disconnect();
      expect(await notifier.joinAddress(otherAddress), isTrue);
      await left;
      await settle();

      await expectJoined();
    });

    test('Leave then Host: the new session stays', () async {
      await hostSlowly();

      final left = notifier.disconnect();
      expect(await notifier.startHosting(sessionName: 'Evening'), isTrue);
      await left;
      await settle();

      await expectHosting();
      expect(state().performing, isNull);
    });

    test('Leave then a Host with no address leaves nothing', () async {
      await hostSlowly();
      resolver.address = null;

      final left = notifier.disconnect();
      expect(await notifier.startHosting(sessionName: 'Evening'), isFalse);
      await left;
      await settle();

      expect(state().issue, LiveConnectIssue.noNetwork);
      expectNothing();
    });

    test('Leave while a restart advertises leaves nothing', () async {
      await hostSlowly();

      final restart = notifier.startHosting(sessionName: 'Sunday');
      // The restart is waiting for the old advertisement to stop.
      await waitUntil(
        () => discovery.advertised == null && state().isHosting,
        what: 'the restart to advertise',
      );
      await notifier.disconnect();
      await restart;
      await settle();

      expectNothing();
    });
  });
}
