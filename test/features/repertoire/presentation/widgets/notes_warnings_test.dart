/// Saved notes on the screens outside the notation editor, over the real Drift
/// repositories.
library;

import 'dart:async';
import 'dart:convert';

import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/organizations/domain/repositories/account_session.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_quality.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/services/song_import_export_service.dart';
import 'package:battuta/features/repertoire/domain/services/song_transposer.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/widgets/import_conflict_dialog.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_import_modal.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/score/domain/entities/pitch.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/features/score/domain/services/lead_sheet_pdf_service.dart';
import 'package:battuta/features/score/domain/services/midi_exporter_service.dart';
import 'package:battuta/features/score/presentation/widgets/staff_canvas.dart';
import 'package:battuta/features/settings/presentation/providers/stage_preferences_provider.dart';
import 'package:battuta/features/sync/presentation/widgets/cloud_sync_status_indicator.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:intl/intl.dart';

import '../../../../support/fake_account_session.dart';
import '../../../../support/open_song_harness.dart';

const _replaceable = 'The saved notes will no longer match';
const _saveChords = 'Save the song';
const _moveToo = 'Move the notes too';
const _exportQuestion = "The saved notes don't match the chords";
const _conflictText = 'There are two copies of these notes';
const _keepDevice = "Keep this device's";
const _useCloud = "Keep the cloud's";
const _canMove = 'The saved notes can move too';
const _staysBody = 'stay at the old pitch';
const _missing = 'Notes from another device may not be downloaded yet';

class _Pdf extends Fake implements LeadSheetPdfService {
  final scores = <Score>[];

  @override
  Future<bool> shareLeadSheet(
    Score score, {
    PdfLeadSheetOptions options = const PdfLeadSheetOptions(),
    String? fileName,
  }) async {
    scores.add(score);
    return true;
  }
}

class _Midi extends Fake implements MidiExporterService {
  final scores = <Score>[];

  @override
  Future<bool> shareMidiFile(
    Score score, {
    MidiExportOptions options = const MidiExportOptions(),
    String? fileName,
  }) async {
    scores.add(score);
    return true;
  }
}

/// An account that ends without the screens being told yet.
class _EndingSession extends FakeAccountSession {
  _EndingSession(super.userId);

  bool ended = false;

  @override
  String? get userId => ended ? null : super.userId;
}

/// Notes that can't be read.
class _Unreadable extends DriftScoreRepository {
  _Unreadable(super.db, {super.session});

  @override
  Future<Either<Failure, SongNotes>> getNotes(String songId) async =>
      const Left(CacheFailure(message: 'disk gone'));
}

/// Plain chords would hide a spelling bug: C#/Db with an extension does not.
const _hard = SongSection(
  id: 'sec-a',
  name: 'Verse',
  orderIndex: 0,
  chords: [
    ChordCell(root: 'Db', quality: ChordQuality.custom, customLabel: 'Db7#11'),
    ChordCell(root: 'G'),
  ],
  lyrics: 'old words',
);

List<String> _chords(Score score) => [
  for (final section in score.sections)
    for (final measure in section.measures)
      for (final chord in measure.chords) chord.text,
];

List<String> _pitches(Score score) => [
  for (final section in score.sections)
    for (final measure in section.measures)
      for (final event in measure.events) event.pitch!.scientificNotation,
];

Score _withPitch(Score score, String pitch) => score.copyWith(
  sections: [
    for (final section in score.sections)
      section.copyWith(
        measures: [
          for (final measure in section.measures)
            measure.copyWith(
              events: [
                for (final event in measure.events)
                  event.copyWith(pitch: Pitch.parse(pitch)),
              ],
            ),
        ],
      ),
  ],
);

void main() {
  late OpenSongHarness h;
  late _Pdf pdf;
  late _Midi midi;
  String? clipboard;

  setUp(() {
    h = OpenSongHarness();
    pdf = _Pdf();
    midi = _Midi();
    clipboard = null;
  });

  DriftScoreRepository scores() =>
      DriftScoreRepository(h.db, session: h.session);

  /// Saves notes for the stored song, every one of them [pitch].
  Future<void> saveNotes({String pitch = 'E5', Song? writtenFor}) async {
    final song = await h.stored();
    final repository = scores();
    final before = (await repository.getNotes(song.id))
        .getOrElse((f) => throw f)
        .stored;
    (await repository.saveNotes(
      song.id,
      _withPitch((writtenFor ?? song).toScore(), pitch),
      expected: before?.revision,
      currentBasis: chordBasisOf(song),
      writtenFor: chordBasisOf(writtenFor ?? song),
    )).getOrElse((f) => throw f);
  }

  /// Another copy of the notes, in the cloud.
  Future<void> cloudCopy(String pitch, {int day = 1}) async {
    final song = await h.stored();
    final score = _withPitch(song.toScore(), pitch);
    await h.db
        .into(h.db.cacheRecords)
        .insertOnConflictUpdate(
          CacheRecordsCompanion.insert(
            accountId: 'u-me',
            recordKind: CacheKind.scoreConflict,
            recordId: song.id,
            json: jsonEncode({
              'id': 'cloud-row',
              'version_id': song.id,
              'title': song.title,
              'time_signature': score.timeSignature.toJson(),
              'key_signature': song.key,
              'tempo': song.tempo,
              'sections': [for (final s in score.sections) s.toJson()],
              'metadata': {chordBasisKey: chordBasisOf(song)},
              'updated_at': '2026-05-0${day}T10:00:00.000000+00:00',
              'edited_at': '2026-05-0${day}T10:00:00.000000+00:00',
            }),
          ),
        );
  }

  Future<List<ScoreEntry>> scoreRows() => h.db.select(h.db.scores).get();

  Future<void> open(
    WidgetTester tester,
    String location, {
    double width = 1024,
    double textScale = 1,
    Locale locale = const Locale('en'),
    ThemeData? theme,
    List<Override> overrides = const [],
    AccountSession? session,
  }) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await h.open(
      tester,
      location,
      width: width,
      textScale: textScale,
      locale: locale,
      theme: theme,
      overrides: [
        // The pages read the notes as the account that owns the song.
        accountSessionProvider.overrideWithValue(session ?? h.session),
        leadSheetPdfProvider.overrideWithValue(pdf),
        midiExporterProvider.overrideWithValue(midi),
        ...overrides,
      ],
    );
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> showStaff(WidgetTester tester) =>
      tap(tester, find.text('Musical Staff'));

  Score staff(WidgetTester tester) =>
      tester.widget<StaffCanvas>(find.byType(StaffCanvas)).score;

  /// Picks [entry] of the song menu. The menu button spins while a question is
  /// open, so this does not wait for the app to settle.
  Future<void> menu(WidgetTester tester, String entry) async {
    await tester.tap(find.byKey(const ValueKey('song_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(entry));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> answer(WidgetTester tester, String button) async {
    final dialog = find.byType(AlertDialog);
    await tester.tap(find.descendant(of: dialog, matching: find.text(button)));
    await untilGone(tester, dialog);
    await tester.pumpAndSettle();
  }

  Future<void> up(WidgetTester tester, [int times = 1]) async {
    for (var i = 0; i < times; i++) {
      await tap(tester, find.byKey(const ValueKey('transpose_up')));
    }
  }

  group('stored notes are shown and exported', () {
    for (final viewer in [false, true]) {
      testWidgets('for ${viewer ? 'a viewer' : 'the owner'}: staff, PDF and '
          'MIDI, moved with a +2 preview that stores nothing', (tester) async {
        await h.store(openSong());
        await saveNotes();
        if (viewer) {
          // Somebody else's version with its synced notes.
          await (h.db.update(h.db.songs))
              .write(const SongsCompanion(ownerId: Value('them')));
          await h.db
              .update(h.db.scores)
              .write(const ScoresCompanion(isDirty: Value(false)));
        }
        final row = await h.row();
        final notes = await scoreRows();
        await open(tester, '/repertoire/s1');
        await showStaff(tester);
        expect(_pitches(staff(tester)), ['E5', 'E5']);

        await up(tester, 2);
        expect(_pitches(staff(tester)), ['F#5', 'F#5']);
        await menu(tester, 'Export PDF Lead Sheet');
        await menu(tester, 'Export MIDI File');
        expect(_pitches(pdf.scores.single), ['F#5', 'F#5']);
        expect(_pitches(midi.scores.single), ['F#5', 'F#5']);
        expect(await h.row(), row);
        expect(await scoreRows(), notes);
        expect(
          find.byKey(const ValueKey('notes_mismatch_banner')),
          findsNothing,
        );
      });
    }

    testWidgets('a transposed song and its notes that arrive show on the open '
        'page: key, staff, PDF and MIDI', (tester) async {
      await h.store(openSong());
      await saveNotes();
      await open(tester, '/repertoire/s1');
      await showStaff(tester);
      expect(staff(tester).keySignature, 'G');
      expect(find.text('A'), findsNothing);

      await h.arrive((s) => SongTransposer.transposeSong(s, 2));
      await saveNotes(pitch: 'F#5');
      await tester.pumpAndSettle();

      expect(find.text('A'), findsWidgets);
      expect(staff(tester).keySignature, 'A');
      expect(_pitches(staff(tester)), ['F#5', 'F#5']);
      await menu(tester, 'Export PDF Lead Sheet');
      await menu(tester, 'Export MIDI File');
      expect(pdf.scores.single.keySignature, 'A');
      expect(midi.scores.single.keySignature, 'A');
    });

    testWidgets('an unrelated write does not rebuild the staff', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      await open(tester, '/repertoire/s1');
      await showStaff(tester);
      final before = staff(tester);

      await h.db
          .into(h.db.cacheRecords)
          .insert(
            CacheRecordsCompanion.insert(
              accountId: 'u-me',
              recordKind: CacheKind.scoresChecked,
              recordId: 'another',
              json: '{}',
            ),
          );
      await tester.pumpAndSettle();
      expect(identical(staff(tester), before), isTrue);
    });
  });

  group('notes that do not fit', () {
    Future<void> openMismatch(WidgetTester tester) async {
      await h.store(openSong());
      await saveNotes();
      await h.arrive(newerChart);
      await open(tester, '/repertoire/s1');
    }

    testWidgets('a banner, and the staff offers both', (tester) async {
      await openMismatch(tester);
      expect(
        find.byKey(const ValueKey('notes_mismatch_banner')),
        findsOneWidget,
      );
      await showStaff(tester);
      expect(_pitches(staff(tester)), ['F4']);
      await tap(tester, find.text('Saved notes'));
      expect(_pitches(staff(tester)), ['E5', 'E5']);
      await up(tester, 2);
      expect(_pitches(staff(tester)), ['F#5', 'F#5']);
      await tap(tester, find.text('From the chords'));
      expect(_pitches(staff(tester)), ['G4']);
    });

    testWidgets('export: Cancel makes no file, the other uses the chords', (
      tester,
    ) async {
      await openMismatch(tester);
      final notes = await scoreRows();
      for (final (entry, made) in [
        ('Export PDF Lead Sheet', pdf.scores),
        ('Export MIDI File', midi.scores),
      ]) {
        await menu(tester, entry);
        expect(find.text(_exportQuestion), findsOneWidget);
        await answer(tester, 'Cancel');
        expect(made, isEmpty);

        await menu(tester, entry);
        await answer(tester, 'Export from the chords');
        expect(_pitches(made.single), ['F4']);
      }
      expect(await scoreRows(), notes);
    });

    /// The stored score row becomes one that can't be read.
    Future<void> corrupt() => h.db
        .update(h.db.scores)
        .write(const ScoresCompanion(sectionsJson: Value('not json')));

    const unread = "The saved notes couldn't be read. This shows the chords.";

    testWidgets('notes that cannot be read: said at once, over the chords, '
        'and nothing is written', (tester) async {
      await h.store(openSong());
      await saveNotes();
      await corrupt();
      final rows = await scoreRows();
      await open(tester, '/repertoire/s1');
      // At once: settling would sit through the retries of a spinner.
      await tester.tap(find.text('Musical Staff'));
      await tester.pump();
      expect(find.text(unread), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_pitches(staff(tester)), _pitches(openSong().toScore()));
      expect(await scoreRows(), rows);
    });

    testWidgets('notes that stop being readable leave the staff, and come back '
        'when they can be read', (tester) async {
      await h.store(openSong());
      await saveNotes();
      final good = (await scoreRows()).single;
      await open(tester, '/repertoire/s1');
      await showStaff(tester);
      expect(_pitches(staff(tester)), ['E5', 'E5']);

      await corrupt();
      await tester.pumpAndSettle();
      expect(find.text(unread), findsOneWidget);
      expect(_pitches(staff(tester)), _pitches(openSong().toScore()));

      await h.db.update(h.db.scores).replace(good);
      await tester.pumpAndSettle();
      expect(find.text(unread), findsNothing);
      expect(_pitches(staff(tester)), ['E5', 'E5']);
    });

    testWidgets('no banner for chords and notes that arrived before the list '
        'was read again', (tester) async {
      await h.store(openSong());
      await saveNotes();
      await open(tester, '/repertoire/s1');
      await h.arrive((s) => SongTransposer.transposeSong(s, 2));
      await saveNotes(pitch: 'F#5');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('notes_mismatch_banner')), findsNothing);
    });

    testWidgets('notes that cannot be read make no file', (tester) async {
      await h.store(openSong());
      await open(
        tester,
        '/repertoire/s1',
        overrides: [
          scoreRepositoryProvider.overrideWithValue(
            _Unreadable(h.db, session: h.session),
          ),
        ],
      );
      await menu(tester, 'Export PDF Lead Sheet');
      expect(find.textContaining('Failed to export PDF'), findsOneWidget);
      expect(pdf.scores, isEmpty);
    });
  });

  group('a song editor save that sets the notes aside', () {
    Finder chordsField() => find.widgetWithText(
      TextField,
      'Type chord symbols separated by spaces or bars',
    );

    Future<void> openEditor(WidgetTester tester) async {
      await open(tester, '/repertoire/s1/edit');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'old words'),
        'my words',
      );
    }

    Future<void> changeChords(WidgetTester tester) async {
      await tester.ensureVisible(chordsField().first);
      await tester.enterText(chordsField().first, 'F');
      await tap(tester, find.byTooltip('Apply chords text').first);
    }

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.text('Save'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('Cancel changes nothing and keeps what was typed; Save changes '
        'only the song', (tester) async {
      await h.store(openSong());
      await saveNotes();
      final row = await h.row();
      final notes = await scoreRows();
      await openEditor(tester);
      await changeChords(tester);

      await save(tester);
      expect(find.text(_replaceable), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
      await answer(tester, 'Cancel');
      expect(await h.row(), row);
      expect(await scoreRows(), notes);
      expect(find.text('my words'), findsOneWidget);

      await save(tester);
      await tester.tap(find.text(_saveChords));
      await until(tester, find.text('home'));
      expect((await h.stored()).sections.single.lyrics, 'my words');
      expect((await h.stored()).sections.single.chords.first.root, 'F');
      expect(await scoreRows(), notes);
    });

    for (final (what, prepare) in <(String, Future<void> Function())>[
      ('a lyrics-only edit', () async {}),
      (
        'notes that already do not fit',
        () async => h.arrive(
          (s) => newerChart(s).copyWith(
            sections: [
              newerChart(s).sections.single.copyWith(lyrics: 'old words'),
            ],
          ),
        ),
      ),
    ]) {
      testWidgets('$what asks nothing', (tester) async {
        await h.store(openSong());
        await saveNotes();
        await prepare();
        await openEditor(tester);
        await save(tester);
        await until(tester, find.text('home'));
        expect(find.byType(AlertDialog), findsNothing);
        expect((await h.stored()).sections.single.lyrics, 'my words');
      });
    }

    testWidgets('notes that cannot be read are asked about too', (
      tester,
    ) async {
      await h.store(openSong());
      final row = await h.row();
      await open(
        tester,
        '/repertoire/s1/edit',
        overrides: [
          scoreRepositoryProvider.overrideWithValue(
            _Unreadable(h.db, session: h.session),
          ),
        ],
      );
      await changeChords(tester);

      await save(tester);
      expect(find.text("The saved notes couldn't be read"), findsOneWidget);
      await answer(tester, 'Cancel');
      expect(await h.row(), row);
    });

    testWidgets('over a newer song there is one question, about both', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      await openEditor(tester);
      // Newer lyrics and chords, and notes for those chords.
      await h.arrive(newerChart);
      await saveNotes(pitch: 'A5');
      final arrived = await h.row();
      final notes = await scoreRows();

      await save(tester);
      expect(find.text(songChangedQuestion), findsOneWidget);
      expect(find.textContaining('are not deleted'), findsOneWidget);
      await answer(tester, 'Cancel');
      expect(await h.row(), arrived);
      expect(await scoreRows(), notes);

      await save(tester);
      await tester.tap(find.text(replaceWithMine));
      await until(tester, find.text('home'));
      expect(find.text(_replaceable), findsNothing);
      expect((await h.stored()).sections.single.lyrics, 'my words');
      expect(await scoreRows(), notes);
    });
  });

  group('Transpose & save', () {
    testWidgets('Cancel writes nothing; Save the song changes only the song', (
      tester,
    ) async {
      await h.store(openSong(sections: const [_hard]));
      await saveNotes();
      final row = await h.row();
      final notes = await scoreRows();
      await open(tester, '/repertoire/s1');
      await up(tester, 2);

      await menu(tester, 'Transpose & save');
      expect(find.text(_replaceable), findsOneWidget);
      await answer(tester, 'Cancel');
      expect(await h.row(), row);
      expect(await scoreRows(), notes);
      expect(find.text('+2'), findsOneWidget);

      await menu(tester, 'Transpose & save');
      await answer(tester, _saveChords);
      expect((await h.stored()).key, 'A');
      expect(await scoreRows(), notes);
    });

    testWidgets('+2 then -2 and the notes fit again', (tester) async {
      await h.store(openSong(sections: const [_hard]));
      await saveNotes();
      await open(tester, '/repertoire/s1');
      await up(tester, 2);
      await menu(tester, 'Transpose & save');
      await answer(tester, _saveChords);
      expect(
        find.byKey(const ValueKey('notes_mismatch_banner')),
        findsOneWidget,
      );

      await tap(tester, find.byKey(const ValueKey('transpose_down')));
      await tap(tester, find.byKey(const ValueKey('transpose_down')));
      await menu(tester, 'Transpose & save');
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await showStaff(tester);
      expect(_pitches(staff(tester)), ['E5', 'E5']);
      expect(find.byKey(const ValueKey('notes_mismatch_banner')), findsNothing);
    });

    testWidgets('Move the notes too moves chords and notes together', (
      tester,
    ) async {
      await h.store(openSong(sections: const [_hard]));
      await saveNotes();
      await open(tester, '/repertoire/s1');
      await up(tester, 2);
      await menu(tester, 'Transpose & save');
      await answer(tester, _moveToo);

      final song = await h.stored();
      expect(song.key, 'A');
      final stored = (await scores().getNotes('s1'))
          .getOrElse((f) => throw f)
          .stored!
          .score;
      expect(_pitches(stored), ['F#5', 'F#5']);
      expect(fittedScore(song, stored), isNotNull);
      expect(find.text('0'), findsOneWidget);
      await showStaff(tester);
      expect(_pitches(staff(tester)), ['F#5', 'F#5']);
    });

    Future<Score> kept() async =>
        (await scores().getNotes('s1')).getOrElse((f) => throw f).stored!.score;

    /// The stored score has the chords, key and spelling of the stored song.
    Future<void> expectStored({
      required String key,
      required List<String> chords,
      required List<String> pitches,
    }) async {
      final song = await h.stored();
      final score = await kept();
      expect(song.key, key);
      expect(score.keySignature, key);
      expect(_chords(score), chords);
      expect(_chords(score), _chords(song.toScore()));
      expect(_pitches(score), pitches);
      expect(fittedScore(song, score), isNotNull);
    }

    Future<void> move(WidgetTester tester) async {
      await menu(tester, 'Transpose & save');
      await answer(tester, _moveToo);
    }

    testWidgets('moved notes are stored under the new chords and key, and '
        'shown with them after a later chord change', (tester) async {
      await h.store(openSong());
      await saveNotes();
      await open(tester, '/repertoire/s1');
      await up(tester, 2);
      await move(tester);
      await expectStored(key: 'A', chords: ['D', 'A'], pitches: ['F#5', 'F#5']);

      await h.arrive(newerChart);
      ProviderScope.containerOf(tester.element(find.byType(SongDetailPage)))
          .invalidate(repertoireProvider);
      await tester.pumpAndSettle();
      await showStaff(tester);
      await tap(tester, find.text('Saved notes'));
      expect(staff(tester).keySignature, 'A');
      expect(_chords(staff(tester)), ['D', 'A']);
      expect(_pitches(staff(tester)), ['F#5', 'F#5']);
    });

    testWidgets('moved +2 and back -2, the stored score follows', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      await open(tester, '/repertoire/s1');
      await up(tester, 2);
      await move(tester);
      await expectStored(key: 'A', chords: ['D', 'A'], pitches: ['F#5', 'F#5']);

      await tap(tester, find.byKey(const ValueKey('transpose_down')));
      await tap(tester, find.byKey(const ValueKey('transpose_down')));
      await move(tester);
      await expectStored(key: 'G', chords: ['C', 'G'], pitches: ['E5', 'E5']);
    });

    testWidgets('moved notes are spelled with flats when preferred', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      await open(tester, '/repertoire/s1');
      // Not awaited: there is no device storage here to answer.
      unawaited(
        ProviderScope.containerOf(tester.element(find.byType(SongDetailPage)))
            .read(stagePreferencesProvider.notifier)
            .setPreferFlats(true),
      );
      await up(tester, 6);
      await move(tester);
      await expectStored(
        key: 'Db',
        chords: ['Gb', 'Db'],
        pitches: ['Bb5', 'Bb5'],
      );
    });

    group('by an interval that leaves the chord basis as it was', () {
      Song chordless() =>
          openSong(sections: [verse.copyWith(chords: const [])]);

      Future<void> askWithoutChords(WidgetTester tester) async {
        await h.store(chordless());
        await saveNotes();
        await open(tester, '/repertoire/s1');
        await up(tester, 2);
        await menu(tester, 'Transpose & save');
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(_canMove), findsOneWidget);
        expect(find.textContaining(_staysBody), findsOneWidget);
      }

      testWidgets('Cancel writes nothing', (tester) async {
        await askWithoutChords(tester);
        final row = await h.row();
        final notes = await scoreRows();
        await answer(tester, 'Cancel');
        expect(await h.row(), row);
        expect(await scoreRows(), notes);
        expect(find.text('+2'), findsOneWidget);
      });

      testWidgets('Save the song leaves the notes, still shown', (
        tester,
      ) async {
        await askWithoutChords(tester);
        final notes = await scoreRows();
        await answer(tester, _saveChords);
        expect((await h.stored()).key, 'A');
        expect(await scoreRows(), notes);
        await showStaff(tester);
        expect(_pitches(staff(tester)), ['E5']);
      });

      testWidgets('Move the notes too moves them', (tester) async {
        await askWithoutChords(tester);
        await answer(tester, _moveToo);
        await expectStored(key: 'A', chords: [], pitches: ['F#5']);
      });

      testWidgets('notes another device already moved are not moved again', (
        tester,
      ) async {
        await h.store(chordless());
        await saveNotes();
        await open(tester, '/repertoire/s1');
        await up(tester, 2);
        late List<ScoreEntry> notes;

        await h.changeDuring(
          tester,
          () => menu(tester, 'Transpose & save'),
          () async {
            await h.arrive((s) => SongTransposer.transposeSong(s, 2));
            await saveNotes(pitch: 'F#5');
            notes = await scoreRows();
          },
        );
        await tester.pumpAndSettle();
        expect(find.text(_moveToo), findsNothing);
        expect(await scoreRows(), notes);
      });
    });

    for (final save in [false, true]) {
      testWidgets('notes that cannot be read, on a song without chords: one '
          'question, ${save ? 'Save writes the song' : 'Cancel writes '
                    'nothing'}', (tester) async {
        await h.store(openSong(sections: [verse.copyWith(chords: const [])]));
        await saveNotes();
        await h.db
            .update(h.db.scores)
            .write(const ScoresCompanion(sectionsJson: Value('not json')));
        final row = await h.row();
        final notes = await scoreRows();
        await open(tester, '/repertoire/s1');
        await up(tester, 2);

        await menu(tester, 'Transpose & save');
        expect(find.text("The saved notes couldn't be read"), findsOneWidget);
        expect(
          find.text('If this song has notes, they may no longer match it.'),
          findsOneWidget,
        );
        await answer(tester, save ? _saveChords : 'Cancel');

        expect(find.byType(AlertDialog), findsNothing);
        expect(await scoreRows(), notes);
        if (save) {
          expect((await h.stored()).key, 'A');
        } else {
          expect(await h.row(), row);
        }
      });
    }

    testWidgets('notes changed while the question is open: asks again', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      final row = await h.row();
      await open(tester, '/repertoire/s1');
      await up(tester, 2);
      await menu(tester, 'Transpose & save');
      await saveNotes(pitch: 'A5');
      final notes = await scoreRows();

      await tester.tap(find.text(_moveToo));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(_replaceable), findsOneWidget);
      expect(await h.row(), row);
      expect(await scoreRows(), notes);
      await answer(tester, 'Cancel');
    });

    testWidgets('a move that cannot write the notes leaves the song too', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      final row = await h.row();
      final notes = await scoreRows();
      final repository = scores();
      final stored = (await repository.getNotes('s1'))
          .getOrElse((f) => throw f)
          .stored!;
      final song = await h.stored();

      // Notes moved by another interval than the song's chords do not fit.
      final result = await repository.saveSongWithNotes(
        's1',
        notes: stored.score.copyWith(sections: const []),
        expected: stored.revision,
        currentBasis: chordBasisOf(song),
        saveSong: () => h.songs.saveSong(SongTransposer.transposeSong(song, 2)),
      );

      expect(result.isLeft(), isTrue);
      expect(await h.row(), row);
      expect(await scoreRows(), notes);
    });
  });

  group('two copies of the notes', () {
    Future<void> openBoth(WidgetTester tester) async {
      await h.store(openSong());
      await saveNotes();
      await cloudCopy('G5');
      await open(tester, '/repertoire/s1');
      expect(find.textContaining(_conflictText), findsOneWidget);
    }

    Future<Score> local() async =>
        (await scores().getNotes('s1')).getOrElse((f) => throw f).stored!.score;

    testWidgets('the banner dates both copies, and each choice says which is '
        'deleted', (tester) async {
      await h.store(openSong());
      await saveNotes();
      final here = DateTime(2026, 3, 4, 15, 30);
      await h.db
          .update(h.db.scores)
          .write(
            ScoresCompanion(editedAtMs: Value(here.millisecondsSinceEpoch)),
          );
      await cloudCopy('G5');
      await open(tester, '/repertoire/s1');
      final format = DateFormat.yMMMd('en').add_jm();
      expect(
        find.text(
          'There are two copies of these notes. This device: '
          '${format.format(here)}. Cloud: '
          '${format.format(DateTime.utc(2026, 5, 1, 10).toLocal())}. '
          'The one you don\'t keep is deleted on every device.',
        ),
        findsOneWidget,
      );
      expect(find.text(_keepDevice), findsOneWidget);
      expect(find.text(_useCloud), findsOneWidget);
      expect(find.text('Decide later'), findsOneWidget);
    });

    testWidgets('with no notes on this device, nothing is said to be deleted', (
      tester,
    ) async {
      await h.store(openSong());
      await cloudCopy('G5');
      await open(tester, '/repertoire/s1');
      expect(
        find.textContaining('another copy of these notes'),
        findsOneWidget,
      );
      expect(find.text('Use the cloud copy'), findsOneWidget);
      expect(find.textContaining('delete'), findsNothing);
    });

    testWidgets('keep the notes on this device', (tester) async {
      await openBoth(tester);
      await tap(tester, find.text(_keepDevice));
      expect(find.textContaining(_conflictText), findsNothing);
      expect(_pitches(await local()), ['E5', 'E5']);
      expect((await scoreRows()).single.isDirty, isTrue);
    });

    testWidgets('use the cloud copy', (tester) async {
      await openBoth(tester);
      await tap(tester, find.text(_useCloud));
      expect(find.textContaining(_conflictText), findsNothing);
      expect(_pitches(await local()), ['G5', 'G5']);
    });

    testWidgets('decide later keeps both, until the cloud copy is newer', (
      tester,
    ) async {
      await openBoth(tester);
      final notes = await scoreRows();
      await tap(tester, find.text('Decide later'));
      expect(find.textContaining(_conflictText), findsNothing);
      expect(await scoreRows(), notes);

      await cloudCopy('A5', day: 2);
      await tester.pumpAndSettle();
      expect(find.textContaining('May 2, 2026'), findsOneWidget);
      await tap(tester, find.text(_useCloud));
      expect(_pitches(await local()), ['A5', 'A5']);
    });

    testWidgets('decide later holds after scrolling away and back', (
      tester,
    ) async {
      await openBoth(tester);
      tester.view.physicalSize = const Size(1024, 500);
      await tester.pumpAndSettle();
      await tap(tester, find.text('Decide later'));
      final page = tester.state<ScrollableState>(find.byType(Scrollable).first);
      page.position.jumpTo(page.position.maxScrollExtent);
      await tester.pumpAndSettle();
      page.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.textContaining(_conflictText), findsNothing);
    });

    testWidgets('a choice about copies that changed is asked again', (
      tester,
    ) async {
      await openBoth(tester);
      await cloudCopy('A5', day: 2);
      // Tapped before the banner was drawn again.
      await tester.tap(find.text(_useCloud));
      await tester.pumpAndSettle();
      expect(find.text('The notes changed. Choose again.'), findsOneWidget);
      expect(_pitches(await local()), ['E5', 'E5']);
      expect(find.textContaining('May 2, 2026'), findsOneWidget);
    });

    testWidgets('after a sign-out a banner still on screen writes nothing', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      await cloudCopy('G5');
      final session = _EndingSession('u-me');
      await open(tester, '/repertoire/s1', session: session);
      final notes = await scoreRows();
      final records = await h.db.select(h.db.cacheRecords).get();

      session.ended = true;
      await tester.tap(find.text(_useCloud));
      await tester.pumpAndSettle();

      expect(await scoreRows(), notes);
      expect(await h.db.select(h.db.cacheRecords).get(), records);
    });

    testWidgets('a sign-out takes the banner away and writes nothing', (
      tester,
    ) async {
      await openBoth(tester);
      final notes = await scoreRows();

      h.session.signInAs(null);
      await tester.pumpAndSettle();

      expect(find.textContaining(_conflictText), findsNothing);
      expect(await scoreRows(), notes);
    });

    testWidgets('the sync status counts them until they are decided', (
      tester,
    ) async {
      await h.store(openSong());
      await saveNotes();
      await cloudCopy('G5');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(h.db),
            accountSessionProvider.overrideWithValue(h.session),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: CloudSyncStatusIndicator()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      String tooltip() =>
          tester.widget<IconButton>(find.byType(IconButton)).tooltip!;
      expect(tooltip(), contains('1 song has two copies of its notes'));

      final shown = (await scores().getNotes('s1')).getOrElse((f) => throw f);
      // Its own stream answers only while frames are pumped.
      final decided = scores().resolveConflict(
        's1',
        keepMine: true,
        shown: shown,
      );
      await tester.pumpAndSettle();
      (await decided).getOrElse((f) => throw f);
      expect(tooltip(), isNot(contains('copies')));
    });
  });

  testWidgets('"may not be downloaded yet" shows only with the staff', (
    tester,
  ) async {
    await h.store(openSong());
    await open(tester, '/repertoire/s1');
    expect(find.text(_missing), findsNothing);
    await showStaff(tester);
    expect(find.text(_missing), findsOneWidget);
    await tap(tester, find.text('Chords Only'));
    expect(find.text(_missing), findsNothing);
  });

  testWidgets('Copy JSON says that notes are not included, only with notes', (
    tester,
  ) async {
    await h.store(openSong());
    await open(tester, '/repertoire/s1');
    await menu(tester, 'Copy JSON');
    expect(find.text('Song JSON copied to clipboard'), findsOneWidget);

    ScaffoldMessenger.of(
      tester.element(find.byKey(const ValueKey('song_menu'))),
    ).removeCurrentSnackBar();
    await saveNotes();
    await menu(tester, 'Copy JSON');
    expect(
      find.text('Song JSON copied to clipboard. Notes are not included'),
      findsOneWidget,
    );
    expect(clipboard, contains('Hotel California'));
  });

  group('an import', () {
    /// Ten songs in the file; s1, s2 and s3 are stored, s1 with notes.
    Future<void> importTen(WidgetTester tester) async {
      await h.store(openSong());
      for (final id in ['s2', 's3']) {
        await h.sync((await h.stored()).copyWith(id: id, title: 'Title $id'));
      }
      await saveNotes();
      final file = SongImportExportService.exportRepertoireToJson([
        for (var i = 1; i <= 10; i++)
          newerChart(openSong()).copyWith(id: 's$i', title: 'Title s$i'),
      ]);
      await open(tester, '/repertoire/s1');
      SongImportModal.show(
        tester.element(find.byType(SongDetailPage)),
        initialTab: SongImportTab.text,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('song_import_text_field')),
        file,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining(RegExp('^Import .*Song')));
      await until(tester, find.byType(ImportConflictDialog));
    }

    Future<void> choose(WidgetTester tester, String button) async {
      await tester.tap(
        find.descendant(
          of: find.byType(ImportConflictDialog),
          matching: find.text(button),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    const line = 'Its notes will be set aside';

    testWidgets('asks once, with the line on the song with notes only; Cancel '
        'changes nothing', (tester) async {
      await importTen(tester);
      final row = await h.row();
      final notes = await scoreRows();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('3 songs already exist'), findsOneWidget);
      expect(find.text(line), findsOneWidget);
      expect(
        find.descendant(
          of: find
              .ancestor(of: find.text(line), matching: find.byType(Column))
              .first,
          matching: find.text('Hotel California'),
        ),
        findsOneWidget,
      );

      await choose(tester, 'Cancel');
      expect(await h.row(), row);
      expect(await scoreRows(), notes);
      expect((await h.db.select(h.db.songs).get()), hasLength(3));
    });

    testWidgets('Replace changes only the songs', (tester) async {
      await importTen(tester);
      final notes = await scoreRows();
      await choose(tester, 'Replace');
      expect(find.byType(AlertDialog), findsNothing);
      expect((await h.stored()).sections.single.chords.single.root, 'F');
      expect(await scoreRows(), notes);
    });

    testWidgets('notes that arrive while asking ask again', (tester) async {
      await h.store(openSong());
      final file = SongImportExportService.exportRepertoireToJson([
        newerChart(openSong()),
      ]);
      await open(tester, '/repertoire/s1');
      SongImportModal.show(
        tester.element(find.byType(SongDetailPage)),
        initialTab: SongImportTab.text,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('song_import_text_field')),
        file,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining(RegExp('^Import .*Song')));
      await until(tester, find.byType(ImportConflictDialog));
      expect(find.text(line), findsNothing);
      final row = await h.row();

      await saveNotes();
      await choose(tester, 'Replace');
      expect(find.text(line), findsOneWidget);
      expect(await h.row(), row);
      await choose(tester, 'Cancel');
    });
  });

  for (final (locale, dark) in [
    ('en', false),
    ('es', true),
    ('en', true),
    ('es', false),
  ]) {
    testWidgets('banner, staff and questions fit 320 pt at 160% text, $locale, '
        '${dark ? 'dark' : 'light'}', (tester) async {
      await h.store(openSong());
      // Notes written for other chords, so both banners apply.
      await saveNotes(writtenFor: newerChart(openSong()));
      await cloudCopy('G5');
      // The staff is picked while there is room: the chord chart's section
      // header overflows at this width, and is not what is measured here.
      await open(
        tester,
        '/repertoire/s1',
        textScale: 1.6,
        locale: Locale(locale),
        theme: dark ? AppTheme.dark : AppTheme.light,
      );
      await tap(
        tester,
        find.text(locale == 'es' ? 'Pentagrama Musical' : 'Musical Staff'),
      );
      tester.view.physicalSize = const Size(320, 2048);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('notes_conflict_banner')),
        findsOneWidget,
      );
      await tap(
        tester,
        find.text(locale == 'es' ? 'Decidir más tarde' : 'Decide later'),
      );
      // The list is lazy: go back up to the banner.
      await tester.drag(find.byType(ListView).first, const Offset(0, 4000));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('notes_mismatch_banner')),
        findsOneWidget,
      );
      await menu(
        tester,
        locale == 'es' ? 'Exportar Archivo MIDI' : 'Export MIDI File',
      );
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(locale == 'es' ? 'Cancelar' : 'Cancel'),
        ),
      );
      await tester.pumpAndSettle();
    });

    testWidgets('the renamed button fits 320 pt at 160% text, $locale, '
        '${dark ? 'dark' : 'light'}', (tester) async {
      final es = locale == 'es';
      await h.store(openSong());
      await saveNotes();
      await open(
        tester,
        '/repertoire/s1',
        textScale: 1.6,
        locale: Locale(locale),
        theme: dark ? AppTheme.dark : AppTheme.light,
      );
      await tap(tester, find.text(es ? 'Pentagrama Musical' : 'Musical Staff'));
      await up(tester);
      tester.view.physicalSize = const Size(320, 2048);
      await tester.pumpAndSettle();

      await menu(tester, es ? 'Transponer y guardar' : 'Transpose & save');
      expect(
        find.text(es ? 'Guardar la canción' : 'Save the song'),
        findsOneWidget,
      );
      await answer(tester, es ? 'Cancelar' : 'Cancel');
    });
  }
}
