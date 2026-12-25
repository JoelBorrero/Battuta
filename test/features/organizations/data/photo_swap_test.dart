/// A new photo or logo is deleted only when the server said it did not point at
/// it, and the old one only when it said it points at the new one.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/auth/data/profile_remote_data_source.dart';
import 'package:battuta/features/organizations/data/organizations_remote_data_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../support/fake_sync_backend.dart';

const _me = '11111111-1111-4111-8111-111111111111';
const _org = '22222222-2222-4222-8222-222222222222';
const _old = 'owner/old.jpg';

/// How the update of the row ends.
enum _Update {
  ok,

  // The row is updated, and the answer is lost on the way back.
  lost,
  gatewayTimeout,
  unreadable,
  emptyAnswer,

  // The row is not updated.
  refused,
  badValue,
  expiredToken,
  noRow,
  offline,

  // The row is updated, and the answer is an error with [_Server.error].
  error,
}

const _applied = {
  _Update.ok,
  _Update.lost,
  _Update.gatewayTimeout,
  _Update.unreadable,
  _Update.emptyAnswer,
  _Update.error,
};

/// One row with a photo, and the Storage bucket.
class _Server extends http.BaseClient {
  _Server(this.column, this.update);

  final String column;
  final _Update update;

  /// Status and code of an [_Update.error].
  (int, String) error = (500, 'XX000');

  String? path = _old;
  final uploaded = <String>[];
  final removed = <String>[];

  /// Fails the upload after receiving it, or the read before the update.
  bool loseUpload = false;
  bool loseRead = false;

  Map<String, Object?> get _row => {
    'id': column == 'logo_path' ? _org : _me,
    'name': 'The Band',
    column: path,
  };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = await request.finalize().toBytes();
    final segments = request.url.pathSegments;
    if (segments.contains('storage')) {
      if (request.method == 'DELETE') {
        final body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        removed.addAll((body['prefixes'] as List).cast<String>());
        return _answer(request, 200, '[]');
      }
      uploaded.add(segments.skip(segments.indexOf('object') + 2).join('/'));
      if (loseUpload) throw const SocketException('Connection reset');
      return _answer(request, 200, '{"Key":"k","Id":"i"}');
    }
    if (request.method == 'GET') {
      if (loseRead) throw const SocketException('Connection reset');
      return _answer(request, 200, jsonEncode([_row]));
    }

    if (_applied.contains(update)) {
      final body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      path = body[column] as String?;
    }
    // As PostgREST does when exactly one row was asked for.
    final single = request.headers['Accept']?.contains('pgrst.object') ?? false;
    return switch (update) {
      _Update.ok => _answer(request, 200, jsonEncode(single ? _row : [_row])),
      _Update.lost ||
      _Update.offline => throw const SocketException('Connection reset'),
      _Update.gatewayTimeout => _answer(request, 504, '<html>timeout</html>'),
      _Update.unreadable => _answer(request, 200, '<html>portal</html>'),
      _Update.emptyAnswer => _answer(request, 200, ''),
      _Update.refused => _answer(
        request,
        403,
        '{"code":"42501","message":"row-level security"}',
      ),
      _Update.badValue => _answer(
        request,
        400,
        '{"code":"23514","message":"check constraint"}',
      ),
      _Update.expiredToken => _answer(
        request,
        401,
        '{"code":"PGRST301","message":"JWT expired"}',
      ),
      _Update.noRow when single => _answer(
        request,
        406,
        '{"code":"PGRST116","message":"no rows",'
        '"details":"The result contains 0 rows"}',
      ),
      _Update.noRow => _answer(request, 200, '[]'),
      _Update.error => _answer(
        request,
        error.$1,
        '{"code":"${error.$2}","message":"failed"}',
      ),
    };
  }

  http.StreamedResponse _answer(
    http.BaseRequest request,
    int status,
    String body,
  ) => http.StreamedResponse(
    Stream.value(utf8.encode(body)),
    status,
    request: request,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  final jpeg = Uint8List.fromList([1, 2, 3]);

  final targets =
      <String, (String, Future<void> Function(SupabaseClient, bool remove))>{
        'photo': (
          'avatar_path',
          (client, remove) {
            final source = SupabaseProfileRemoteDataSource(() => client);
            return remove ? source.removeMyAvatar() : source.setMyAvatar(jpeg);
          },
        ),
        'logo': (
          'logo_path',
          (client, remove) async {
            final source = SupabaseOrganizationsRemoteDataSource(() => client);
            await (remove
                ? source.removeOrganizationLogo(_org)
                : source.setOrganizationLogo(_org, jpeg));
          },
        ),
      };

  for (final MapEntry(key: name, value: (column, change)) in targets.entries) {
    group(name, () {
      Future<(Failure?, _Server)> run(
        _Update update, {
        bool remove = false,
        void Function(_Server)? arrange,
      }) async {
        final server = _Server(column, update);
        arrange?.call(server);
        final client = await signedInClient(_me, server);
        addTearDown(client.dispose);
        try {
          await change(client, remove);
          return (null, server);
        } on Failure catch (failure) {
          return (failure, server);
        }
      }

      test('confirmed: only the old $name is deleted', () async {
        final (failure, server) = await run(_Update.ok);

        expect(failure, isNull);
        expect(server.removed, [_old]);
        expect(server.path, server.uploaded.single);
      });

      for (final update in [
        _Update.lost,
        _Update.gatewayTimeout,
        _Update.unreadable,
        _Update.emptyAnswer,
      ]) {
        test('answer ${update.name}: nothing is deleted', () async {
          final (failure, server) = await run(update);

          expect(failure, isNotNull);
          expect(server.path, server.uploaded.single);
          expect(server.removed, isEmpty);
        });
      }

      for (final update in [
        _Update.refused,
        _Update.badValue,
        _Update.expiredToken,
        _Update.noRow,
      ]) {
        test('${update.name}: only the new one is deleted', () async {
          final (failure, server) = await run(update);

          expect(failure, isNotNull);
          expect(server.path, _old);
          expect(server.removed, server.uploaded);
        });
      }

      // PostgREST and the database also give codes when the update may have
      // been done.
      for (final error in const [
        (503, 'PGRST001'),
        (504, 'PGRST003'),
        (500, 'PGRSTX00'),
        (503, '08006'),
        (500, '40003'),
        (503, '57P01'),
        (500, 'XX000'),
      ]) {
        test('answer ${error.$2}: nothing is deleted', () async {
          final (failure, server) = await run(
            _Update.error,
            arrange: (s) => s.error = error,
          );

          expect(failure, isNotNull);
          expect(server.path, server.uploaded.single);
          expect(server.removed, isEmpty);
        });
      }

      test('offline at the update: nothing is deleted', () async {
        final (failure, server) = await run(_Update.offline);

        expect(failure?.errorCode, BackendErrorCode.offline);
        expect(server.removed, isEmpty);
      });

      test('offline before the update, or during the upload: the old one '
          'stays', () async {
        for (final arrange in <void Function(_Server)>[
          (s) => s.loseRead = true,
          (s) => s.loseUpload = true,
        ]) {
          final (failure, server) = await run(_Update.ok, arrange: arrange);

          expect(failure?.errorCode, BackendErrorCode.offline);
          expect(server.path, _old);
          expect(server.removed, isEmpty);
        }
      });

      for (final update in [
        _Update.lost,
        _Update.gatewayTimeout,
        _Update.emptyAnswer,
      ]) {
        test('removing, answer ${update.name}: the file stays', () async {
          final (failure, server) = await run(update, remove: true);

          expect(failure, isNotNull);
          expect(server.removed, isEmpty);
        });
      }
    });
  }
}
