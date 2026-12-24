/// Nothing is asked for an account that left while its token was renewed.
library;

import 'dart:async';
import 'dart:convert';

import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/workspace/presentation/providers/workspace_usage_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../support/fake_sync_backend.dart';

const _me = '11111111-1111-4111-8111-111111111111';
const _them = '22222222-2222-4222-8222-222222222222';

class _Manager extends SupabaseClientManager {
  _Manager(this.fake);

  final SupabaseClient fake;

  @override
  SupabaseClient? get client => fake;
}

void main() {
  final changes = <String, Future<void> Function(SupabaseClient client)>{
    'a sign-out': (client) => client.auth.signOut(scope: SignOutScope.local),
    'another account': (client) => client.auth.recoverSession(
      jsonEncode(sessionJson(_them, const Duration(hours: 1))),
    ),
  };

  late FakeSyncBackend server;
  late List<String> asked;
  late Completer<void> tokenAsked;
  late Completer<void> answerToken;

  setUp(() {
    server = FakeSyncBackend(_me);
    asked = [];
    tokenAsked = Completer<void>();
    answerToken = Completer<void>();
    server.onRequest = (_, name, _) async {
      asked.add(name);
      if (name != 'token') return;
      if (!tokenAsked.isCompleted) tokenAsked.complete();
      await answerToken.future;
    };
  });

  Future<(SupabaseClient, ProviderContainer)> start({
    required bool expired,
  }) async {
    final client = await signedInClient(_me, server, expired: expired);
    addTearDown(client.dispose);
    final container = ProviderContainer(
      overrides: [
        supabaseClientManagerProvider.overrideWithValue(_Manager(client)),
      ],
    );
    addTearDown(container.dispose);
    return (client, container);
  }

  for (final MapEntry(key: name, value: change) in changes.entries) {
    test('$name while loading asks for no usage', () async {
      final (client, container) = await start(expired: true);
      final usage = container.read(workspaceUsageProvider.future);
      await tokenAsked.future;
      await change(client);
      answerToken.complete();
      await usage;
      expect(asked, isNot(contains('workspace_usage')));
    });

    test('$name while recording a scan sends nothing', () async {
      final (client, container) = await start(expired: false);
      await container.read(workspaceUsageProvider.future);
      // The hour passes.
      client.auth.currentSession!.expiresAt =
          sessionJson(_me, const Duration(hours: -1))['expires_at']! as int;

      final recorded = container
          .read(workspaceUsageProvider.notifier)
          .recordGeminiScan(totalTokens: 100);
      await tokenAsked.future;
      await change(client);
      answerToken.complete();
      await recorded;
      expect(server.writes, isEmpty);
    });
  }

  test('the same account is asked for after the renewal', () async {
    answerToken.complete();
    final (_, container) = await start(expired: true);
    await container.read(workspaceUsageProvider.future);
    await container
        .read(workspaceUsageProvider.notifier)
        .recordGeminiScan(totalTokens: 100);
    expect(asked, contains('workspace_usage'));
    expect(server.writes, ['POST record_gemini_scan_usage']);
  });
}
