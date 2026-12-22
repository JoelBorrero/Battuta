/// Battuta — the frames a director sends followers during a Live session
/// (protocol version 2).
///
/// Every frame is one JSON object with `v: 2` and a `type`. The director sends
/// `session` (the set, as song snapshots) when a follower joins and whenever
/// the set changes, `position` on every move, and `cue` with the label of what
/// comes next. Pure Dart: no Flutter, no sockets.
library;

import 'dart:convert';

/// Version stamped on every frame.
const int liveFrameVersion = 2;

/// A frame of the Live protocol.
sealed class LiveFrame {
  const LiveFrame();
}

/// One song of the set as the director plays it, complete enough for a
/// follower that does not have the song to show the chart.
///
/// [sections] are `SongSection` JSON maps in the song's own key; the follower
/// transposes by [semitones] (so it keeps its own sharps / flats choice).
/// [key] is the key the set plays it in. A song the director does not have is
/// sent with [missing] set and no sections.
class LiveSongSnapshot {
  const LiveSongSnapshot({
    required this.itemId,
    required this.songId,
    required this.title,
    required this.key,
    required this.songKey,
    required this.semitones,
    required this.tempo,
    required this.beats,
    required this.beatValue,
    required this.sections,
    this.artist = '',
    this.missing = false,
  });

  final String itemId;
  final String songId;
  final String title;
  final String artist;

  /// The key the set plays the song in.
  final String key;

  /// The key the song is written in.
  final String songKey;

  /// Shift from [songKey] to [key] in semitones.
  final int semitones;
  final int tempo;
  final int beats;
  final int beatValue;
  final List<Map<String, dynamic>> sections;
  final bool missing;

  factory LiveSongSnapshot.fromJson(Map<String, dynamic> json) =>
      LiveSongSnapshot(
        itemId: json['itemId'] as String,
        songId: json['songId'] as String,
        title: json['title'] as String,
        artist: (json['artist'] as String?) ?? '',
        key: json['key'] as String,
        songKey: json['songKey'] as String,
        semitones: (json['semitones'] as num).toInt(),
        tempo: (json['tempo'] as num).toInt(),
        beats: (json['beats'] as num).toInt(),
        beatValue: (json['beatValue'] as num).toInt(),
        sections: [
          for (final s in json['sections'] as List<dynamic>)
            Map<String, dynamic>.from(s as Map),
        ],
        missing: (json['missing'] as bool?) ?? false,
      );

  Map<String, dynamic> toJson() => {
    'itemId': itemId,
    'songId': songId,
    'title': title,
    'artist': artist,
    'key': key,
    'songKey': songKey,
    'semitones': semitones,
    'tempo': tempo,
    'beats': beats,
    'beatValue': beatValue,
    'sections': sections,
    'missing': missing,
  };
}

/// The set the director performs. Sent on join and again when it changes.
class LiveSessionFrame extends LiveFrame {
  const LiveSessionFrame({
    required this.directorName,
    required this.setlistTitle,
    required this.songs,
  });

  final String directorName;
  final String setlistTitle;
  final List<LiveSongSnapshot> songs;
}

/// Where the director is. [seq] grows with every frame, so a follower drops
/// one that arrives late.
class LivePositionFrame extends LiveFrame {
  const LivePositionFrame({
    required this.songIndex,
    required this.cueIndex,
    required this.scrolling,
    required this.speed,
    required this.progress,
    required this.seq,
    this.finished = false,
  });

  final int songIndex;
  final int cueIndex;

  /// Whether the director's chart is auto-scrolling.
  final bool scrolling;

  /// The director's speed adjustment (0.5 to 2.0).
  final double speed;

  /// How far the reading line is through the current section (0 to 1). A
  /// fraction of the section, never pixels: screens differ.
  final double progress;
  final int seq;

  /// The whole set has been played.
  final bool finished;

  LivePositionFrame copyWith({int? seq}) => LivePositionFrame(
    songIndex: songIndex,
    cueIndex: cueIndex,
    scrolling: scrolling,
    speed: speed,
    progress: progress,
    seq: seq ?? this.seq,
    finished: finished,
  );

  @override
  bool operator ==(Object other) =>
      other is LivePositionFrame &&
      other.songIndex == songIndex &&
      other.cueIndex == cueIndex &&
      other.scrolling == scrolling &&
      other.speed == speed &&
      other.progress == progress &&
      other.seq == seq &&
      other.finished == finished;

  @override
  int get hashCode => Object.hash(
    songIndex,
    cueIndex,
    scrolling,
    speed,
    progress,
    seq,
    finished,
  );
}

/// What the director plays next ("Chorus", or the next song's title); empty
/// when nothing follows.
class LiveCueFrame extends LiveFrame {
  const LiveCueFrame(this.label);

  final String label;

  @override
  bool operator ==(Object other) =>
      other is LiveCueFrame && other.label == label;

  @override
  int get hashCode => label.hashCode;
}

/// A frame from a Battuta that speaks another protocol version (or none).
/// Never sent; the follower shows "Update Battuta" for it.
class LiveUnsupportedFrame extends LiveFrame {
  const LiveUnsupportedFrame();
}

/// Turns frames into JSON text and back.
abstract final class LiveFrames {
  static String encode(LiveFrame frame) => jsonEncode(toJson(frame));

  static Map<String, dynamic> toJson(LiveFrame frame) => switch (frame) {
    final LiveSessionFrame f => {
      'v': liveFrameVersion,
      'type': 'session',
      'directorName': f.directorName,
      'setlistTitle': f.setlistTitle,
      'songs': [for (final s in f.songs) s.toJson()],
    },
    final LivePositionFrame f => {
      'v': liveFrameVersion,
      'type': 'position',
      'songIndex': f.songIndex,
      'cueIndex': f.cueIndex,
      'scrolling': f.scrolling,
      'speed': f.speed,
      'progress': f.progress,
      'seq': f.seq,
      'finished': f.finished,
    },
    final LiveCueFrame f => {
      'v': liveFrameVersion,
      'type': 'cue',
      'label': f.label,
    },
    LiveUnsupportedFrame() => {'v': 0, 'type': 'unsupported'},
  };

  /// The frame in [text], [LiveUnsupportedFrame] when it is not version 2, or
  /// `null` when it is not a frame at all (malformed, unknown type).
  static LiveFrame? decode(String text) {
    try {
      final json = jsonDecode(text);
      if (json is! Map<String, dynamic>) return null;
      if (json['v'] != liveFrameVersion) return const LiveUnsupportedFrame();
      return switch (json['type']) {
        'session' => LiveSessionFrame(
          directorName: (json['directorName'] as String?) ?? '',
          setlistTitle: (json['setlistTitle'] as String?) ?? '',
          songs: [
            for (final s in json['songs'] as List<dynamic>)
              LiveSongSnapshot.fromJson(s as Map<String, dynamic>),
          ],
        ),
        'position' => LivePositionFrame(
          songIndex: (json['songIndex'] as num).toInt(),
          cueIndex: (json['cueIndex'] as num).toInt(),
          scrolling: json['scrolling'] as bool,
          speed: (json['speed'] as num).toDouble(),
          progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(
            0.0,
            1.0,
          ),
          seq: (json['seq'] as num).toInt(),
          finished: (json['finished'] as bool?) ?? false,
        ),
        'cue' => LiveCueFrame((json['label'] as String?) ?? ''),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }
}
