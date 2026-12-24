/// Waiting for an expired sign-in token, and which errors mean "offline".
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/services/backend_http_client.dart';
import 'package:battuta/features/organizations/data/backend_gateway.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../support/fake_sync_backend.dart';

const _me = '11111111-1111-4111-8111-111111111111';
const _them = '22222222-2222-4222-8222-222222222222';

class _Gateway extends SupabaseGateway {
  _Gateway(SupabaseClient client) : super(() => client);
}

class _Client extends Mock implements SupabaseClient {}

class _Auth extends Mock implements GoTrueClient {}

class _Rest extends Mock implements PostgrestClient {}

class _ExpiredSession extends Mock implements Session {}

/// The probe's server: it answers [status], or never.
class _Health extends http.BaseClient {
  _Health([this.status]);

  final int? status;
  final asked = <Uri>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    asked.add(request.url);
    final status = this.status;
    return status == null
        ? Completer<http.StreamedResponse>().future
        : Future.value(http.StreamedResponse(const Stream.empty(), status));
  }
}

/// A client with an expired session whose renewal the test decides.
SupabaseClient _expired(Future<Session?> Function() renew, _Health health) {
  final client = _Client();
  final auth = _Auth();
  final rest = _Rest();
  final session = _ExpiredSession();
  when(() => client.auth).thenReturn(auth);
  when(() => client.rest).thenReturn(rest);
  when(() => rest.url).thenReturn('https://x.test/rest/v1');
  when(() => auth.currentSession).thenReturn(session);
  when(() => session.isExpired).thenReturn(true);
  when(auth.getSession).thenAnswer((_) => renew());
  backendHttpClients[client] = BackendHttpClient(inner: health);
  return client;
}

Matcher _offline({required bool timedOut}) => isA<ServerFailure>()
    .having((f) => f.errorCode, 'errorCode', BackendErrorCode.offline)
    .having((f) => f.timedOut, 'timedOut', timedOut);

void main() {
  group('mapBackendError', () {
    test('a renewal that reached no server is offline', () {
      expect(
        mapBackendError(
          AuthRetryableFetchException(message: 'Connection closed'),
        ),
        _offline(timedOut: false),
      );
    });

    test('a renewal the server failed is not', () {
      final failure = mapBackendError(
        AuthRetryableFetchException(message: '{}', statusCode: '503'),
      );
      expect((failure as ServerFailure).statusCode, 503);
      expect(failure.errorCode, isNot(BackendErrorCode.offline));
    });

    test('a lost connection keeps whether it timed out', () {
      expect(
        mapBackendError(NoConnectionException('x', null, true)),
        _offline(timedOut: true),
      );
      expect(
        mapBackendError(NoConnectionException('x')),
        _offline(timedOut: false),
      );
    });
  });

  group('ensureFreshSession', () {
    /// How [ensureFreshSession] ends, if it does.
    Future<Object?> Function() watch(SupabaseClient client) {
      Object? end;
      ensureFreshSession(client).then(
        (_) {
          end = 'fresh';
        },
        onError: (Object e) {
          end = mapBackendError(e);
        },
      );
      return () async => end;
    }

    testWidgets('a silent server: the renewal fails first, and the probe says '
        'that it timed out', (tester) async {
      final renewal = Completer<Session?>();
      final health = _Health();
      final end = watch(_expired(() => renewal.future, health));
      await tester.pump(const Duration(seconds: 10));
      renewal.completeError(AuthRetryableFetchException(message: 'closed'));
      await tester.pump();
      expect(await end(), isNull);
      await tester.pump(const Duration(seconds: 5));
      expect(await end(), _offline(timedOut: true));
      expect(health.asked.single.path, '/auth/v1/health');
    });

    testWidgets('a probe that got any answer only waits for the renewal', (
      tester,
    ) async {
      final renewal = Completer<Session?>();
      final end = watch(_expired(() => renewal.future, _Health(401)));
      await tester.pump(const Duration(minutes: 1));
      expect(await end(), isNull);
      renewal.complete(null);
      await tester.pump();
      expect(await end(), 'fresh');
    });

    testWidgets('after an answered probe, gotrue\'s error counts', (
      tester,
    ) async {
      final renewal = Completer<Session?>();
      final end = watch(_expired(() => renewal.future, _Health(200)));
      await tester.pump();
      renewal.completeError(AuthRetryableFetchException(message: 'closed'));
      await tester.pump();
      expect(await end(), _offline(timedOut: false));
    });

    testWidgets('calls waiting at once share one probe', (tester) async {
      final renewal = Completer<Session?>();
      final health = _Health();
      final client = _expired(() => renewal.future, health);
      final ends = [for (var i = 0; i < 5; i++) watch(client)];
      await tester.pump(const Duration(seconds: 15));
      for (final end in ends) {
        expect(await end(), _offline(timedOut: true));
      }
      expect(health.asked, hasLength(1));
    });
  });

  group('run with an expired token', () {
    late FakeSyncBackend server;
    late SupabaseClient client;
    late Completer<void> tokenAsked;
    late Completer<void> answerToken;

    setUp(() async {
      server = FakeSyncBackend(_me);
      tokenAsked = Completer<void>();
      answerToken = Completer<void>();
      server.onRequest = (_, name, _) async {
        if (name != 'token') return;
        if (!tokenAsked.isCompleted) tokenAsked.complete();
        await answerToken.future;
      };
      client = await signedInClient(_me, server, expired: true);
    });
    tearDown(() => client.dispose());

    Matcher notSignedIn() => throwsA(
      isA<Failure>().having(
        (f) => f.errorCode,
        'errorCode',
        BackendErrorCode.notSignedIn,
      ),
    );

    Future<void> meanwhile(Future<void> Function() change) async {
      var sent = false;
      final call = _Gateway(client).run((_, _) async => sent = true);
      final expectation = expectLater(call, notSignedIn());
      await tokenAsked.future;
      await change();
      answerToken.complete();
      await expectation;
      expect(sent, isFalse);
    }

    test('a sign-out during the wait sends nothing', () async {
      await meanwhile(() => client.auth.signOut(scope: SignOutScope.local));
    });

    test('another account during the wait sends nothing', () async {
      await meanwhile(
        () => client.auth.recoverSession(
          jsonEncode(sessionJson(_them, const Duration(hours: 1))),
        ),
      );
    });

    test('the renewed token is used', () async {
      answerToken.complete();
      expect(await _Gateway(client).run((_, id) async => id), _me);
      expect(client.auth.currentSession!.isExpired, isFalse);
    });

    test('no connection: offline, and the session stays', () async {
      server
        ..online = false
        ..noConnection = const SocketException('Connection refused');
      var sent = false;
      await expectLater(
        _Gateway(client).run((_, _) async => sent = true),
        throwsA(_offline(timedOut: false)),
      );
      expect(sent, isFalse);
      expect(client.auth.currentUser?.id, _me);
    });
  });
}
