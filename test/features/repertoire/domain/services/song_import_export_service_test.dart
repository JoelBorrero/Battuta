import 'dart:convert';

import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/entities/song_visibility.dart';
import 'package:battuta/features/repertoire/domain/services/song_import_export_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SongImportExportService', () {
    late Song testSong;

    setUp(() {
      testSong = Song(
        id: 'test-song-1',
        title: 'Cornerstone',
        artist: 'Hillsong Worship',
        key: 'C',
        tempo: 71,
        timeSignature: (4, 4),
        tags: const ['worship', 'faith'],
        sections: const [
          SongSection(
            id: 'sec-1',
            name: 'Verse 1',
            chords: [
              ChordCell(root: 'C'),
              ChordCell(root: 'F'),
              ChordCell(root: 'G'),
            ],
            lyrics: '[C]My hope is built on [F]nothing less than [G]Jesus blood',
            orderIndex: 0,
          ),
          SongSection(
            id: 'sec-2',
            name: 'Chorus',
            repeatCount: 2,
            chords: [
              ChordCell(root: 'C'),
              ChordCell(root: 'Am'),
              ChordCell(root: 'F'),
              ChordCell(root: 'G'),
            ],
            lyrics: '[C]Christ alone [Am]cornerstone [F]weak made strong in the [G]Savior',
            orderIndex: 1,
          ),
        ],
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );
    });

    test('exports single song to JSON and imports it back losslessly', () {
      final jsonString = SongImportExportService.exportSongToJson(testSong);

      expect(SongImportExportService.isJson(jsonString), isTrue);

      final importedSong = SongImportExportService.parseSong(jsonString);

      expect(importedSong.id, testSong.id);
      expect(importedSong.title, testSong.title);
      expect(importedSong.artist, testSong.artist);
      expect(importedSong.key, testSong.key);
      expect(importedSong.tempo, testSong.tempo);
      expect(importedSong.sections.length, 2);
      expect(importedSong.sections[1].repeatCount, 2);
    });

    test('exports multiple songs to repertoire JSON backup and imports them back', () {
      final secondSong = testSong.copyWith(
        id: 'test-song-2',
        title: 'Build My Life',
        key: 'G',
      );

      final jsonArrayString = SongImportExportService.exportRepertoireToJson([testSong, secondSong]);

      expect(SongImportExportService.isJson(jsonArrayString), isTrue);

      final importedList = SongImportExportService.parseMultipleSongs(jsonArrayString);

      expect(importedList.length, 2);
      expect(importedList[0].title, 'Cornerstone');
      expect(importedList[1].title, 'Build My Life');
      expect(importedList[1].key, 'G');
    });

    test('parses plain text sheet with // comments into Song', () {
      const plainText = '''
// Title: Goodness of God
// Artist: Bethel Music
// Key: Ab
// Tempo: 70
// Time: 4/4

// Verse 1
[Ab]I love You Lord oh Your [Db]mercy never [Ab]fails

// Chorus (2x)
[Db]All my life You have been [Ab]faithful
''';

      expect(SongImportExportService.isJson(plainText), isFalse);

      final song = SongImportExportService.parseSong(plainText);

      expect(song.title, 'Goodness of God');
      expect(song.artist, 'Bethel Music');
      expect(song.key, 'Ab');
      expect(song.tempo, 70);
      expect(song.sections.length, 2);
      expect(song.sections[1].repeatCount, 2);
    });

    test('sanitizes external JSON with missing fields, string time signatures, and no IDs', () {
      final looseJson = jsonEncode({
        'title': 'Imported Hymn',
        'key': 'D',
        'timeSignature': '3/4',
        'sections': [
          {
            'name': 'Verse 1',
            'lyrics': '[D]Come thou fount of every blessing',
          }
        ],
      });

      final song = SongImportExportService.parseSong(looseJson);

      expect(song.title, 'Imported Hymn');
      expect(song.key, 'D');
      expect(song.timeSignature, (3, 4));
      expect(song.id, isNotEmpty);
      expect(song.sections.length, 1);
      expect(song.sections.first.id, isNotEmpty);
      expect(song.sections.first.orderIndex, 0);
    });

    test('an imported file never carries the exporter\'s ownership or sharing', () {
      final exported = jsonDecode(
        SongImportExportService.exportSongToJson(
          testSong.copyWith(
            songWorkId: 'work-1',
            ownerId: 'someone-else',
            label: 'Their arrangement',
            visibility: SongVisibility.public,
            forkedFromVersionId: 'v0',
            sharedOrganizationIds: const ['o1'],
          ),
        ),
      ) as Map<String, dynamic>;
      expect(exported['ownerId'], 'someone-else');

      final imported = SongImportExportService.parseSong(jsonEncode(exported));
      expect(imported.ownerId, isNull);
      expect(imported.songWorkId, isNull);
      expect(imported.label, 'Original');
      expect(imported.visibility, SongVisibility.private);
      expect(imported.forkedFromVersionId, isNull);
      expect(imported.sharedOrganizationIds, isEmpty);
      expect(imported.title, 'Cornerstone');
    });
  });

  group('import dates', () {
    final song = Song(
      id: 'a',
      title: 'A',
      artist: 'B',
      key: 'C',
      tempo: 90,
      createdAt: DateTime(2026, 3, 1, 9),
      updatedAt: DateTime(2026, 3, 1, 9, 30),
    );

    test('both exports write the dates in UTC', () {
      for (final json in [
        SongImportExportService.exportSongToJson(song),
        SongImportExportService.exportRepertoireToJson([song]),
      ]) {
        final back = SongImportExportService.parseMultipleSongs(json).single;
        expect(back.updatedAt.isUtc, isTrue);
        expect(back.createdAt.isUtc, isTrue);
        expect(back.updatedAt.isAtSameMomentAs(song.updatedAt), isTrue);
        expect(back.createdAt.isAtSameMomentAs(song.createdAt), isTrue);
      }
    });

    test('parsing tells which songs had no valid updatedAt', () {
      final backup = SongImportExportService.parseBackup(
        jsonEncode([
          {'id': 'zoned', 'updatedAt': '2026-03-01T19:00:00+09:00'},
          {'id': 'local', 'updatedAt': '2026-03-01T10:00:00'},
          {'id': 'none'},
          {'id': 'bad', 'updatedAt': 'yesterday'},
          {'id': 'number', 'updatedAt': 3},
        ]),
      );

      expect(
        [for (final s in backup.songs) backup.undated.contains(s)],
        [false, false, true, true, true],
      );
      expect(backup.songs[0].updatedAt, DateTime.utc(2026, 3, 1, 10));
      expect(backup.songs[1].updatedAt.isUtc, isFalse);
    });

    test('what is left to save parses back with the same dates', () {
      final backup = SongImportExportService.parseBackup(
        jsonEncode([
          {'id': 'zoned', 'updatedAt': '2026-03-01T10:00:00Z'},
          {'id': 'local', 'updatedAt': '2026-03-01T10:00:00.000'},
          {'id': 'none'},
        ]),
      );

      final again = SongImportExportService.parseBackup(
        SongImportExportService.exportRemainingToJson(
          backup.songs,
          backup.undated,
        ),
      );

      expect(
        [for (final s in again.songs) again.undated.contains(s)],
        [false, false, true],
      );
      expect(again.songs[0].updatedAt, backup.songs[0].updatedAt);
      expect(again.songs[1].updatedAt, backup.songs[1].updatedAt);
      expect(again.songs[1].updatedAt.isUtc, isFalse);
    });

    test('sorts into new, mine and view-only, one per stored song', () {
      final entries = SongImportExportService.sortImport(
        [
          song.copyWith(id: 'new'),
          song.copyWith(id: 'mine', key: 'D'),
          song.copyWith(id: 'theirs'),
          song.copyWith(id: 'mine', key: 'E'),
          // An id the stored song had before: the same song again.
          song.copyWith(id: 'old-id', key: 'F'),
        ],
        {
          'mine': song.copyWith(id: 'mine', ownerId: 'me'),
          'old-id': song.copyWith(id: 'mine', ownerId: 'me'),
          'theirs': song.copyWith(id: 'theirs', ownerId: 'them'),
        },
        'me',
      );

      expect(
        [for (final e in entries) (e.toWrite.id, e.toWrite.key, e.kind)],
        [
          ('new', 'C', ImportKind.isNew),
          ('mine', 'F', ImportKind.mine),
          ('theirs', 'C', ImportKind.viewOnly),
        ],
      );
    });

    test('marks the newer copy', () {
      final device = DateTime(2026, 3, 10, 12);
      NewerCopy? of(DateTime file, {bool dated = true}) =>
          SongImportExportService.newerCopy(
            device: device,
            file: file,
            fileDated: dated,
          );
      final utc = device.toUtc();

      expect(of(utc.add(const Duration(minutes: 1))), NewerCopy.file);
      expect(of(utc.subtract(const Duration(minutes: 1))), NewerCopy.device);
      expect(of(utc.add(const Duration(seconds: 59))), isNull);
      expect(of(utc.add(const Duration(days: 1)), dated: false), isNull);
      // A UTC+9 file, 30 minutes after the device's copy.
      final zoned = utc
          .add(const Duration(hours: 9, minutes: 30))
          .toIso8601String()
          .replaceFirst('Z', '+09:00');
      expect(of(DateTime.parse(zoned)), NewerCopy.file);
      // Without a time zone, only beyond 26 hours.
      expect(of(device.add(const Duration(hours: 25))), isNull);
      expect(of(device.subtract(const Duration(hours: 25))), isNull);
      expect(of(device.add(const Duration(hours: 27))), NewerCopy.file);
      expect(of(device.subtract(const Duration(hours: 27))), NewerCopy.device);
    });
  });
}
