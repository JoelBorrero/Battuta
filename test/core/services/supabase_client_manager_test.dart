/// The app's own client goes through `BackendHttpClient`.
library;

import 'dart:io';

import 'package:battuta/core/services/backend_http_client.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // The test binding answers every request itself; this socket is real.
    HttpOverrides.global = null;
    // Where the SDK keeps its session: nothing stored.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/shared_preferences'),
          (call) async => call.method == 'getAll' ? <String, Object>{} : true,
        );
    SupabaseClientManager.resetForTesting();
  });
  tearDown(SupabaseClientManager.resetForTesting);

  test('initialize gives the SDK the app\'s HTTP client', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) => socket.destroy());
    final manager = SupabaseClientManager();

    expect(
      await manager.initialize(
        customUrl: 'http://127.0.0.1:${server.port}',
        customAnonKey: 'anon',
      ),
      isTrue,
    );
    addTearDown(Supabase.instance.dispose);
    final client = manager.client!;

    // For the probe that runs beside a token renewal.
    expect(backendHttpClients[client], isNotNull);
    await expectLater(
      client.from('songs').select(),
      throwsA(isA<NoConnectionException>()),
    );
  });
}
