/// Battuta — turns a performance into the frames followers receive, and the
/// frames back into something to perform.
library;

import 'dart:convert';

import 'package:battuta/features/live_session/domain/performance_plan.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/sync/domain/models/live_frames.dart';

/// Song and section data a follower has no use for (and a director may not
/// want to hand out) stays at home: notes, rehearsal notes, cover, owner.
LiveSongSnapshot snapshotOf(PerformanceSong perf) {
  final song = perf.song;
  return LiveSongSnapshot(
    itemId: perf.itemId,
    songId: perf.songId,
    title: perf.title,
    artist: song?.artist ?? '',
    key: perf.key,
    songKey: song?.key ?? perf.key,
    semitones: perf.semitones,
    tempo: perf.tempo,
    beats: perf.timeSignature.$1,
    beatValue: perf.timeSignature.$2,
    // Plain maps (the freezed `toJson` leaves nested objects unconverted).
    sections: [
      for (final s in song?.sections ?? const <SongSection>[])
        jsonDecode(jsonEncode(s.copyWith(rehearsalNotes: null).toJson()))
            as Map<String, dynamic>,
    ],
    missing: song == null,
  );
}

LiveSessionFrame sessionFrameOf(PerformancePlan plan, String directorName) =>
    LiveSessionFrame(
      directorName: directorName,
      setlistTitle: plan.title,
      songs: [for (final s in plan.songs) snapshotOf(s)],
    );

/// The plan a follower performs for [frame]. The songs live only in memory:
/// nothing reaches the follower's library.
PerformancePlan planFromSession(LiveSessionFrame frame) => PerformancePlan([
  for (final s in frame.songs) _songFromSnapshot(s),
], title: frame.setlistTitle);

PerformanceSong _songFromSnapshot(LiveSongSnapshot s) {
  final timeSignature = (s.beats, s.beatValue);
  if (s.missing) {
    return PerformanceSong(
      itemId: s.itemId,
      songId: s.songId,
      title: s.title,
      key: s.key,
      semitones: 0,
      tempo: s.tempo,
      timeSignature: timeSignature,
      cues: const [],
    );
  }
  final song = Song(
    id: s.songId,
    title: s.title,
    artist: s.artist,
    key: s.songKey,
    tempo: s.tempo,
    timeSignature: timeSignature,
    sections: [
      for (final j in s.sections)
        // A section that does not parse is skipped; the song still shows.
        ?_sectionOrNull(j),
    ],
    createdAt: DateTime.fromMillisecondsSinceEpoch(0),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
  );
  return PerformanceSong(
    itemId: s.itemId,
    songId: s.songId,
    title: s.title,
    song: song,
    key: s.key,
    semitones: s.semitones,
    tempo: s.tempo,
    timeSignature: timeSignature,
    cues: PerformancePlan.cuesOf(song),
  );
}

SongSection? _sectionOrNull(Map<String, dynamic> json) {
  try {
    return SongSection.fromJson(json);
  } catch (_) {
    return null;
  }
}
