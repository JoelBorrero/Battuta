/// Battuta — Song Import & Export Service.
///
/// Provides bidirectional serialization and parsing for songs:
/// - Single and multi-song JSON export and import with format resilience.
/// - Plain text and ChordPro export and import recognizing `//` comments as section headers.
/// - Clipboard-ready formatting for fast sharing between musicians.
library;

import 'dart:convert';

import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/services/song_text_parser.dart';
import 'package:uuid/uuid.dart';

/// What was read about a stored song. Compared as a whole after the question
/// is answered, so that any change to it asks again.
class StoredCopy {
  const StoredCopy(this.song);

  final Song song;

  @override
  bool operator ==(Object other) => other is StoredCopy && other.song == song;

  @override
  int get hashCode => song.hashCode;
}

/// What importing one song of a file would do.
enum ImportKind {
  /// Not stored here.
  isNew,

  /// Stored here and the account may edit it: replaced only after asking.
  mine,

  /// Stored here and read-only: never replaced.
  viewOnly,
}

/// One song of a file and the stored song with its id, if there is one.
class ImportEntry {
  const ImportEntry(this.file, this.stored, this.kind);

  /// The song of the file.
  final Song file;
  final StoredCopy? stored;
  final ImportKind kind;

  /// What an import writes: [file] under the id of the stored song, which can
  /// differ from the one the file has.
  Song get toWrite {
    final id = stored?.song.id;
    return id == null || id == file.id ? file : file.copyWith(id: id);
  }
}

/// Which of two copies of a song is the later one.
enum NewerCopy { device, file }

class SongImportExportService {
  const SongImportExportService._();

  static const _uuid = Uuid();
  static const _jsonEncoder = JsonEncoder.withIndent('  ');

  /// Serializes a single [Song] to formatted JSON.
  static String exportSongToJson(Song song) {
    return _jsonEncoder.convert(_exportJson(song));
  }

  /// Serializes a list of [Song]s to a formatted JSON array (backup format).
  static String exportRepertoireToJson(List<Song> songs) {
    final list = songs.map(_exportJson).toList();
    return _jsonEncoder.convert(list);
  }

  /// Dates leave the device in UTC: without a time zone another one reads them
  /// hours off.
  static Map<String, dynamic> _exportJson(Song song) => song
      .copyWith(
        createdAt: song.createdAt.toUtc(),
        updatedAt: song.updatedAt.toUtc(),
      )
      .toJson();

  /// The songs of an import that are still to be saved, as JSON that parses
  /// back to the same: dates stay with or without a time zone as they came,
  /// and a song of [undated] gets none.
  static String exportRemainingToJson(List<Song> songs, Set<Song> undated) {
    return _jsonEncoder.convert([
      for (final song in songs)
        song.toJson()..removeWhere(
          (key, _) => key == 'updatedAt' && undated.contains(song),
        ),
    ]);
  }

  /// Sorts the songs of a file by what importing them would do. [stored] holds
  /// the stored song found for each id of the file. The same song twice counts
  /// once, with the last copy.
  static List<ImportEntry> sortImport(
    List<Song> songs,
    Map<String, Song> stored,
    String? accountId,
  ) {
    final entries = <String, ImportEntry>{};
    for (final song in songs) {
      final found = stored[song.id];
      entries[found?.id ?? song.id] = switch (found) {
        null => ImportEntry(song, null, ImportKind.isNew),
        _ => ImportEntry(
          song,
          StoredCopy(found),
          found.isEditableBy(accountId)
              ? ImportKind.mine
              : ImportKind.viewOnly,
        ),
      };
    }
    return entries.values.toList();
  }

  /// Which copy to mark as newer: none without a date in the file or when both
  /// are equal to the minute. A file date without a time zone can be hours off,
  /// so it counts only when the two are more than 26 hours apart.
  static NewerCopy? newerCopy({
    required DateTime device,
    required DateTime file,
    required bool fileDated,
  }) {
    if (!fileDated) return null;
    int minute(DateTime d) => d.millisecondsSinceEpoch ~/ 60000;
    final gap = file.difference(device);
    if (!file.isUtc && gap.abs() <= const Duration(hours: 26)) return null;
    if (minute(file) == minute(device)) return null;
    return gap.isNegative ? NewerCopy.device : NewerCopy.file;
  }

  /// Serializes a [Song] to plain text with `//` comment section delimiters
  /// and ChordPro chord brackets.
  static String exportSongToPlainText(Song song) {
    return SongTextParser.toPlainText(song);
  }

  /// Checks if [raw] is valid JSON.
  static bool isJson(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return false;
    try {
      jsonDecode(trimmed);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Parses a single song from either JSON or plain text.
  ///
  /// If [raw] is a JSON array of songs, the first song is returned.
  static Song parseSong(String raw, {String? fallbackTitle}) {
    final trimmed = raw.trim();

    if (isJson(trimmed)) {
      final decoded = jsonDecode(trimmed);
      if (decoded is List && decoded.isNotEmpty) {
        final firstMap = decoded.first;
        if (firstMap is Map<String, dynamic>) {
          return Song.fromJson(_sanitizeSongJson(firstMap));
        } else if (firstMap is Map) {
          return Song.fromJson(_sanitizeSongJson(Map<String, dynamic>.from(firstMap)));
        }
      } else if (decoded is Map<String, dynamic>) {
        return Song.fromJson(_sanitizeSongJson(decoded));
      } else if (decoded is Map) {
        return Song.fromJson(_sanitizeSongJson(Map<String, dynamic>.from(decoded)));
      }
    }

    // Default to plain text parsing
    return SongTextParser.parse(
      rawText: raw,
      fallbackTitle: fallbackTitle,
    );
  }

  /// Parses one or more songs from either JSON (single song or array) or plain text.
  static List<Song> parseMultipleSongs(String raw, {String? fallbackTitle}) =>
      parseBackup(raw, fallbackTitle: fallbackTitle).songs;

  /// [parseMultipleSongs], telling which of the songs had no valid `updatedAt`
  /// and got today's. [undated] compares by identity: two songs of a file can
  /// be equal.
  static ({List<Song> songs, Set<Song> undated}) parseBackup(
    String raw, {
    String? fallbackTitle,
  }) {
    final trimmed = raw.trim();
    final undated = Set<Song>.identity();

    if (isJson(trimmed)) {
      final decoded = jsonDecode(trimmed);
      if (decoded is List || decoded is Map) {
        final songs = <Song>[];
        for (final item in decoded is List ? decoded : [decoded]) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          final song = Song.fromJson(_sanitizeSongJson(map));
          songs.add(song);
          if (!_isDate(map['updatedAt'])) undated.add(song);
        }
        return (songs: songs, undated: undated);
      }
    }

    // Plain text input yields a single song
    return (
      songs: [
        SongTextParser.parse(rawText: raw, fallbackTitle: fallbackTitle),
      ],
      undated: undated,
    );
  }

  static bool _isDate(Object? value) =>
      value is String && DateTime.tryParse(value) != null;

  /// Sanitizes loose or external JSON to guarantee compatibility with [Song.fromJson].
  static Map<String, dynamic> _sanitizeSongJson(Map<String, dynamic> map) {
    final sanitized = Map<String, dynamic>.from(map);

    // An imported file is always a new local-mode song: it must not carry the
    // ownership or sharing of the account that exported it.
    for (final key in const [
      'songWorkId',
      'ownerId',
      'forkedFromVersionId',
      'sharedOrganizationIds',
      'visibility',
      'label',
    ]) {
      sanitized.remove(key);
    }

    // ID
    if (sanitized['id'] == null || (sanitized['id'] as String).trim().isEmpty) {
      sanitized['id'] = _uuid.v4();
    }

    // Title
    if (sanitized['title'] == null || (sanitized['title'] as String).trim().isEmpty) {
      sanitized['title'] = 'Untitled Song';
    }

    // Artist
    if (sanitized['artist'] == null || (sanitized['artist'] as String).trim().isEmpty) {
      sanitized['artist'] = 'Unknown Artist';
    }

    // Key
    if (sanitized['key'] == null || (sanitized['key'] as String).trim().isEmpty) {
      sanitized['key'] = 'C';
    }

    // Tempo
    final tempoVal = sanitized['tempo'];
    if (tempoVal == null || tempoVal is! num || tempoVal <= 0) {
      sanitized['tempo'] = 120;
    } else {
      sanitized['tempo'] = tempoVal.toInt();
    }

    // Time signature: can be {r'$1': 4, r'$2': 4}, or [4, 4], or "4/4"
    final timeSigVal = sanitized['timeSignature'];
    if (timeSigVal is Map) {
      final b1 = timeSigVal[r'$1'] ?? timeSigVal['beats'] ?? 4;
      final b2 = timeSigVal[r'$2'] ?? timeSigVal['beatValue'] ?? 4;
      sanitized['timeSignature'] = {
        r'$1': (b1 is num) ? b1.toInt() : 4,
        r'$2': (b2 is num) ? b2.toInt() : 4,
      };
    } else if (timeSigVal is List && timeSigVal.length >= 2) {
      sanitized['timeSignature'] = {
        r'$1': (timeSigVal[0] is num) ? (timeSigVal[0] as num).toInt() : 4,
        r'$2': (timeSigVal[1] is num) ? (timeSigVal[1] as num).toInt() : 4,
      };
    } else if (timeSigVal is String) {
      final match = RegExp(r'(\d+)\s*/\s*(\d+)').firstMatch(timeSigVal);
      if (match != null) {
        sanitized['timeSignature'] = {
          r'$1': int.tryParse(match.group(1)!) ?? 4,
          r'$2': int.tryParse(match.group(2)!) ?? 4,
        };
      } else {
        sanitized['timeSignature'] = {r'$1': 4, r'$2': 4};
      }
    } else {
      sanitized['timeSignature'] = {r'$1': 4, r'$2': 4};
    }

    // Timestamps
    final nowStr = DateTime.now().toIso8601String();
    if (sanitized['createdAt'] == null) {
      sanitized['createdAt'] = nowStr;
    } else {
      try {
        DateTime.parse(sanitized['createdAt'] as String);
      } catch (_) {
        sanitized['createdAt'] = nowStr;
      }
    }
    if (sanitized['updatedAt'] == null) {
      sanitized['updatedAt'] = nowStr;
    } else {
      try {
        DateTime.parse(sanitized['updatedAt'] as String);
      } catch (_) {
        sanitized['updatedAt'] = nowStr;
      }
    }

    // Tags
    if (sanitized['tags'] is! List) {
      sanitized['tags'] = <String>[];
    } else {
      sanitized['tags'] = (sanitized['tags'] as List).map((e) => e.toString()).toList();
    }

    // Sections
    final rawSections = sanitized['sections'];
    if (rawSections is! List) {
      sanitized['sections'] = <Map<String, dynamic>>[];
    } else {
      final sanitizedSections = <Map<String, dynamic>>[];
      for (var idx = 0; idx < rawSections.length; idx++) {
        final sec = rawSections[idx];
        if (sec is Map) {
          final secMap = Map<String, dynamic>.from(sec);
          if (secMap['id'] == null || (secMap['id'] as String).trim().isEmpty) {
            secMap['id'] = _uuid.v4();
          }
          if (secMap['name'] == null || (secMap['name'] as String).trim().isEmpty) {
            secMap['name'] = 'Section ${idx + 1}';
          }
          if (secMap['orderIndex'] == null || secMap['orderIndex'] is! num) {
            secMap['orderIndex'] = idx;
          } else {
            secMap['orderIndex'] = (secMap['orderIndex'] as num).toInt();
          }
          if (secMap['repeatCount'] == null || secMap['repeatCount'] is! num || (secMap['repeatCount'] as num) < 1) {
            secMap['repeatCount'] = 1;
          } else {
            secMap['repeatCount'] = (secMap['repeatCount'] as num).toInt();
          }
          if (secMap['chords'] is! List) {
            secMap['chords'] = <dynamic>[];
          }
          sanitizedSections.add(secMap);
        }
      }
      sanitized['sections'] = sanitizedSections;
    }

    return sanitized;
  }
}
