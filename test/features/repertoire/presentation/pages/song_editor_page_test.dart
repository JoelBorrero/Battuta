import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_quality.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/entities/song_visibility.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_editor_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/sharing/domain/entities/song_suggestion.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/open_song_harness.dart';

void main() {
  late InMemorySongRepository repository;

  final sampleSong = Song(
    id: 'song-test-1',
    title: 'Autumn Leaves',
    artist: 'Joseph Kosma',
    key: 'Gm',
    tempo: 130,
    timeSignature: (4, 4),
    tags: const ['jazz'],
    sections: const [
      SongSection(
        id: 'sec-1',
        name: 'Verse',
        repeatCount: 1,
        orderIndex: 0,
        chords: [
          ChordCell(root: 'C', quality: ChordQuality.minor7, beats: 4),
          ChordCell(root: 'F', quality: ChordQuality.dominant7, beats: 4),
        ],
        lyrics: 'The falling leaves...',
      ),
    ],
    createdAt: DateTime.now(),
    updatedAt: DateTime.now(),
  );

  setUp(() {
    repository = InMemorySongRepository(initialSongs: [sampleSong]);
  });

  Widget buildSubject({String? songId, String? locale}) {
    return ProviderScope(
      overrides: [songRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp(
        locale: locale == null ? null : Locale(locale),
        localizationsDelegates: locale == null
            ? null
            : AppLocalizations.localizationsDelegates,
        supportedLocales: locale == null
            ? const [Locale('en', 'US')]
            : AppLocalizations.supportedLocales,
        home: SongEditorPage(songId: songId),
      ),
    );
  }

  group('SongEditorPage', () {
    testWidgets('renders creation form with empty/default fields', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(find.text('New Song'), findsOneWidget);
      expect(find.byKey(const Key('song_title_field')), findsOneWidget);
      expect(find.byKey(const Key('song_artist_field')), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
      expect(find.text('Tap Tempo'), findsOneWidget);
      expect(find.text('Song Sections (1)'), findsOneWidget);
      expect(find.text('Verse 1'), findsWidgets);
    });

    testWidgets('validates required fields on save', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Please enter a song title'), findsOneWidget);
      expect(find.text('Please enter an artist or composer'), findsOneWidget);
    });

    testWidgets('creates a new song and persists it to repository', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('song_title_field')),
        'Blue in Green',
      );
      await tester.enterText(
        find.byKey(const Key('song_artist_field')),
        'Miles Davis',
      );

      // Add a tag
      await tester.enterText(
        find.byKey(const Key('song_tag_input')),
        'Modal Jazz',
      );
      await tester.tap(find.byTooltip('Add Tag'));
      await tester.pumpAndSettle();

      expect(find.text('Modal Jazz'), findsOneWidget);

      // Save
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final allSongsRes = await repository.getAllSongs();
      final allSongs = allSongsRes.getOrElse((_) => []);
      final created = allSongs.singleWhere((s) => s.title == 'Blue in Green');
      // An id the first sync keeps.
      expect(SyncPolicy.isUuid(created.id), isTrue);
    });

    testWidgets('loads and edits an existing song', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-test-1'));
      await tester.pumpAndSettle();

      expect(find.text('Edit Song'), findsOneWidget);
      expect(find.text('Autumn Leaves'), findsOneWidget);
      expect(find.text('Joseph Kosma'), findsOneWidget);
      expect(find.text('Verse'), findsOneWidget);

      // Modify title
      await tester.enterText(
        find.byKey(const Key('song_title_field')),
        'Autumn Leaves (Swing Version)',
      );

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final songRes = await repository.getSongById('song-test-1');
      final updated = songRes.fold<Song?>((_) => null, (s) => s);
      expect(updated?.title, equals('Autumn Leaves (Swing Version)'));
    });

    testWidgets('tap tempo records rapid taps and adjusts BPM', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      final tapBtn = find.byKey(const Key('song_tap_tempo_button'));

      // Tap 3 times with ~500ms intervals (120 BPM)
      await tester.tap(tapBtn);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(tapBtn);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(tapBtn);
      await tester.pumpAndSettle();

      // Taps moved the tempo off its 120 BPM default (the test clock is real,
      // so the exact value depends on tap spacing).
      expect(find.textContaining('BPM'), findsOneWidget);
      expect(find.text('120 BPM'), findsNothing);
    });

    for (final width in [320.0, 1180.0]) {
      testWidgets('lays out without overflow at ${width.toInt()} wide', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(buildSubject(songId: 'song-test-1'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        for (final tooltip in [
          'Duplicate section',
          'Delete Section',
          'Increase repeats',
          'Decrease BPM',
        ]) {
          final size = tester.getSize(find.byTooltip(tooltip));
          expect(size.width, greaterThanOrEqualTo(44), reason: tooltip);
          expect(size.height, greaterThanOrEqualTo(44), reason: tooltip);
        }
        expect(
          tester.getSize(find.byKey(const Key('song_tap_tempo_button'))),
          const Size(72, 72),
        );
      });
    }

    for (final locale in ['en', 'es']) {
      for (final scale in [1.0, 1.6]) {
        testWidgets('the add chord dialog fits 320 pt ($locale, $scale)', (
          tester,
        ) async {
          tester.view.physicalSize = const Size(320, 3000);
          tester.view.devicePixelRatio = 1.0;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

          await tester.pumpWidget(
            buildSubject(songId: 'song-test-1', locale: locale),
          );
          await tester.pumpAndSettle();
          final button = find.byTooltip(
            lookupAppLocalizations(Locale(locale)).addChordBuilderTooltip,
          );
          await tester.ensureVisible(button);
          await tester.pumpAndSettle();
          // Only what the dialog raises counts here.
          tester.takeException();
          await tester.tap(button);
          await tester.pumpAndSettle();

          expect(find.byType(AlertDialog), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }

    for (final (what, label) in [('tag', 'jazz'), ('chord', 'Cm7 (4b)')]) {
      testWidgets('a tap 42 pt from the right edge deletes a $what', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1024, 2048);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(buildSubject(songId: 'song-test-1'));
        await tester.pumpAndSettle();
        final chip = find.widgetWithText(Chip, label);
        await tester.ensureVisible(chip);
        await tester.pumpAndSettle();
        final rect = tester.getRect(chip);
        await tester.tapAt(Offset(rect.right - 42, rect.center.dy));
        await tester.pumpAndSettle();

        expect(chip, findsNothing);
      });
    }

    testWidgets('duplicate and copy from have different icons', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildSubject(songId: 'song-test-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Duplicate section'));
      await tester.pumpAndSettle();

      final copy = tester.widget<PopupMenuButton<dynamic>>(
        find
            .byWidgetPredicate(
              (w) =>
                  w is PopupMenuButton &&
                  w.tooltip == 'Copy from another section...',
            )
            .first,
      );
      expect((copy.icon! as Icon).icon, Icons.content_paste);
    });

    testWidgets('the tap tempo dots go out 3 seconds after the last tap', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();
      final tapBtn = find.byKey(const Key('song_tap_tempo_button'));
      final accent = BattutaBrand.of(tester.element(tapBtn)).accent;
      int lit() => find
          .byWidgetPredicate(
            (w) =>
                w is Container &&
                w.constraints?.maxWidth == 18 &&
                (w.decoration as BoxDecoration?)?.color == accent,
          )
          .evaluate()
          .length;
      String bpm() => tester.widget<Text>(find.textContaining('BPM')).data!;

      await tester.tap(tapBtn);
      await tester.pump(const Duration(seconds: 2));
      await tester.tap(tapBtn);
      await tester.pump();
      expect(lit(), 2);
      final tempo = bpm();

      // The wait starts again with each tap.
      await tester.pump(const Duration(seconds: 2));
      expect(lit(), 2);
      await tester.pump(const Duration(seconds: 1));
      expect(lit(), 0);
      expect(bpm(), tempo);
    });

    testWidgets(
      'inserting section with matching name pre-loads chords and lyrics from previous section',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 2048);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(buildSubject());
        await tester.pumpAndSettle();

        // 1. Rename default section to "Intro"
        final sectionNameFields = find.widgetWithText(
          TextFormField,
          'Section Name',
        );
        expect(sectionNameFields, findsOneWidget);
        await tester.enterText(sectionNameFields.first, 'Intro');
        await tester.pumpAndSettle();

        // 2. Set chords for Intro
        final chordFields = find.widgetWithText(
          TextField,
          'Type chord symbols separated by spaces or bars',
        );
        await tester.enterText(chordFields.first, 'G C D');
        await tester.tap(find.byTooltip('Apply chords text').first);
        await tester.pumpAndSettle();

        // 3. Set lyrics for Intro
        final lyricsFields = find.widgetWithText(
          TextFormField,
          'Enter lyrics line by line...',
        );
        await tester.enterText(lyricsFields.first, 'Intro lyrics line');
        await tester.pumpAndSettle();

        expect(find.text('G C D'), findsOneWidget);

        // 4. Tap Quick add: Intro ActionChip to insert another Intro
        final quickIntroChip = find.widgetWithText(ActionChip, 'Intro');
        expect(quickIntroChip, findsOneWidget);
        await tester.tap(quickIntroChip);
        await tester.pumpAndSettle();

        // 5. Verify 2 sections now exist
        expect(find.text('Song Sections (2)'), findsOneWidget);

        // Chords 'G C D' and lyrics 'Intro lyrics line' should now appear twice (pre-loaded!)
        expect(find.text('G C D'), findsNWidgets(2));
        expect(find.text('Intro lyrics line'), findsNWidgets(2));
        expect(
          find.text('Pre-loaded chords and lyrics from previous Intro'),
          findsOneWidget,
        );
      },
    );

    testWidgets('duplicating a section creates an exact clone right below it', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-test-1'));
      await tester.pumpAndSettle();

      expect(find.text('Song Sections (1)'), findsOneWidget);
      expect(find.text('The falling leaves...'), findsOneWidget);

      // Tap Duplicate section icon
      final duplicateBtn = find.byTooltip('Duplicate section');
      expect(duplicateBtn, findsOneWidget);
      await tester.tap(duplicateBtn);
      await tester.pumpAndSettle();

      // Verify section was cloned
      expect(find.text('Song Sections (2)'), findsOneWidget);
      expect(find.text('The falling leaves...'), findsNWidgets(2));
      expect(find.text('Duplicated Verse'), findsOneWidget);
    });

    testWidgets(
      'pre-load chip appears when renaming empty section to match existing section',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 2048);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(buildSubject(songId: 'song-test-1'));
        await tester.pumpAndSettle();

        // Add a new empty section
        await tester.tap(find.text('Add Section'));
        await tester.pumpAndSettle();

        expect(find.text('Song Sections (2)'), findsOneWidget);

        // The second section name field: rename it to "Verse" (matching section 1)
        final sectionNameFields = find.widgetWithText(
          TextFormField,
          'Section Name',
        );
        expect(sectionNameFields, findsNWidgets(2));
        await tester.enterText(sectionNameFields.at(1), 'Verse');
        await tester.pumpAndSettle();

        // Pre-load ActionChip appears
        final preloadChip = find.widgetWithText(
          ActionChip,
          'Pre-load from previous Verse',
        );
        expect(preloadChip, findsOneWidget);

        // Tap pre-load chip
        await tester.tap(preloadChip);
        await tester.pumpAndSettle();

        // Chords and lyrics are now populated in the second section!
        expect(find.text('The falling leaves...'), findsNWidgets(2));
      },
    );
  });

  _changedWhileOpen();
}

/// The editor over a song that a sync changed while it was open.
void _changedWhileOpen() {
  group('a song that changed while the editor was open', () {
    late OpenSongHarness h;

    setUp(() => h = OpenSongHarness());

    Finder field(String text) => find.widgetWithText(TextFormField, text);

    Future<void> openEditor(WidgetTester tester, [Song? song]) async {
      await h.store(song ?? openSong());
      await h.open(tester, '/repertoire/s1/edit');
    }

    Future<void> save(WidgetTester tester) => tester.tap(find.text('Save'));

    Future<void> cancel(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await untilGone(tester, find.text(songChangedQuestion));
      await tester.pumpAndSettle();
    }

    Future<void> replace(WidgetTester tester) async {
      await tester.tap(find.text(replaceWithMine));
      await until(tester, find.text('home'));
      await untilGone(tester, find.byType(SongEditorPage));
    }

    /// Saved without a question: the editor closes.
    Future<void> closes(WidgetTester tester) async {
      await until(tester, find.text('home'));
      await untilGone(tester, find.byType(SongEditorPage));
      expect(find.text(songChangedQuestion), findsNothing);
    }

    testWidgets('newer chords and lyrics: asks, and Cancel writes nothing and '
        'keeps what was typed, every time', (tester) async {
      await openEditor(tester);
      await tester.enterText(field('old words'), 'my words');
      await h.arrive(newerChart);
      final arrived = await h.row();

      for (var i = 0; i < 2; i++) {
        await save(tester);
        await until(tester, find.text(songChangedQuestion));
        await cancel(tester);
        expect(await h.row(), arrived);
        expect(field('my words'), findsOneWidget);
      }
    });

    testWidgets('Replace with mine saves the song as on screen', (
      tester,
    ) async {
      await openEditor(tester);
      await tester.enterText(field('old words'), 'my words');
      await h.arrive(newerChart);

      await save(tester);
      await until(tester, find.text(songChangedQuestion));
      await replace(tester);

      final section = (await h.stored()).sections.single;
      expect(section.lyrics, 'my words');
      expect([for (final c in section.chords) c.root], ['C', 'G']);
    });

    for (final (what, change) in <(String, Song Function(Song))>[
      ('the tempo', (s) => s.copyWith(tempo: 100)),
      ('the tags', (s) => s.copyWith(tags: ['pop'])),
      ('the notes', (s) => s.copyWith(notes: 'capo 2')),
      ('the key', (s) => s.copyWith(key: 'A')),
      ('the time signature', (s) => s.copyWith(timeSignature: (3, 4))),
    ]) {
      testWidgets('only $what changed: asks', (tester) async {
        await openEditor(tester);
        await h.arrive(change);
        final arrived = await h.row();

        await save(tester);
        await until(tester, find.text(songChangedQuestion));
        await cancel(tester);
        expect(await h.row(), arrived);
      });
    }

    testWidgets('a second change while the question is open asks again', (
      tester,
    ) async {
      await openEditor(tester);
      await h.arrive(newerChart);
      await save(tester);
      await until(tester, find.text(songChangedQuestion));

      await h.arrive((s) => s.copyWith(tempo: 100));
      final arrived = await h.row();
      await replaceAndBeAskedAgain(tester);
      expect(await h.row(), arrived);

      await replace(tester);
      expect((await h.stored()).tempo, 90);
    });

    testWidgets('after Move to another song, lyrics that arrived before the '
        'move are still asked about', (tester) async {
      h.sharing.suggestions = const [
        SongSuggestion(
          songWorkId: 'work-2',
          title: 'Hotel California (live)',
          artist: 'Eagles',
          createdBy: 'u-x',
          versionCount: 2,
        ),
      ];
      await openEditor(tester, openSong(songWorkId: 'work-1'));
      await h.arrive(newerChart);

      await tester.tap(find.byKey(const ValueKey('editor_move_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hotel California (live)').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('move_confirm_btn')));
      await tester.pumpAndSettle();
      expect((await h.stored()).songWorkId, 'work-2');
      final moved = await h.row();

      await save(tester);
      await until(tester, find.text(songChangedQuestion));
      await cancel(tester);
      expect(await h.row(), moved);
    });

    testWidgets('a move alone is not asked about', (tester) async {
      h.sharing.suggestions = const [
        SongSuggestion(
          songWorkId: 'work-2',
          title: 'Hotel California (live)',
          artist: 'Eagles',
          createdBy: 'u-x',
          versionCount: 2,
        ),
      ];
      await openEditor(tester, openSong(songWorkId: 'work-1'));

      await tester.tap(find.byKey(const ValueKey('editor_move_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hotel California (live)').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('move_confirm_btn')));
      await tester.pumpAndSettle();

      await save(tester);
      await closes(tester);
      expect((await h.stored()).title, 'Hotel California (live)');
    });

    testWidgets('a first push onto a song with another spelling: no question, '
        'the song keeps its title', (tester) async {
      await openEditor(tester, openSong(title: 'hotel california'));
      await h.arrive(
        (s) => s.copyWith(title: 'Hotel California', songCreatorId: 'u-x'),
      );

      await tester.enterText(field('old words'), 'my words');
      await save(tester);
      await closes(tester);

      final stored = await h.stored();
      expect(stored.title, 'Hotel California');
      expect(stored.sections.single.lyrics, 'my words');
    });

    testWidgets('the creator renames the song: no question, the new name is '
        'kept', (tester) async {
      await h.store(openSong(), creator: 'u-x');
      await h.open(tester, '/repertoire/s1/edit');
      await h.arrive(
        (s) => s.copyWith(title: 'Hotel California 77', artist: 'The Eagles'),
      );

      await save(tester);
      await closes(tester);
      final stored = await h.stored();
      expect(stored.title, 'Hotel California 77');
      expect(stored.artist, 'The Eagles');
    });

    testWidgets('my own rename on another device: no question, it is kept', (
      tester,
    ) async {
      await openEditor(tester);
      await h.arrive((s) => s.copyWith(title: 'Their name'));

      await save(tester);
      await closes(tester);
      expect((await h.stored()).title, 'Their name');
    });

    testWidgets('I renamed it here and on another device: asks', (
      tester,
    ) async {
      await openEditor(tester);
      await tester.enterText(
        find.byKey(const Key('song_title_field')),
        'My name',
      );
      await h.arrive((s) => s.copyWith(title: 'Their name'));
      final arrived = await h.row();

      await save(tester);
      await until(tester, find.text(songChangedQuestion));
      await cancel(tester);
      expect(await h.row(), arrived);

      await save(tester);
      await until(tester, find.text(songChangedQuestion));
      await replace(tester);
      expect((await h.stored()).title, 'My name');
    });

    testWidgets('Replace keeps a new name that I did not type over', (
      tester,
    ) async {
      await openEditor(tester);
      await h.arrive(
        (s) => newerChart(s).copyWith(title: 'Hotel California 77'),
      );

      await save(tester);
      await until(tester, find.text(songChangedQuestion));
      await replace(tester);

      final stored = await h.stored();
      expect(stored.title, 'Hotel California 77');
      expect(stored.sections.single.lyrics, 'old words');
    });

    testWidgets('the same edit on both devices is not asked about', (
      tester,
    ) async {
      await openEditor(tester);
      await tester.enterText(field('old words'), 'the same words');
      await h.arrive(
        (s) => s.copyWith(
          sections: [s.sections.single.copyWith(lyrics: 'the same words')],
        ),
      );

      await save(tester);
      await closes(tester);
    });

    testWidgets('only a push and a sharing change: no question', (
      tester,
    ) async {
      await openEditor(tester);
      await h.arrive(
        (s) => s.copyWith(visibility: SongVisibility.public, label: 'Live'),
      );

      await tester.enterText(field('old words'), 'my words');
      await save(tester);
      await closes(tester);
      expect((await h.stored()).sections.single.lyrics, 'my words');
    });

    testWidgets('a rename of the id by the first sync: no question', (
      tester,
    ) async {
      await openEditor(tester);
      await (h.db.update(h.db.songs)..where((t) => t.id.equals('s1'))).write(
        const SongsCompanion(id: Value('server-id')),
      );
      h.db.renamedSongIds['s1'] = 'server-id';

      await tester.enterText(field('old words'), 'my words');
      await save(tester);
      await closes(tester);
      expect((await h.stored('server-id')).sections.single.lyrics, 'my words');
    });

    testWidgets('nothing changed at all: no question', (tester) async {
      await openEditor(tester);
      await save(tester);
      await closes(tester);
    });

    testWidgets('a song deleted elsewhere is saved again without a question', (
      tester,
    ) async {
      await openEditor(tester);
      await (h.db.delete(h.db.songs)..where((t) => t.id.equals('s1'))).go();

      await save(tester);
      await closes(tester);
      expect((await h.stored()).sections.single.lyrics, 'old words');
    });
  });
}
