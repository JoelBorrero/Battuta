/// An in-memory stand-in for the backend the song/setlist sync talks to, behind
/// a real `SupabaseClient`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:battuta/core/services/backend_http_client.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Answers the sync's requests from in-memory tables.
class FakeSyncBackend extends http.BaseClient {
  FakeSyncBackend(this.userId)
    : profile = {
        'id': userId,
        'username': 'me',
        'display_name': 'Me',
        'deactivated_at': null,
      };

  final String userId;

  /// False: every request fails like in Airplane Mode.
  bool online = true;

  /// How a request fails while not [online].
  SocketException noConnection = const SocketException('Failed host lookup');

  /// The signed-in user's profile row; null when the account is gone.
  Map<String, Object?>? profile;

  /// When set, reading the profile answers with this HTTP error.
  int? profileError;

  /// Rows per table.
  final Map<String, List<Map<String, Object?>>> tables = {};

  /// Tables whose inserts the row level security policies refuse.
  final Set<String> refusedInserts = {};

  /// Every request that changes something, as `METHOD name`.
  final List<String> writes = [];

  int profileReads = 0;

  /// Answers the auth endpoints (`user`, `token`, `logout`) with a status and
  /// a raw body. Without it the signed-in user exists and sign-out works.
  FutureOr<(int, String)> Function(String endpoint)? authAnswer;

  /// Times the server was asked whether the user exists.
  int userReads = 0;

  /// Requests tried, with or without a connection.
  int requests = 0;

  /// Runs before a request is answered, with the table or function name.
  FutureOr<void> Function(String method, String name, Uri url)? onRequest;

  bool get _active => profile != null && profile!['deactivated_at'] == null;

  /// What the row level security policies leave of [table] for an account that
  /// is not active: it keeps its own profile, versions, songs, scores and
  /// personal setlists, but no organization content, setlist entries or shares.
  List<Map<String, Object?>> _visible(String table) {
    final rows = tables[table] ?? const <Map<String, Object?>>[];
    if (_active) return rows;
    return switch (table) {
      'setlist_items' || 'version_shares' || 'organization_repertoire' => [],
      'setlists' => [
        for (final row in rows)
          if (row['organization_id'] == null)
            {
              ...row,
              if (row.containsKey('setlist_items')) 'setlist_items': <Object>[],
            },
      ],
      'song_versions' => [
        for (final row in rows)
          if (row['owner_id'] == userId || row['visibility'] == 'public')
            {
              ...row,
              if (row.containsKey('version_shares'))
                'version_shares': <Object>[],
            },
      ],
      'scores' => [
        for (final row in rows)
          if ((tables['song_versions'] ?? const []).any(
            (v) =>
                v['id'] == row['version_id'] &&
                (v['owner_id'] == userId || v['visibility'] == 'public'),
          ))
            row,
      ],
      _ => rows,
    };
  }

  /// The account and everything it could see disappear.
  void vanish() {
    profile = null;
    tables.clear();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    if (!online) throw noConnection;
    final name = request.url.pathSegments.last;
    final rpc = request.url.pathSegments.contains('rpc');
    await onRequest?.call(request.method, name, request.url);

    if (request.url.pathSegments.contains('auth')) {
      if (name == 'user') userReads++;
      final (status, body) =
          await authAnswer?.call(name) ??
          switch (name) {
            'logout' => (204, ''),
            'token' => (
              200,
              jsonEncode(sessionJson(userId, const Duration(hours: 1))),
            ),
            _ => (200, jsonEncode(_user(userId))),
          };
      return http.StreamedResponse(
        Stream.value(utf8.encode(body)),
        status,
        request: request,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }

    if (rpc) {
      if (name == 'my_organizations') return _answer(request, 200, const []);
      writes.add('${request.method} $name');
      return _answer(request, 200, '99999999-9999-4999-8999-999999999999');
    }
    if (request.method != 'GET') {
      if (request.method == 'POST' &&
          (!_active || refusedInserts.contains(name))) {
        return _answer(request, 403, {
          'message': 'new row violates row-level security policy',
          'code': '42501',
        });
      }
      writes.add('${request.method} $name');
      if (request.method == 'POST') _insert(name, request as http.Request);
      return _answer(request, request.method == 'POST' ? 201 : 200, const []);
    }
    if (name == 'profiles') {
      profileReads++;
      if (profileError case final status?) {
        return _answer(request, status, {'message': 'boom', 'code': 'XX000'});
      }
      return _answer(request, 200, [?profile]);
    }

    var rows = _visible(name);
    for (final MapEntry(:key, :value) in request.url.queryParameters.entries) {
      final wanted = switch (value.split('.')) {
        ['eq', ...final rest] => [rest.join('.')],
        _ when value.startsWith('in.(') =>
          value
              .substring(4, value.length - 1)
              .split(',')
              .map((v) => v.replaceAll('"', ''))
              .toList(),
        _ => null,
      };
      if (wanted == null) continue;
      rows = [
        for (final row in rows)
          if (!row.containsKey(key) || wanted.contains('${row[key]}')) row,
      ];
    }
    final single = request.headers['Accept']?.contains('pgrst.object') ?? false;
    if (!single) return _answer(request, 200, rows);
    if (rows.isEmpty) {
      return _answer(request, 406, {
        'message': 'JSON object requested, multiple (or no) rows returned',
        'code': 'PGRST116',
      });
    }
    return _answer(request, 200, rows.first);
  }

  /// Keeps inserted rows, so the pull that follows a push lists them.
  void _insert(String table, http.Request request) {
    final body = jsonDecode(request.body);
    (tables[table] ??= []).addAll([
      for (final row in body is List ? body : [body])
        {
          ...(row as Map).cast<String, Object?>(),
          'updated_at': '2026-06-01T00:00:00Z',
        },
    ]);
  }

  http.StreamedResponse _answer(
    http.BaseRequest request,
    int status,
    Object? body,
  ) => http.StreamedResponse(
    Stream.value(utf8.encode(jsonEncode(body))),
    status,
    request: request,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

String _jwt(String userId, int exp) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${part({'sub': userId, 'role': 'authenticated', 'exp': exp})}.sig';
}

Map<String, Object?> _user(String id) => {
  'id': id,
  'aud': 'authenticated',
  'app_metadata': <String, Object?>{},
  'user_metadata': <String, Object?>{},
  'created_at': '2026-01-01T00:00:00Z',
};

/// A session of [userId] whose token runs out in [left].
Map<String, Object?> sessionJson(String userId, Duration left) {
  final exp = DateTime.now().add(left).millisecondsSinceEpoch ~/ 1000;
  return {
    'access_token': _jwt(userId, exp),
    'token_type': 'bearer',
    'expires_in': 3600,
    'expires_at': exp,
    'refresh_token': 'refresh',
    'user': _user(userId),
  };
}

/// A client with a restored session of [userId] that talks to [server], behind
/// the app's own HTTP client (without the pause before a second try).
///
/// With [expired] the token has already run out: the SDK renews it before it
/// sends anything.
Future<SupabaseClient> signedInClient(
  String userId,
  http.BaseClient server, {
  bool expired = false,
}) async {
  final backend = BackendHttpClient(
    inner: server,
    limits: const BackendLimits(retryDelay: Duration.zero),
  );
  final client = SupabaseClient(
    'http://localhost:54321',
    'anon',
    httpClient: backend,
    authOptions: const AuthClientOptions(authFlowType: AuthFlowType.implicit),
  );
  backendHttpClients[client] = backend;
  await client.auth.recoverSession(
    jsonEncode(sessionJson(userId, const Duration(hours: 1))),
  );
  if (expired) {
    // As if the hour had passed; only the fields gotrue reads change.
    client.auth.currentSession!.expiresAt =
        sessionJson(userId, const Duration(hours: -1))['expires_at']! as int;
  }
  return client;
}
