import 'dart:convert';

import 'package:battuta/features/live_session/domain/performance_plan.dart';
import 'package:battuta/features/live_session/domain/performance_sync.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final song = Song(
    id: 'a',
    title: 'Way Maker',
    artist: 'Sinach',
    key: 'E',
    tempo: 68,
    timeSignature: (6, 8),
    notes: 'private',
    sections: [
      const SongSection(
        id: 'v',
        name: 'Verse',
        orderIndex: 0,
        lyrics: '[E]You are here',
        rehearsalNotes: 'private rehearsal note',
        chords: [
          ChordCell(root: 'E'),
          ChordCell(root: 'A', bass: 'C#'),
        ],
      ),
      const SongSection(
        id: 'c',
        name: 'Chorus',
        orderIndex: 1,
        repeatCount: 2,
        lyrics: '[A]Way maker',
      ),
    ],
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );
  final setlist = Setlist(
    id: 'set',
    title: 'Sunday',
    items: const [
      SetlistItem(
        id: 'i1',
        songId: 'a',
        orderIndex: 0,
        keyOverride: 'G',
        tempoOverride: 70,
      ),
      SetlistItem(
        id: 'i2',
        songId: 'gone',
        orderIndex: 1,
        titleSnapshot: 'Old song',
      ),
    ],
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );
  final plan = PerformancePlan.fromSetlist(setlist, {'a': song});

  test('the plan carries the setlist title', () {
    expect(plan.title, 'Sunday');
    expect(PerformancePlan.fromSong(song).title, 'Way Maker');
  });

  test('a snapshot has the chart and leaves the private notes behind', () {
    final frame = sessionFrameOf(plan, 'Joel iPad');
    final text = LiveFrames.encode(frame);

    expect(text, isNot(contains('private rehearsal note')));
    expect(text, isNot(contains('private"')));
    final first = frame.songs.first;
    expect(first.key, 'G');
    expect(first.songKey, 'E');
    expect(first.semitones, 3);
    expect(first.tempo, 70);
    expect(first.sections, hasLength(2));
    // Plain JSON all the way down.
    expect(jsonDecode(text), isA<Map<String, dynamic>>());
  });

  test('a song the director lacks is sent as missing', () {
    final frame = sessionFrameOf(plan, 'Joel iPad');
    final gone = frame.songs.last;
    expect(gone.missing, isTrue);
    expect(gone.title, 'Old song');
    expect(gone.sections, isEmpty);
  });

  test('a follower rebuilds the same performance from the frame', () {
    final sent = LiveFrames.decode(
      LiveFrames.encode(sessionFrameOf(plan, 'Joel iPad')),
    )!;
    final rebuilt = planFromSession(sent as LiveSessionFrame);

    expect(rebuilt.title, 'Sunday');
    expect(rebuilt.songs, hasLength(2));
    final first = rebuilt.songs.first;
    final original = plan.songs.first;
    expect(first.title, original.title);
    expect(first.key, 'G');
    expect(first.semitones, 3);
    expect(first.tempo, 70);
    expect(first.timeSignature, (6, 8));
    // Sections in order, repeats expanded: Verse, Chorus (1/2), Chorus (2/2).
    expect(
      [for (final c in first.cues) c.label],
      ['Verse', 'Chorus (1/2)', 'Chorus (2/2)'],
    );
    expect(first.cues.first.section.chords.last.bass, 'C#');
    expect(first.cues.first.section.lyrics, '[E]You are here');
    expect(first.cues.first.section.rehearsalNotes, isNull);
    expect(rebuilt.songs.last.isMissing, isTrue);
  });

  test(
    'a missing song keeps the setlist item\'s own title, else its label',
    () {
      final items = Setlist(
        id: 's',
        title: 'S',
        items: const [
          SetlistItem(
            id: 'x',
            songId: 'gone',
            orderIndex: 0,
            titleSnapshot: 'Old',
          ),
          SetlistItem(
            id: 'y',
            songId: 'gone2',
            orderIndex: 1,
            labelSnapshot: 'Acoustic',
          ),
          SetlistItem(id: 'z', songId: 'gone3', orderIndex: 2),
        ],
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      final frame = sessionFrameOf(PerformancePlan.fromSetlist(items, {}), 'D');
      expect([for (final s in frame.songs) s.title], ['Old', 'Acoustic', '']);
      expect(frame.songs.every((s) => s.missing), isTrue);
    },
  );

  test('a malformed section is skipped and the song still shows', () {
    final frame = sessionFrameOf(plan, 'D');
    final first = frame.songs.first;
    final broken = LiveSongSnapshot(
      itemId: first.itemId,
      songId: first.songId,
      title: first.title,
      key: first.key,
      songKey: first.songKey,
      semitones: first.semitones,
      tempo: first.tempo,
      beats: first.beats,
      beatValue: first.beatValue,
      sections: [
        {'id': 'bad', 'name': 'Bad', 'orderIndex': 'not a number'},
        ...first.sections,
      ],
    );
    final rebuilt = planFromSession(
      LiveSessionFrame(directorName: 'D', setlistTitle: 'S', songs: [broken]),
    );
    expect(rebuilt.songs.single.isMissing, isFalse);
    expect(rebuilt.songs.single.cues.first.label, 'Verse');
    expect(rebuilt.songs.single.cues, hasLength(3));
  });
}
