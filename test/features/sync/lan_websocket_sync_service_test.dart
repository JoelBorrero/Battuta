import 'dart:async';
import 'dart:io';

import 'package:battuta/features/sync/data/lan_websocket_sync_service.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:flutter_test/flutter_test.dart';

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

        // Brief yield for socket handshake
        await Future<void>.delayed(const Duration(milliseconds: 50));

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
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(director.connectedFollowersCount, 2);
        expect(
          director.followerNames,
          unorderedEquals(['Joel iPad', 'Ana Galaxy']),
        );

        await other.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 100));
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
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(director.connectedFollowersCount, 1);

        final statuses = <LiveSyncStatus>[];
        final sub = follower.statusStream.listen(statuses.add);
        addTearDown(sub.cancel);

        // Director goes away and comes back on the same port.
        await director.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(follower.status, LiveSyncStatus.reconnecting);
        await director.startDirectorServer(port: port);

        for (var i = 0; i < 40 && director.connectedFollowersCount < 1; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(director.connectedFollowersCount, 1);
        expect(follower.status, LiveSyncStatus.connected);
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
        for (var i = 0; i < 40 && heard.length < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(heard.last.cueIndex, 39);

        // The director app is killed and relaunched: a brand new service
        // whose sequence numbers start over, on the same port.
        await director.disconnect();
        final relaunched = LanWebSocketSyncService();
        addTearDown(relaunched.dispose);
        await relaunched.startDirectorServer(port: port);
        for (var i = 0; i < 40 && relaunched.connectedFollowersCount < 1; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(relaunched.connectedFollowersCount, 1);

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
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(follower.status, LiveSyncStatus.reconnecting);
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
