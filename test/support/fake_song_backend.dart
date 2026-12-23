/// An in-memory song backend that behaves like the real one where the sync
/// depends on it: server stamps with microseconds, `created_at` set on insert,
/// cascading deletes, row ownership and visibility, and conditional updates.
///
/// One instance serves every device and account of a test; the account of a
/// request is the subject of its token.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

/// A request about to be answered.
class BackendRequest {
  BackendRequest(this.method, this.table, this.url, this.user, this.body);

  final String method;
  final String table;
  final Uri url;
  final String user;
  final Object? body;

  bool get isWrite => method != 'GET';
}

/// An HTTP error instead of an answer.
class BackendError {
  const BackendError(this.status, this.code, this.message);

  final int status;
  final String code;
  final String message;
}

const _noParent = BackendError(
  409,
  '23503',
  'insert or update violates foreign key constraint',
);

const _refused = BackendError(
  403,
  '42501',
  'new row violates row-level security policy',
);

class FakeSongBackend extends http.BaseClient {
  final Map<String, List<Map<String, dynamic>>> tables = {};

  /// The organizations of each account.
  final Map<String, List<String>> orgs = {};

  /// Every request that changed something, as `METHOD table`.
  final List<String> writes = [];

  /// Every request, as `METHOD table?query`.
  final List<String> log = [];

  /// Runs before a request is applied.
  FutureOr<void> Function(BackendRequest request)? before;

  /// The connection drops before the request is applied.
  bool Function(BackendRequest request)? fail;

  /// The request is applied and its answer never arrives.
  bool Function(BackendRequest request)? loseAnswer;

  /// The request is answered with an error.
  BackendError? Function(BackendRequest request)? error;

  /// Updates of scores that row security lets match no row.
  bool refuseScoreUpdates = false;

  int _tick = 0;

  /// The server's clock: later at every call, with microseconds.
  String _now() =>
      DateTime.utc(2026)
          .add(Duration(seconds: ++_tick, microseconds: 123))
          .toIso8601String()
          .replaceFirst('Z', '+00:00');

  List<Map<String, dynamic>> rows(String table) => tables[table] ??= [];

  /// The active scores of the version [versionId].
  List<Map<String, dynamic>> scoresOf(String versionId) => [
    for (final row in rows('scores'))
      if (row['version_id'] == versionId && row['deleted_at'] == null) row,
  ];

  Map<String, dynamic>? version(String id) =>
      rows('song_versions').where((r) => r['id'] == id).firstOrNull;

  /// A score written by somebody else than the sync under test (an online
  /// fork, or another device).
  Map<String, dynamic> insertScore(Map<String, dynamic> row) {
    final stamp = _now();
    final stored = {
      'deleted_at': null,
      ...row,
      'created_at': stamp,
      'updated_at': stamp,
    };
    rows('scores').add(stored);
    return stored;
  }

  /// Changes a row the way any writer would: the server stamps it.
  void touch(Map<String, dynamic> row, Map<String, dynamic> changes) => row
    ..addAll(changes)
    ..['updated_at'] = _now();

  /// Puts [versionId] in the repertoire of [organizationId].
  void publish(String versionId, String organizationId) {
    rows('organization_repertoire')
        .add({'organization_id': organizationId, 'version_id': versionId});
  }

  void unpublish(String versionId) =>
      rows('organization_repertoire')
          .removeWhere((r) => r['version_id'] == versionId);

  bool _sees(String user, String? versionId) {
    final v = versionId == null ? null : version(versionId);
    if (v == null) return false;
    return v['owner_id'] == user ||
        v['visibility'] == 'public' ||
        rows('organization_repertoire').any(
          (r) =>
              r['version_id'] == versionId &&
              (orgs[user] ?? const []).contains(r['organization_id']),
        );
  }

  bool _owns(String user, String table, Map<String, dynamic> row) =>
      switch (table) {
        'song_versions' => row['owner_id'] == user,
        'scores' => version(row['version_id'] as String)?['owner_id'] == user,
        'version_shares' || 'organization_repertoire' =>
          version(row['version_id'] as String)?['owner_id'] == user,
        'songs' => row['created_by'] == user,
        _ => true,
      };

  List<Map<String, dynamic>> _visible(String user, String table) => [
    // Every account is active, unless the test adds its profile row.
    if (table == 'profiles' && !rows(table).any((r) => r['id'] == user))
      {'id': user, 'deactivated_at': null},
    for (final row in rows(table))
      if (switch (table) {
        'song_versions' => _sees(user, row['id'] as String),
        'scores' => _sees(user, row['version_id'] as String),
        'organization_repertoire' => (orgs[user] ?? const []).contains(
          row['organization_id'],
        ),
        'profiles' => row['id'] == user,
        // A personal setlist is its owner's alone.
        'setlists' => row['owner_id'] == null || row['owner_id'] == user,
        _ => true,
      })
        row,
  ];

  static bool _matches(Map<String, dynamic> row, Uri url) {
    for (final MapEntry(:key, :value) in url.queryParameters.entries) {
      if (const {'select', 'order', 'offset', 'limit'}.contains(key)) continue;
      final cell = row[key];
      if (value.startsWith('eq.')) {
        final wanted = value.substring(3);
        final equal = key == 'updated_at'
            ? DateTime.parse('$cell') == DateTime.parse(wanted)
            : '$cell' == wanted;
        if (!equal) return false;
      } else if (value.startsWith('in.(')) {
        final wanted = value
            .substring(4, value.length - 1)
            .split(',')
            .map((v) => v.replaceAll('"', ''));
        if (!wanted.contains('$cell')) return false;
      } else if (value == 'not.is.null') {
        if (cell == null) return false;
      } else {
        throw StateError('Unknown filter $key=$value');
      }
    }
    return true;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final table = request.url.pathSegments.last;
    final token = (request.headers['Authorization'] ?? '').split('.');
    final user = token.length < 2
        ? ''
        : (jsonDecode(
                utf8.decode(base64Url.decode(base64Url.normalize(token[1]))),
              ) as Map<String, dynamic>)['sub']
              as String;
    final body = request is http.Request && request.body.isNotEmpty
        ? jsonDecode(request.body)
        : null;
    final asked = BackendRequest(
      request.method,
      table,
      request.url,
      user,
      body,
    );
    log.add('${request.method} $table?${request.url.query}');
    await before?.call(asked);
    if (fail?.call(asked) ?? false) {
      throw const SocketException('Failed host lookup');
    }
    if (error?.call(asked) case final BackendError failure) {
      return _fail(request, failure);
    }
    final response = _handle(request, asked);
    if (loseAnswer?.call(asked) ?? false) {
      throw const SocketException('Connection reset by peer');
    }
    return response;
  }

  http.StreamedResponse _handle(
    http.BaseRequest request,
    BackendRequest asked,
  ) {
    final BackendRequest(:table, :user, :url) = asked;
    if (url.pathSegments.contains('auth')) {
      return _answer(request, table == 'logout' ? 204 : 200, const {});
    }
    if (url.pathSegments.contains('rpc')) {
      return _rpc(request, asked);
    }
    switch (request.method) {
      case 'GET':
        final found = [
          for (final row in _visible(user, table))
            if (_matches(row, url)) _embed(table, row, url),
        ];
        final offset = int.tryParse(url.queryParameters['offset'] ?? '') ?? 0;
        return _rows(request, found.skip(offset).toList());
      case 'POST':
        final sent = asked.body!;
        final added = <Map<String, dynamic>>[];
        for (final raw in sent is List ? sent : [sent]) {
          final row = {...(raw as Map).cast<String, dynamic>()};
          if (row['id'] != null &&
              rows(table).any((r) => r['id'] == row['id'])) {
            // Row security is checked before the unique index.
            if (!_insertable(user, table, row)) {
              return _fail(request, _refused);
            }
            // An upsert.
            if (request.headers['Prefer']?.contains('merge-duplicates') ??
                false) {
              if (_dangles(table, row)) return _fail(request, _noParent);
              final stored = rows(table)
                  .firstWhere((r) => r['id'] == row['id']);
              touch(stored, row);
              added.add(stored);
              continue;
            }
            return _fail(
              request,
              const BackendError(409, '23505', 'duplicate key value'),
            );
          }
          if (!_insertable(user, table, row)) return _fail(request, _refused);
          if (_dangles(table, row)) return _fail(request, _noParent);
          final stamp = _now();
          row
            ..['created_at'] = stamp
            ..['updated_at'] = stamp;
          rows(table).add(row);
          added.add(row);
        }
        writes.add('POST $table');
        return _rows(request, added, status: 201);
      case 'PATCH':
        if (table == 'scores' && refuseScoreUpdates) {
          return _rows(request, const []);
        }
        final changed = [
          for (final row in rows(table))
            if (_matches(row, url) && _owns(user, table, row)) row,
        ];
        for (final row in changed) {
          touch(row, (asked.body! as Map).cast<String, dynamic>());
        }
        if (changed.isNotEmpty) writes.add('PATCH $table');
        return _rows(request, changed);
      case 'DELETE':
        final gone = [
          for (final row in rows(table))
            if (_matches(row, url) && _owns(user, table, row)) row,
        ];
        rows(table).removeWhere(gone.contains);
        if (table == 'song_versions') {
          final ids = {for (final row in gone) row['id']};
          for (final child in const [
            'scores',
            'version_shares',
            'organization_repertoire',
          ]) {
            rows(child).removeWhere((r) => ids.contains(r['version_id']));
          }
          for (final item in rows('setlist_items')) {
            if (ids.contains(item['version_id'])) item['version_id'] = null;
          }
        }
        if (gone.isNotEmpty) writes.add('DELETE $table');
        return _rows(request, gone);
    }
    throw StateError('Unknown request ${request.method} $url');
  }

  bool _insertable(String user, String table, Map<String, dynamic> row) =>
      switch (table) {
        'song_versions' => row['owner_id'] == user,
        'scores' => version(row['version_id'] as String)?['owner_id'] == user,
        _ => true,
      };

  /// A setlist entry that links to no version.
  bool _dangles(String table, Map<String, dynamic> row) =>
      table == 'setlist_items' &&
      row['version_id'] != null &&
      version(row['version_id'] as String) == null;

  http.StreamedResponse _rpc(http.BaseRequest request, BackendRequest asked) {
    final params = (asked.body as Map?)?.cast<String, dynamic>() ?? const {};
    switch (asked.table) {
      case 'my_organizations':
        return _answer(request, 200, [
          for (final id in orgs[asked.user] ?? const <String>[]) {'id': id},
        ]);
      case 'find_or_create_song':
        var song = rows('songs')
            .where(
              (s) =>
                  s['title'] == params['p_title'] &&
                  s['artist'] == params['p_artist'],
            )
            .firstOrNull;
        if (song == null) {
          song = {
            'id': const Uuid().v4(),
            'title': params['p_title'],
            'artist': params['p_artist'],
            'created_by': asked.user,
          };
          rows('songs').add(song);
          writes.add('POST songs');
        }
        return _answer(request, 200, song['id']);
    }
    throw StateError('Unknown rpc ${asked.table}');
  }

  Map<String, dynamic> _embed(String table, Map<String, dynamic> row, Uri url) {
    final select = url.queryParameters['select'] ?? '';
    return {
      ...row,
      if (table == 'song_versions' && select.contains('songs('))
        'songs': rows('songs')
            .where((s) => s['id'] == row['song_id'])
            .firstOrNull,
      if (table == 'song_versions' && select.contains('version_shares('))
        'version_shares': [
          for (final s in rows('version_shares'))
            if (s['version_id'] == row['id']) s,
        ],
      if (table == 'setlists')
        'setlist_items': [
          for (final item in rows('setlist_items'))
            if (item['setlist_id'] == row['id']) item,
        ],
    };
  }

  /// A list of rows, or the only one when a single object was asked for.
  http.StreamedResponse _rows(
    http.BaseRequest request,
    List<Map<String, dynamic>> found, {
    int status = 200,
  }) {
    if (!(request.headers['Accept']?.contains('pgrst.object') ?? false)) {
      return _answer(request, status, found);
    }
    if (found.length != 1) {
      return _fail(
        request,
        const BackendError(
          406,
          'PGRST116',
          'JSON object requested, multiple (or no) rows returned',
        ),
      );
    }
    return _answer(request, status, found.single);
  }

  http.StreamedResponse _fail(http.BaseRequest request, BackendError failure) =>
      _answer(request, failure.status, {
        'message': failure.message,
        'code': failure.code,
      });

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
