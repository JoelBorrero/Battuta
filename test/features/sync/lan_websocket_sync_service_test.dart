import 'dart:async';
import 'dart:io';

import 'package:battuta/features/sync/data/lan_websocket_sync_service.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_fakes.dart';

LivePositionFrame _position({int cueIndex = 0}) => LivePositionFrame(
  songIndex: 0,
  cueIndex: cueIndex,
  scrolling: false,
  speed: 1,
  progress: 0,
  seq: 0,
);

void main() {
  group('LanWebSocketSyncService', () {
    late LanWebSocketSyncService director;
    late LanWebSocketSyncService followerA;
    late LanWebSocketSyncService followerB;

    setUp(() {
      director = LanWebSocketSyncService(initialMode: LiveSyncMode.director);
      followerA = LanWebSocketSyncService(initialMode: LiveSyncMode.follower);
      followerB = LanWebSocketSyncService(initialMode: LiveSyncMode.follower);
    });

    tearDown(() async {
      await followerA.dispose();
      await followerB.dispose();
      await director.dispose();
    });

    test(
      'starts director server on ephemeral port and accepts followers',
      () async {
        final port = await director.startDirectorServer(port: 0);
        expect(port, isPositive);
        expect(director.status, LiveSyncStatus.connected);

        await followerA.connect('127.0.0.1', port);
        await followerB.connect('127.0.0.1', port);

        await waitUntil(
          () => director.connectedFollowersCount == 2,
          what: 'both followers',
        );

        expect(followerA.status, LiveSyncStatus.connected);
        expect(followerB.status, LiveSyncStatus.connected);
        expect(director.connectedFollowersCount, 2);
      },
    );

    group('LAN hosting', () {
      test('binds to every IPv4 interface', () async {
        await director.startDirectorServer(port: 0);
        expect(director.serverAddress, InternetAddress.anyIPv4);
      });

      test('falls back to an ephemeral port when the port is taken', () async {
        final taken = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
        addTearDown(taken.close);

        final port = await director.startDirectorServer(port: taken.port);

        expect(port, isNot(taken.port));
        expect(port, isPositive);
      });

      test('lists followers by the device name they send in hello', () async {
        final named = LanWebSocketSyncService(deviceName: 'Joel iPad');
        final other = LanWebSocketSyncService(deviceName: 'Ana Galaxy');
        addTearDown(named.dispose);
        addTearDown(other.dispose);
        final port = await director.startDirectorServer(port: 0);

        await named.connect('127.0.0.1', port);
        await other.connect('127.0.0.1', port);
        await waitUntil(
          () => director.followerNames.toSet().containsAll([
            'Joel iPad',
            'Ana Galaxy',
          ]),
          what: 'both hello names',
        );

        expect(director.connectedFollowersCount, 2);
        expect(
          director.followerNames,
          unorderedEquals(['Joel iPad', 'Ana Galaxy']),
        );

        await other.disconnect();
        await waitUntil(
          () => director.followerNames.length == 1,
          what: 'the follower to drop',
        );
        expect(director.followerNames, ['Joel iPad']);
      });

      test('connect times out when the host never answers', () async {
        // Accepts TCP but never completes the WebSocket handshake.
        final mute = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(mute.close);
        final slow = LanWebSocketSyncService(
          connectTimeout: const Duration(milliseconds: 200),
        );
        addTearDown(slow.dispose);

        await expectLater(
          slow.connect('127.0.0.1', mute.port),
          throwsA(
            isA<LiveConnectException>().having(
              (e) => e.reason,
              'reason',
              LiveConnectFailure.timeout,
            ),
          ),
        );
        expect(slow.status, LiveSyncStatus.error);
      });

      test('connect reports an unreachable host', () async {
        final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final port = closed.port;
        await closed.close();

        await expectLater(
          followerA.connect('127.0.0.1', port),
          throwsA(
            isA<LiveConnectException>().having(
              (e) => e.reason,
              'reason',
              LiveConnectFailure.unreachable,
            ),
          ),
        );
      });

      test('follower reconnects after the director restarts', () async {
        final follower = LanWebSocketSyncService(
          reconnectDelays: const [
            Duration(milliseconds: 50),
            Duration(milliseconds: 100),
          ],
        );
        addTearDown(follower.dispose);
        final port = await director.startDirectorServer(port: 0);
        await follower.connect('127.0.0.1', port);
        await waitUntil(
          () => director.connectedFollowersCount == 1,
          what: 'the follower',
        );

        final statuses = <LiveSyncStatus>[];
        final sub = follower.statusStream.listen(statuses.add);
        addTearDown(sub.cancel);

        // Director goes away and comes back on the same port.
        await director.disconnect();
        await waitUntil(
          () => follower.status == LiveSyncStatus.reconnecting,
          what: 'reconnecting',
        );
        expect(await director.startDirectorServer(port: port), port);

        await waitUntil(
          () =>
              director.connectedFollowersCount == 1 &&
              follower.status == LiveSyncStatus.connected,
          what: 'the follower to come back',
        );
        expect(statuses, contains(LiveSyncStatus.reconnecting));

        // Frames flow again.
        final cue = Completer<LiveFrame>();
        final cSub = follower.frames.listen(cue.complete);
        addTearDown(cSub.cancel);
        director.publishCue(const LiveCueFrame('coro'));
        expect(
          await cue.future.timeout(const Duration(seconds: 3)),
          const LiveCueFrame('coro'),
        );
      });

      test('a relaunched director is heard after a reconnect', () async {
        final follower = LanWebSocketSyncService(
          reconnectDelays: const [Duration(milliseconds: 50)],
        );
        addTearDown(follower.dispose);
        final port = await director.startDirectorServer(port: 0);
        await follower.connect('127.0.0.1', port);
        final heard = <LivePositionFrame>[];
        final hSub = follower.frames.listen((f) {
          if (f is LivePositionFrame) heard.add(f);
        });
        addTearDown(hSub.cancel);
        for (var i = 0; i < 40; i++) {
          director.publishPosition(_position(cueIndex: i));
        }
        await waitUntil(() => heard.length == 40, what: 'all 40 positions');
        expect(heard.last.cueIndex, 39);

        // The director app is killed and relaunched: a brand new service
        // whose sequence numbers start over, on the same port.
        await director.disconnect();
        final relaunched = LanWebSocketSyncService();
        addTearDown(relaunched.dispose);
        expect(await relaunched.startDirectorServer(port: port), port);
        await waitUntil(
          () =>
              relaunched.connectedFollowersCount == 1 &&
              follower.status == LiveSyncStatus.connected,
          what: 'the follower to reach the relaunched director',
        );

        final moved = Completer<LivePositionFrame>();
        final sub = follower.frames.listen((f) {
          if (f is LivePositionFrame && !moved.isCompleted) moved.complete(f);
        });
        addTearDown(sub.cancel);
        // Its sequence numbers start over at 1; the follower must not treat
        // them as stale.
        relaunched.publishPosition(_position(cueIndex: 3));
        final frame = await moved.future.timeout(const Duration(seconds: 3));
        expect(frame.cueIndex, 3);
        expect(frame.seq, 1);
      });

      test('two concurrent hosting starts leave a single server', () async {
        final results = await Future.wait([
          director.startDirectorServer(port: 0),
          director.startDirectorServer(port: 0),
        ]);
        final bound = director.serverPort;
        expect(bound, results.last);

        // The first server was closed: its port no longer answers.
        await expectLater(
          Socket.connect(
            InternetAddress.loopbackIPv4,
            results.first,
            timeout: const Duration(milliseconds: 500),
          ),
          throwsA(isA<SocketException>()),
        );

        // And after End the bound port can be bound again.
        await director.disconnect();
        final again = await ServerSocket.bind(InternetAddress.anyIPv4, bound!);
        await again.close();
      });

      test('a superseded connect failure leaves the newer one alone', () async {
        final mute = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(mute.close);
        final follower = LanWebSocketSyncService(
          connectTimeout: const Duration(milliseconds: 300),
        );
        addTearDown(follower.dispose);
        final port = await director.startDirectorServer(port: 0);

        final slow = follower.connect('127.0.0.1', mute.port);
        final slowResult = expectLater(
          slow,
          throwsA(isA<LiveConnectException>()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await follower.connect('127.0.0.1', port);
        await slowResult;

        expect(follower.status, LiveSyncStatus.connected);
        // Still followed: a dropped socket must trigger a reconnect.
        await director.disconnect();
        await waitUntil(
          () => follower.status == LiveSyncStatus.reconnecting,
          what: 'reconnecting',
        );
      });

      group('a Leave or join while a start runs', () {
        late LanWebSocketSyncService other;
        late int otherPort;

        setUp(() async {
          other = LanWebSocketSyncService();
          otherPort = await other.startDirectorServer(port: 0);
        });

        tearDown(() => other.dispose());

        final cancelled = throwsA(isA<LiveHostCancelled>());

        Future<void> expectAnswers(int port) async {
          final probe = await Socket.connect(
            InternetAddress.loopbackIPv4,
            port,
            timeout: const Duration(seconds: 2),
          );
          probe.destroy();
        }

        /// A director whose next close is held for a second.
        Future<void> holdTheNextClose() async {
          final port = await director.startDirectorServer(port: 0);
          addTearDown(await connectStuckFollower(port));
          await waitUntil(
            () => director.connectedFollowersCount == 1,
            what: 'the stuck follower',
          );
          fillStuckFollowers(director);
        }

        test('Leave right after a start leaves no server', () async {
          final start = expectLater(
            director.startDirectorServer(port: 0),
            cancelled,
          );
          await director.disconnect();
          await start;

          expect(director.serverPort, isNull);
          expect(director.status, LiveSyncStatus.disconnected);
        });

        test('a join right after a start is left alone', () async {
          final start = expectLater(
            director.startDirectorServer(port: 0),
            cancelled,
          );
          await director.connect('127.0.0.1', otherPort);
          await start;

          expect(director.serverPort, isNull);
          expect(director.status, LiveSyncStatus.connected);
          await waitUntil(
            () => other.connectedFollowersCount == 1,
            what: 'the join',
          );
        });

        test('a queued start is cancelled too', () async {
          await holdTheNextClose();

          final first = expectLater(
            director.startDirectorServer(port: 0),
            cancelled,
          );
          final left = director.disconnect();
          final second = expectLater(
            director.startDirectorServer(port: 0),
            cancelled,
          );
          await director.connect('127.0.0.1', otherPort);
          await Future.wait([first, second, left]);

          expect(director.serverPort, isNull);
          expect(director.status, LiveSyncStatus.connected);
          await waitUntil(
            () => other.connectedFollowersCount == 1,
            what: 'the join',
          );
        });

        test('three starts in a row: the last one wins', () async {
          final ports = await Future.wait([
            director.startDirectorServer(port: 0),
            director.startDirectorServer(port: 0),
            director.startDirectorServer(port: 0),
          ]);

          expect(director.serverPort, ports.last);
          await expectAnswers(ports.last);
        });

        test('a slow Leave does not close a later join or start', () async {
          await holdTheNextClose();

          final left = director.disconnect();
          await director.connect('127.0.0.1', otherPort);
          final port = await director.startDirectorServer(port: 0);
          await left;

          expect(director.serverPort, port);
          expect(director.status, LiveSyncStatus.connected);
          await expectAnswers(port);
        });

        test('a slow Leave does not overwrite a later join', () async {
          await holdTheNextClose();

          final left = director.disconnect();
          await director.connect('127.0.0.1', otherPort);
          await left;

          expect(director.status, LiveSyncStatus.connected);
        });

        test('a start right after a Leave forgets what was sent', () async {
          await holdTheNextClose();
          director.publishCue(const LiveCueFrame('old set'));

          final left = director.disconnect();
          final port = await director.startDirectorServer(port: 0);
          await left;

          final follower = LanWebSocketSyncService();
          addTearDown(follower.dispose);
          final heard = <LiveFrame>[];
          final sub = follower.frames.listen(heard.add);
          addTearDown(sub.cancel);
          await follower.connect('127.0.0.1', port);
          await waitUntil(
            () => director.connectedFollowersCount == 1,
            what: 'the follower',
          );
          director.publishCue(const LiveCueFrame('new set'));
          await waitUntil(() => heard.isNotEmpty, what: 'a frame');
          expect(heard.first, const LiveCueFrame('new set'));
        });

        test('Leave during a join that is still closing wins', () async {
          await holdTheNextClose();

          final join = director.connect('127.0.0.1', otherPort);
          await director.disconnect();
          await join;

          expect(director.status, LiveSyncStatus.disconnected);
          expect(director.serverPort, isNull);
        });
      });

      test('Leave stops the reconnect attempts', () async {
        final follower = LanWebSocketSyncService(
          reconnectDelays: const [Duration(milliseconds: 30)],
        );
        addTearDown(follower.dispose);
        final port = await director.startDirectorServer(port: 0);
        await follower.connect('127.0.0.1', port);
        await director.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(follower.status, LiveSyncStatus.reconnecting);

        await follower.disconnect();
        await director.startDirectorServer(port: port);
        await Future<void>.delayed(const Duration(milliseconds: 200));

        expect(follower.status, LiveSyncStatus.disconnected);
        expect(director.connectedFollowersCount, 0);
      });
    });
  });
}
