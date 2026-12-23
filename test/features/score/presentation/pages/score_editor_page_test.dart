import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_quality.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/score/domain/entities/pitch.dart';
import 'package:battuta/features/score/domain/entities/rhythmic_value.dart';
import 'package:battuta/features/score/presentation/pages/score_editor_page.dart';
import 'package:battuta/features/score/presentation/widgets/rhythm_toolbar.dart';
import 'package:battuta/features/score/presentation/widgets/score_playback_bar.dart';
import 'package:battuta/features/score/presentation/widgets/staff_canvas.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/save_harness.dart';

void main() {
  late InMemorySongRepository repository;

  final sampleSong = Song(
    id: 'score-song-1',
    title: 'Holy, Holy, Holy',
    artist: 'Reginald Heber',
    key: 'D',
    tempo: 96,
    timeSignature: (4, 4),
    tags: const ['Hymn', 'Classic'],
    sections: const [
      SongSection(
        id: 'sec-chorus',
        name: 'Chorus',
        repeatCount: 1,
        orderIndex: 0,
        chords: [
          ChordCell(root: 'D', quality: ChordQuality.major, beats: 4),
          ChordCell(root: 'A', quality: ChordQuality.major, beats: 4),
        ],
        lyrics: 'Holy, holy, holy! Lord God Almighty!',
      ),
    ],
    createdAt: DateTime.now(),
    updatedAt: DateTime.now(),
  );

  setUp(() {
    repository = InMemorySongRepository(initialSongs: [sampleSong]);
  });

  Widget buildSubject({required String songId}) {
    return ProviderScope(
      overrides: [songRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(home: ScoreEditorPage(songId: songId)),
    );
  }

  group('ScoreEditorPage', () {
    testWidgets(
      'renders score title, hint banner, StaffCanvas, and RhythmToolbar',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 2048);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(buildSubject(songId: 'score-song-1'));
        await tester.pumpAndSettle();

        expect(find.text('Holy, Holy, Holy (Notation)'), findsOneWidget);
        expect(find.text('Save'), findsNothing);
        expect(
          find.textContaining('Drag noteheads vertically to change pitch'),
          findsOneWidget,
        );
        expect(find.byType(StaffCanvas), findsOneWidget);
        expect(find.byType(ScorePlaybackBar), findsOneWidget);
        expect(find.byType(RhythmToolbar), findsOneWidget);
      },
    );

    testWidgets('ScorePlaybackBar play and mute buttons toggle state', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'score-song-1'));
      await tester.pumpAndSettle();

      // Play button starts playback
      final playBtn = find.byKey(const Key('score_play_pause_btn'));
      expect(playBtn, findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);

      await tester.tap(playBtn);
      await tester.pump();

      expect(find.byIcon(Icons.pause), findsOneWidget);

      // Stop button halts playback
      await tester.tap(find.byKey(const Key('score_stop_btn')));
      await tester.pump();

      expect(find.byIcon(Icons.play_arrow), findsOneWidget);

      // Mute button toggles mute state
      final muteBtn = find.byKey(const Key('score_mute_btn'));
      await tester.tap(muteBtn);
      await tester.pump();

      expect(find.byIcon(Icons.volume_off), findsOneWidget);
    });

    testWidgets('shows song not found for non-existent songId', (tester) async {
      await tester.pumpWidget(buildSubject(songId: 'non-existent-id'));
      await tester.pumpAndSettle();

      expect(find.textContaining('not found'), findsOneWidget);
    });

    testWidgets('editing the notes never writes to the song', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final rich = sampleSong.copyWith(
        sections: const [
          SongSection(
            id: 'sec-chorus',
            name: 'Chorus',
            orderIndex: 0,
            lyrics: 'Holy, holy, holy! Lord God Almighty!',
            rehearsalNotes: 'Hold the last chord',
            chords: [
              ChordCell(root: 'D', beats: 2),
              ChordCell(root: 'G', beats: 2, extensions: ['9']),
              ChordCell(
                root: 'A',
                quality: ChordQuality.custom,
                customLabel: 'A(open)',
              ),
            ],
          ),
        ],
      );
      final recording = RecordingSongs(initialSongs: [rich]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [songRepositoryProvider.overrideWithValue(recording)],
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const ScoreEditorPage(songId: 'score-song-1'),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Preview only'), findsOneWidget);
      StaffCanvas canvas() =>
          tester.widget<StaffCanvas>(find.byType(StaffCanvas));
      final before = canvas().score;

      // A duration, then a dragged note.
      tester
          .widget<RhythmToolbar>(find.byType(RhythmToolbar))
          .controller
          .assignDuration(RhythmicValue.eighth);
      await tester.pumpAndSettle();
      final event = before.sections.first.measures.first.events.first;
      canvas().onNotePitchChanged!('sec-chorus', 1, 0, Pitch.middleC);
      await tester.pumpAndSettle();
      final after = canvas().score.sections.first.measures.first.events.first;
      expect(after.pitch, Pitch.middleC);
      expect(after.rhythmicValue, isNot(event.rhythmicValue));

      expect(find.text('Save'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(ScoreEditorPage), findsNothing);
      expect(recording.saves, isEmpty);
      expect((await recording.stored).single, rich);
    });

    for (final (locale, notice) in [
      ('en', "Preview only: changes to the notes aren't saved yet."),
      (
        'es',
        'Solo vista previa: los cambios en las notas todavía no se guardan.',
      ),
    ]) {
      testWidgets('shows the preview notice at 320 px ($locale)', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [songRepositoryProvider.overrideWithValue(repository)],
            child: MaterialApp(
              locale: Locale(locale),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const ScoreEditorPage(songId: 'score-song-1'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(notice), findsOneWidget);
        expect(tester.getRect(find.text(notice)).right, lessThanOrEqualTo(320));
        expect(tester.takeException(), isNull);
      });
    }

    for (final (locale, notice) in [
      ('en', "Preview only: changes to the notes aren't saved yet."),
      (
        'es',
        'Solo vista previa: los cambios en las notas todavía no se guardan.',
      ),
    ]) {
      Future<void> pumpAt(
        WidgetTester tester,
        Size size, {
        double scale = 1.0,
      }) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [songRepositoryProvider.overrideWithValue(repository)],
            child: MaterialApp(
              locale: Locale(locale),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const ScoreEditorPage(songId: 'score-song-1'),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      for (final scale in [1.0, 1.6]) {
        testWidgets('fits 320 pt ($locale, $scale)', (tester) async {
          await pumpAt(tester, const Size(320, 900), scale: scale);

          expect(tester.takeException(), isNull);
          expect(find.text(notice), findsOneWidget);
        });
      }

      testWidgets('keeps room for the staff on a phone held sideways '
          '($locale)', (tester) async {
        await pumpAt(tester, const Size(667, 375));

        expect(
          tester.getSize(find.byType(StaffCanvas)).height,
          greaterThan(40),
        );
        expect(find.text(notice).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
      'displays selected note details in header banner and passes cursor to StaffCanvas',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 2048);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(buildSubject(songId: 'score-song-1'));
        await tester.pumpAndSettle();

        // Controller auto-selects first unassigned note or first note (D4 for chord D)
        expect(find.textContaining('Selected: M1'), findsOneWidget);
        expect(find.textContaining('Pitch: D4'), findsOneWidget);

        final canvas = tester.widget<StaffCanvas>(find.byType(StaffCanvas));
        expect(canvas.selectedCursor, isNotNull);
        expect(canvas.selectedCursor?.measureNumber, equals(1));
      },
    );
  });
}
