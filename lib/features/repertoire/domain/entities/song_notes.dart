/// Battuta — Whether stored notation still fits the chords of its song.
///
/// Notes are stored with the chords they were written for (their *basis*).
/// They fit while the song still has those chords, measure for measure.
library;

import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_quality.dart';
import 'package:battuta/features/repertoire/domain/entities/musical_key.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/domain/services/song_transposer.dart';
import 'package:battuta/features/score/domain/entities/chord_symbol.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:collection/collection.dart';

/// Key of the basis in [Score.metadata].
const String chordBasisKey = 'chordBasis';

/// The part of [song] its notes depend on: the time signature and, in order,
/// each section id with its chords. Title, lyrics, tempo, section names,
/// repeats and the spelling of a note (C# or Db) are left out.
Map<String, Object?> chordBasisOf(Song song) => {
  'timeSignature': [song.timeSignature.$1, song.timeSignature.$2],
  'sections': [
    for (final section in song.sections)
      {
        'id': section.id,
        'chords': [for (final chord in section.chords) _chordBasis(chord)],
      },
  ],
};

/// Compares the decoded values: the order of the keys does not matter.
bool sameChordBasis(Object? a, Object? b) =>
    const DeepCollectionEquality().equals(a, b);

/// `song.toScore()` with the events of [stored], or `null` when the notes do
/// not fit the song. Title, key, tempo and chord names come from the song.
Score? fittedScore(Song song, Score stored) {
  if (!sameChordBasis(stored.metadata[chordBasisKey], chordBasisOf(song))) {
    return null;
  }
  final chords = song.toScore();
  if (stored.sections.length != chords.sections.length) return null;
  for (var i = 0; i < chords.sections.length; i++) {
    if (stored.sections[i].measures.length !=
        chords.sections[i].measures.length) {
      return null;
    }
  }
  return chords.copyWith(
    sections: [
      for (final (i, section) in chords.sections.indexed)
        section.copyWith(
          measures: [
            for (final (j, measure) in section.measures.indexed)
              measure.copyWith(events: stored.sections[i].measures[j].events),
          ],
        ),
    ],
  );
}

/// Whether saving [after] over [before] stops notes that fit from fitting.
bool setsNotesAside(
  Score stored, {
  required Song before,
  required Song after,
}) => fittedScore(before, stored) != null && fittedScore(after, stored) == null;

/// Whether a preview of [shown] spells its notes with sharps: as its key does,
/// unless the user prefers flats.
bool spellsSharps(Song shown, {bool preferFlats = false}) {
  if (preferFlats) return false;
  try {
    return MusicalKey.fromString(shown.key).useSharps;
  } catch (_) {
    return !shown.key.contains('b');
  }
}

/// [score] with every note moved by [semitones]. Nothing else changes.
Score transposeNotes(Score score, int semitones, {required bool preferSharps}) {
  if (semitones == 0) return score;
  return score.copyWith(
    sections: [
      for (final section in score.sections)
        section.copyWith(
          measures: [
            for (final measure in section.measures)
              measure.copyWith(
                events: [
                  for (final event in measure.events)
                    event.copyWith(
                      pitch: event.pitch?.transposeChromatic(
                        semitones,
                        preferSharps: preferSharps,
                      ),
                    ),
                ],
              ),
          ],
        ),
    ],
  );
}

/// What a page shows and exports for [shown], the preview of [original] moved
/// by [semitones]: the chords of [shown], with the [stored] notes moved by the
/// same interval when they fit [original]. Nothing is stored.
Score scoreForSong(
  Song original,
  Song shown,
  Score? stored,
  int semitones, {
  bool preferFlats = false,
}) {
  final chords = shown.toScore();
  final fitted = stored == null ? null : fittedScore(original, stored);
  if (fitted == null) return chords;
  final notes = transposeNotes(
    fitted,
    semitones,
    preferSharps: spellsSharps(shown, preferFlats: preferFlats),
  );
  return chords.copyWith(
    sections: [
      for (final (i, section) in chords.sections.indexed)
        section.copyWith(
          measures: [
            for (final (j, measure) in section.measures.indexed)
              measure.copyWith(events: notes.sections[i].measures[j].events),
          ],
        ),
    ],
  );
}

/// [stored] notes that no longer fit the song, as they were saved, moved by the
/// [semitones] of the preview [shown].
Score savedScore(
  Score stored,
  Song shown,
  int semitones, {
  bool preferFlats = false,
}) {
  if (semitones == 0) return stored;
  final sharps = spellsSharps(shown, preferFlats: preferFlats);
  String move(String note) =>
      SongTransposer.transposeNote(note, semitones, preferSharps: sharps);
  final notes = transposeNotes(stored, semitones, preferSharps: sharps);
  return notes.copyWith(
    keySignature: SongTransposer.transposeChordString(
      stored.keySignature,
      semitones,
      preferSharps: sharps,
    ),
    sections: [
      for (final section in notes.sections)
        section.copyWith(
          measures: [
            for (final measure in section.measures)
              measure.copyWith(
                chords: [
                  for (final chord in measure.chords)
                    ChordSymbol(
                      root: move(chord.root),
                      quality: chord.quality,
                      bass: switch (chord.bass) {
                        final bass? => move(bass),
                        null => null,
                      },
                      tickOffset: chord.tickOffset,
                    ),
                ],
              ),
          ],
        ),
    ],
  );
}

/// A root or bass as a pitch class; an unknown one stays as its text.
String _pitchClass(String note) => SongTransposer.transposeNote(note, 0);

Map<String, Object?> _chordBasis(ChordCell chord) => {
  'root': _pitchClass(chord.root),
  'quality': chord.quality.name,
  'bass': switch (chord.bass) {
    final bass? => _pitchClass(bass),
    null => null,
  },
  'extensions': chord.extensions,
  'beats': chord.beats,
  if (chord.quality == ChordQuality.custom) 'label': _labelSuffix(chord),
};

/// The custom label without its root and bass, split as
/// [SongTransposer.transposeChord] does; a label that does not start with the
/// root (e.g. "N.C.") stays whole.
String? _labelSuffix(ChordCell chord) {
  final label = chord.customLabel?.trim();
  if (label == null ||
      !label.toLowerCase().startsWith(chord.root.toLowerCase())) {
    return label;
  }
  final rest = label.substring(chord.root.length);
  final slash = rest.indexOf('/');
  return slash < 0 ? rest : rest.substring(0, slash);
}
