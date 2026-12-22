import 'dart:convert';

import 'package:battuta/features/sync/domain/models/live_frames.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const snapshot = LiveSongSnapshot(
    itemId: 'i1',
    songId: 'a',
    title: 'Way Maker',
    artist: 'Sinach',
    key: 'G',
    songKey: 'E',
    semitones: 3,
    tempo: 68,
    beats: 6,
    beatValue: 8,
    sections: [
      {'id': 's1', 'name': 'Verse', 'orderIndex': 0, 'lyrics': '[E]You are'},
    ],
  );

  group('LiveFrames', () {
    test('a session frame round-trips with its song snapshots', () {
      const frame = LiveSessionFrame(
        directorName: 'Joel iPad',
        setlistTitle: 'Sunday',
        songs: [snapshot],
      );

      final json = jsonDecode(LiveFrames.encode(frame)) as Map;
      expect(json['v'], 2);
      expect(json['type'], 'session');

      final decoded = LiveFrames.decode(LiveFrames.encode(frame));
      expect(decoded, isA<LiveSessionFrame>());
      final session = decoded! as LiveSessionFrame;
      expect(session.directorName, 'Joel iPad');
      expect(session.setlistTitle, 'Sunday');
      final song = session.songs.single;
      expect(song.title, 'Way Maker');
      expect(song.key, 'G');
      expect(song.songKey, 'E');
      expect(song.semitones, 3);
      expect((song.beats, song.beatValue), (6, 8));
      expect(song.sections.single['lyrics'], '[E]You are');
      expect(song.missing, isFalse);
    });

    test('a position frame round-trips', () {
      const frame = LivePositionFrame(
        songIndex: 2,
        cueIndex: 3,
        scrolling: true,
        speed: 1.2,
        progress: 0.4,
        seq: 17,
      );
      expect(LiveFrames.decode(LiveFrames.encode(frame)), frame);
    });

    test('progress is kept between 0 and 1', () {
      final text = jsonEncode({
        'v': 2,
        'type': 'position',
        'songIndex': 0,
        'cueIndex': 0,
        'scrolling': false,
        'speed': 1,
        'progress': 7,
        'seq': 1,
      });
      expect((LiveFrames.decode(text)! as LivePositionFrame).progress, 1);
    });

    test('a cue frame round-trips', () {
      expect(
        LiveFrames.decode(LiveFrames.encode(const LiveCueFrame('Coro'))),
        const LiveCueFrame('Coro'),
      );
    });

    test('frames without v: 2 are unsupported', () {
      // What a v1 director sent.
      expect(
        LiveFrames.decode(jsonEncode({'type': 'jump', 'sectionId': 'coro'})),
        isA<LiveUnsupportedFrame>(),
      );
      expect(
        LiveFrames.decode(jsonEncode({'v': 3, 'type': 'position'})),
        isA<LiveUnsupportedFrame>(),
      );
    });

    test('garbage and unknown types are ignored', () {
      expect(LiveFrames.decode('not json'), isNull);
      expect(LiveFrames.decode('[1, 2]'), isNull);
      expect(LiveFrames.decode(jsonEncode({'v': 2, 'type': 'dance'})), isNull);
      // A known type with a broken body.
      expect(
        LiveFrames.decode(jsonEncode({'v': 2, 'type': 'position'})),
        isNull,
      );
    });
  });
}
