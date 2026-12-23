import 'dart:convert';

import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_quality.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/services/song_transposer.dart';
import 'package:battuta/features/score/domain/entities/note_event.dart';
import 'package:battuta/features/score/domain/entities/pitch.dart';
import 'package:battuta/features/score/domain/entities/rhythmic_value.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:flutter_test/flutter_test.dart';

ChordCell _chord(String text, {int beats = 4}) =>
    ChordParser.parseChord(text, beats: beats)!;

Song _song({
  String title = 'Song',
  String key = 'Db',
  (int, int) time = (4, 4),
  List<SongSection>? sections,
}) => Song(
  id: 'a',
  title: title,
  artist: 'Artist',
  key: key,
  tempo: 90,
  timeSignature: time,
  sections: sections ?? _sections(),
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

List<SongSection> _sections({
  String first = 'Db7#11',
  String second = 'Ab/C',
  int lastBeats = 4,
}) => [
  SongSection(
    id: 'verse',
    name: 'Verse',
    chords: [_chord(first), _chord(second)],
    orderIndex: 0,
  ),
  SongSection(
    id: 'chorus',
    name: 'Chorus',
    chords: [
      _chord('Gb'),
      _chord('Bbm7', beats: lastBeats),
    ],
    orderIndex: 1,
  ),
];

/// Notes written for [song], after the trip through the database.
Score _notesFor(Song song) {
  final chords = song.toScore();
  final score = chords.copyWith(
    title: 'Old title',
    sections: [
      for (final section in chords.sections)
        section.copyWith(
          measures: [
            for (final measure in section.measures)
              measure.copyWith(
                events: [
                  NoteEvent.note(
                    id: 'mine-${section.id}-${measure.number}',
                    pitch: Pitch.parse('F#4'),
                    rhythmicValue: RhythmicValue.whole,
                  ),
                ],
              ),
          ],
        ),
    ],
    metadata: {chordBasisKey: chordBasisOf(song)},
  );
  return Score.fromJson(
    jsonDecode(jsonEncode(score.toJson())) as Map<String, dynamic>,
  );
}

void main() {
  final written = _song();
  final stored = _notesFor(written);

  test('notes that fit keep their events under the names of the song', () {
    final now = _song(title: 'New title');
    final fitted = fittedScore(now, stored)!;

    expect(fitted.title, 'New title');
    expect(fitted.sections.first.measures.first.chords, isNotEmpty);
    expect(fitted.allMeasures.map((m) => m.events.single.id), [
      for (final m in stored.allMeasures) m.events.single.id,
    ]);
  });

  test('the order of the keys does not matter', () {
    Object? reorder(Object? value) => switch (value) {
      final Map<dynamic, dynamic> map => {
        for (final key in map.keys.toList().reversed)
          key as String: reorder(map[key]),
      },
      final List<dynamic> list => list.map(reorder).toList(),
      _ => value,
    };
    final reordered = stored.copyWith(
      metadata: reorder(stored.metadata)! as Map<String, dynamic>,
    );
    expect(fittedScore(written, reordered), isNotNull);
  });

  test('lyrics, tempo, key, names and repeats do not matter', () {
    final changed = written.copyWith(
      title: 'x',
      tempo: 140,
      key: 'E',
      sections: [
        for (final s in written.sections)
          s.copyWith(name: 'x', lyrics: 'words', repeatCount: 3),
      ],
    );
    expect(fittedScore(changed, stored), isNotNull);
  });

  test('C# and Db are the same chords', () {
    final sharps = _song(
      sections: _sections(first: 'C#7#11', second: 'G#/C'),
    );
    expect(fittedScore(sharps, stored), isNotNull);
  });

  test('transposing up and back down keeps the notes fitting', () {
    for (final preferSharps in [true, false, null]) {
      final up = SongTransposer.transposeSong(
        written,
        2,
        preferSharps: preferSharps,
      );
      expect(fittedScore(up, stored), isNull);
      final back = SongTransposer.transposeSong(
        up,
        -2,
        preferSharps: preferSharps,
      );
      expect(fittedScore(back, stored), isNotNull, reason: '$preferSharps');
    }
  });

  test('a changed chord does not fit', () {
    final first = written.sections.first;
    Song withChord(ChordCell chord) => written.copyWith(
      sections: [
        first.copyWith(chords: [chord, first.chords.last]),
        written.sections.last,
      ],
    );
    final chord = first.chords.first;
    // The first chord of the chorus, a plain one: no label to differ too.
    Song withPlainChord(ChordCell Function(ChordCell) change) {
      final chorus = written.sections.last;
      return written.copyWith(
        sections: [
          first,
          chorus.copyWith(
            chords: [change(chorus.chords.first), chorus.chords.last],
          ),
        ],
      );
    }

    final changes = {
      'last chord length': _song(sections: _sections(lastBeats: 2)),
      'extension': withChord(chord.copyWith(extensions: ['9'])),
      'custom label': withChord(chord.copyWith(customLabel: 'Db7#9')),
      'label off the root': withChord(chord.copyWith(customLabel: 'N.C.')),
      'quality': _song(sections: _sections(first: 'Dbm7')),
      'bass': _song(sections: _sections(second: 'Ab/Eb')),
      'root alone': withPlainChord((c) => c.copyWith(root: 'G')),
      'quality alone': withPlainChord(
        (c) => c.copyWith(quality: ChordQuality.minor),
      ),
      'unknown bass': _song(sections: _sections(second: 'Ab/9')),
      'time signature': written.copyWith(timeSignature: (3, 4)),
      'section order': written.copyWith(
        sections: written.sections.reversed.toList(),
      ),
      'section id': written.copyWith(
        sections: [
          first.copyWith(id: 'other'),
          written.sections.last,
        ],
      ),
    };
    for (final MapEntry(:key, :value) in changes.entries) {
      expect(fittedScore(value, stored), isNull, reason: key);
    }
  });

  test('notes without a basis, or short of a measure, do not fit', () {
    expect(fittedScore(written, stored.copyWith(metadata: {})), isNull);
    final short = stored.copyWith(
      sections: [
        stored.sections.first.copyWith(
          measures: stored.sections.first.measures.sublist(1),
        ),
        stored.sections.last,
      ],
    );
    expect(fittedScore(written, short), isNull);
  });

  test('notes with a section more or less do not fit', () {
    final fewer = stored.copyWith(sections: [stored.sections.first]);
    final more = stored.copyWith(
      sections: [...stored.sections, stored.sections.last],
    );
    expect(fittedScore(written, fewer), isNull);
    expect(fittedScore(written, more), isNull);
  });

  test('a song without sections, and two sections with one id', () {
    final empty = _song(sections: const []);
    expect(fittedScore(empty, _notesFor(empty)), isNotNull);

    final twice = _song(
      sections: [
        written.sections.first,
        written.sections.last.copyWith(id: 'verse'),
      ],
    );
    final fitted = fittedScore(twice, _notesFor(twice))!;
    expect(fitted.sections, hasLength(2));
    expect(fitted.sections.last.name, 'Chorus');
  });
}
