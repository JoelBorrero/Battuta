import 'dart:async';
import 'dart:convert';

import 'package:battuta/app/app.dart';
import 'package:battuta/app/routes/app_router.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/auth/presentation/providers/app_entry_provider.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/organizations/presentation/pages/join_page.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/organizations/presentation/providers/pending_invite_provider.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_quality.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/score/domain/entities/pitch.dart';
import 'package:battuta/features/score/domain/entities/rhythmic_value.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/features/score/presentation/pages/score_editor_page.dart';
import 'package:battuta/features/score/presentation/widgets/rhythm_toolbar.dart';
import 'package:battuta/features/score/presentation/widgets/score_playback_bar.dart';
import 'package:battuta/features/score/presentation/widgets/staff_canvas.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/data/supabase_cloud_sync_service.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' show Either, Left;
import 'package:go_router/go_router.dart';

import '../../../../support/app_harness.dart';
import '../../../../support/fake_account_session.dart';
import '../../../../support/fake_auth_repository.dart';
import '../../../../support/fake_song_backend.dart';
import '../../../../support/fake_sync_backend.dart' show signedInClient;
import '../../../../support/memory_storage.dart';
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

  late AppDatabase database;

  setUp(() {
    repository = InMemorySongRepository(initialSongs: [sampleSong]);
    // The editor watches the notes: no stream may be left closing behind it.
    database = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    addTearDown(database.close);
  });

  Widget buildSubject({required String songId}) {
    return ProviderScope(
      overrides: [
        songRepositoryProvider.overrideWithValue(repository),
        appDatabaseProvider.overrideWithValue(database),
      ],
      child: MaterialApp(home: ScoreEditorPage(songId: songId)),
    );
  }

  group('ScoreEditorPage: saving', _saveTests);
  group('ScoreEditorPage: two devices', _twoDeviceTests);
  group('ScoreEditorPage: the ways out', _leaveTests);
  group('ScoreEditorPage: unreadable notes', _unreadableTests);
  group('ScoreEditorPage: leaving a slow save', _slowSaveTests);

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
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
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

    testWidgets('edits left unsaved write nothing, after asking', (
      tester,
    ) async {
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
          overrides: [
            songRepositoryProvider.overrideWithValue(recording),
            appDatabaseProvider.overrideWithValue(database),
          ],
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
      expect(find.textContaining('Preview only'), findsNothing);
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

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard changes'));
      await tester.pumpAndSettle();

      expect(find.byType(ScoreEditorPage), findsNothing);
      expect(recording.saves, isEmpty);
      expect(await database.select(database.scores).get(), isEmpty);
      expect((await recording.stored).single, rich);
    });

    for (final (locale, save) in [('en', 'Save'), ('es', 'Guardar')]) {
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
            overrides: [
              songRepositoryProvider.overrideWithValue(repository),
              appDatabaseProvider.overrideWithValue(database),
            ],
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
          expect(find.text(save).hitTestable(), findsOneWidget);
          expect(tester.getRect(find.text(save)).right, lessThanOrEqualTo(320));
        });
      }

      testWidgets('keeps room for the staff on a phone held sideways '
          '($locale)', (tester) async {
        await pumpAt(tester, const Size(667, 375));

        expect(
          tester.getSize(find.byType(StaffCanvas)).height,
          greaterThan(40),
        );
        expect(find.text(save).hitTestable(), findsOneWidget);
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

/// Saves and reads the notes, and can be slowed or broken.
class _Scores extends DriftScoreRepository {
  _Scores(super.db, {super.session});

  /// When set, reads wait for it.
  Completer<void>? readGate;

  /// When set, writes wait for it.
  Completer<void>? writeGate;
  bool unreadable = false;

  /// What writes are refused with.
  Failure? refusal;
  int saves = 0;

  @override
  Future<Either<Failure, SongNotes>> getNotes(String songId) async {
    await readGate?.future;
    if (unreadable) return const Left(CacheFailure(message: 'bad row'));
    return super.getNotes(songId);
  }

  @override
  Future<Either<Failure, StoredNotes>> saveNotes(
    String songId,
    Score score, {
    required NotesRevision? expected,
    required Map<String, Object?> currentBasis,
    required Map<String, Object?> writtenFor,
  }) {
    saves++;
    if (refusal case final failure?) {
      final held = writeGate;
      return held == null
          ? Future.value(Left(failure))
          : held.future.then((_) => Left(failure));
    }
    Future<Either<Failure, StoredNotes>> write() => super.saveNotes(
      songId,
      score,
      expected: expected,
      currentBasis: currentBasis,
      writtenFor: writtenFor,
    );
    final gate = writeGate;
    return gate == null ? write() : gate.future.then((_) => write());
  }
}

/// The account the screens see.
class _Account extends Notifier<String?> {
  @override
  String? build() => 'u-me';

  void set(String? id) => state = id;
}

final _accountProvider = NotifierProvider<_Account, String?>(_Account.new);

const _verse = SongSection(
  id: 'sec-a',
  name: 'Verse',
  orderIndex: 0,
  lyrics: 'words',
  rehearsalNotes: 'softly',
  chords: [
    ChordCell(root: 'Db', quality: ChordQuality.custom, customLabel: 'Db7#11'),
    ChordCell(root: 'G', beats: 2, extensions: ['9']),
    ChordCell(root: 'C', beats: 2),
  ],
);

const _otherChords = [ChordCell(root: 'F'), ChordCell(root: 'A')];

/// The real app, router and repositories, on one local song.
class _Editor {
  _Editor(this.tester, {bool continueOffline = false}) {
    session = FakeAccountSession('u-me');
    h = AppHarness(
      auth: FakeAuthRepository(
        user: const AuthUser(id: 'u-me', email: 'me@example.com'),
      ),
      entryStorage: continueOffline
          ? MemoryStorage({AppEntryStorageKeys.continueOffline: 'true'})
          : null,
      overrides: [
        accountSessionProvider.overrideWithValue(session),
        currentAccountIdProvider.overrideWith(
          (ref) => ref.watch(_accountProvider),
        ),
        scoreRepositoryProvider.overrideWith((ref) => scores),
      ],
    );
    addTearDown(h.dispose);
    songs = DriftSongRepository(h.db, session: session);
    scores = _Scores(h.db, session: session);
  }

  final WidgetTester tester;
  late final FakeAccountSession session;
  late final AppHarness h;
  late final DriftSongRepository songs;
  late final _Scores scores;

  ProviderContainer get container => ProviderScope.containerOf(
    tester.element(find.byType(BattutaApp)),
    listen: false,
  );
  GoRouter get router => container.read(appRouterProvider);

  String path([String id = 's1']) => '${AppRoutes.repertoire}/$id/notation';

  Future<void> addSong({String id = 's1'}) async {
    final saved = await songs.saveSong(
      Song(
        id: id,
        title: 'Hymn',
        artist: 'A',
        key: 'C',
        tempo: 90,
        sections: const [_verse],
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    expect(saved.isRight(), isTrue);
  }

  Future<Song> song([String id = 's1']) async =>
      (await songs.getSongById(id)).getOrElse((f) => fail(f.message));

  Future<SongEntry> songRow() =>
      (h.db.select(h.db.songs)..where((t) => t.id.equals('s1'))).getSingle();

  Future<List<ScoreEntry>> scoreRows() => h.db.select(h.db.scores).get();

  Future<SongNotes> notes([String id = 's1']) async =>
      (await DriftScoreRepository(h.db, session: session).getNotes(id))
          .getOrElse((f) => fail(f.message));

  /// The first pitch of the stored notes.
  Future<String?> storedPitch([String id = 's1']) async =>
      (await notes(id))
          .stored
          ?.score
          .sections
          .first
          .measures
          .first
          .events
          .first
          .pitch!
          .scientificNotation;

  /// Notes written elsewhere, every one of them [pitch].
  Future<void> write(String pitch, {Song? writtenFor}) async {
    final song = await this.song();
    final repository = DriftScoreRepository(h.db, session: session);
    final source = (writtenFor ?? song).toScore();
    final saved = await repository.saveNotes(
      song.id,
      source.copyWith(
        sections: [
          for (final section in source.sections)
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
      ),
      expected: (await notes()).stored?.revision,
      currentBasis: chordBasisOf(song),
      writtenFor: chordBasisOf(writtenFor ?? song),
    );
    expect(saved.isRight(), isTrue);
  }

  Future<void> changeChords() async {
    final song = await this.song();
    final saved = await songs.saveSong(
      song.copyWith(
        sections: [song.sections.first.copyWith(chords: _otherChords)],
      ),
    );
    expect(saved.isRight(), isTrue);
  }

  /// A stored row this app can't decode.
  Future<void> breakNotes() => h.db
      .update(h.db.scores)
      .write(const ScoresCompanion(sectionsJson: Value('broken')));

  /// Another copy of the notes, in the cloud.
  Future<void> cloudCopy({bool readable = true}) async {
    final score = (await song()).toScore();
    await h.db
        .into(h.db.cacheRecords)
        .insertOnConflictUpdate(
          CacheRecordsCompanion.insert(
            accountId: 'u-me',
            recordKind: CacheKind.scoreConflict,
            recordId: 's1',
            json: jsonEncode({
              'id': 'cloud-row',
              'version_id': 's1',
              'title': 'Hymn',
              'time_signature': score.timeSignature.toJson(),
              'key_signature': 'C',
              'tempo': 90,
              'sections': readable
                  ? [for (final s in score.sections) s.toJson()]
                  : ['broken'],
              'metadata': {chordBasisKey: chordBasisOf(await song())},
              'edited_at': '2026-06-01T10:00:00Z',
              'updated_at': '2026-06-01T10:00:00.000001Z',
            }),
          ),
        );
  }

  Future<void> pump({
    Size size = const Size(1024, 1600),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(h.build());
    await tester.pumpAndSettle();
  }

  /// Opens the editor on top of the song list.
  Future<void> open([String id = 's1']) async {
    unawaited(router.push(path(id)));
    await tester.pumpAndSettle();
  }

  StaffCanvas get canvas =>
      tester.widget<StaffCanvas>(find.byType(StaffCanvas));

  String get shownPitch => canvas
      .score
      .sections
      .first
      .measures
      .first
      .events
      .first
      .pitch!
      .scientificNotation;

  /// Moves the first note to [pitch]. Through the controller, which plays no
  /// sound: the audio plugin is missing here, and its late errors would fail a
  /// test that waits in real time.
  Future<void> edit(String pitch) async {
    tester.widget<RhythmToolbar>(find.byType(RhythmToolbar)).controller
      ..setCursor(sectionId: 'sec-a', measureNumber: 1, eventIndex: 0)
      ..updatePitchAtCursor(Pitch.parse(pitch));
    await tester.pumpAndSettle();
  }

  Finder get saveButton => find.byKey(const Key('notation_save_btn'));

  bool get canSave => tester.widget<FilledButton>(saveButton).onPressed != null;

  Future<void> save() async {
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
  }

  Future<void> answer(String button) async {
    await tester.tap(find.text(button));
    await tester.pumpAndSettle();
  }

  Future<void> back() async {
    await tester.pageBack();
    await tester.pumpAndSettle();
  }
}

const _changedTitle = 'The saved notes changed since you opened them';
const _chordsTitle = 'The chords changed since you opened this song';
const _replaceTitle = 'Replace the saved notes?';
const _replaceMine = 'Replace with mine';
const _openOther = 'Open the other notes';
const _saveAnyway = 'Save my notes anyway';
const _replaceSaved = 'Replace the saved notes';
const _discardTitle = 'Discard your changes to the notes?';
const _discard = 'Discard changes';
const _keep = 'Keep editing';
const _saved = 'Notes saved';
const _writeNew = 'Write new notes';
const _unreadHere = "The saved notes can't be read here";
const _gone = 'they will be gone on every device after syncing';
const _cloudStays = 'The cloud copy stays';
const _earlierChords = 'Your notes are for the earlier chords';
const _tooLate =
    'Your changes to the notes were saved: it was too late to discard them.';

Future<_Editor> _start(WidgetTester tester, {String? stored}) async {
  final e = _Editor(tester);
  await e.addSong();
  if (stored != null) await e.write(stored);
  await e.pump();
  await e.open();
  return e;
}

void _saveTests() {
  /// A song and its editor, open.
  testWidgets('Save stores the notes and leaves the song as it was', (
    tester,
  ) async {
    final e = await _start(tester);
    final before = await e.songRow();
    expect(e.canSave, isFalse);

    await e.edit('F5');
    final cursor = e.canvas.selectedCursor;
    await e.save();

    expect(find.text(_saved), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(e.canSave, isFalse);
    expect(e.canvas.selectedCursor, cursor);
    expect(await e.songRow(), before);
    expect(await e.storedPitch(), 'F5');
    final row = (await e.scoreRows()).single;
    expect(row.isDirty, isTrue);
    expect(jsonDecode(row.metadataJson), {
      chordBasisKey: chordBasisOf(await e.song()),
    });

    await e.back();
    expect(find.byType(ScoreEditorPage), findsNothing);
    await e.open();
    expect(e.shownPitch, 'F5');
  });

  testWidgets('a second Save, and one after our own push, ask nothing', (
    tester,
  ) async {
    final e = await _start(tester);
    await e.edit('F5');
    await e.save();
    await e.h.db
        .update(e.h.db.scores)
        .write(
          const ScoresCompanion(
            isDirty: Value(false),
            remoteUpdatedAt: Value('2026-06-01T10:00:00.000001Z'),
          ),
        );
    await tester.pumpAndSettle();

    await e.edit('G5');
    await e.save();

    expect(find.byType(AlertDialog), findsNothing);
    expect(await e.storedPitch(), 'G5');
  });

  group('the stored notes changed since the editor opened', () {
    for (final (button, stored, shown) in [
      (_replaceMine, 'F5', 'F5'),
      (_openOther, 'A4', 'A4'),
      ('Cancel', 'A4', 'F5'),
    ]) {
      testWidgets(button, (tester) async {
        final e = await _start(tester, stored: 'E5');
        await e.edit('F5');
        await e.write('A4');
        await tester.pumpAndSettle();
        // With edits, nothing on screen moves.
        expect(e.shownPitch, 'F5');

        await e.save();
        expect(find.text(_changedTitle), findsOneWidget);
        expect(await e.storedPitch(), 'A4');
        expect(e.scores.saves, 0);
        await e.answer(button);

        expect(await e.storedPitch(), stored);
        expect(e.shownPitch, shown);
        expect(e.canSave, button == 'Cancel');
      });
    }

    testWidgets('newer notes while the question is open ask again', (
      tester,
    ) async {
      final e = await _start(tester, stored: 'E5');
      await e.edit('F5');
      await e.write('A4');
      await e.save();

      await e.write('B4');
      await e.answer(_replaceMine);

      expect(find.text(_changedTitle), findsOneWidget);
      expect(await e.storedPitch(), 'B4');
      await e.answer(_replaceMine);
      expect(find.byType(AlertDialog), findsNothing);
      expect(await e.storedPitch(), 'F5');
    });

    testWidgets('chords that change while a question is open ask again', (
      tester,
    ) async {
      final e = await _start(tester);
      await e.edit('F5');
      await e.write('A4');
      await e.save();

      await e.changeChords();
      await e.answer(_replaceMine);

      expect(find.textContaining('The chords changed too'), findsOneWidget);
      expect(await e.storedPitch(), 'A4');
    });
  });

  group('the chords changed since the editor opened', () {
    testWidgets('Cancel writes nothing and keeps the edits', (tester) async {
      final e = await _start(tester, stored: 'E5');
      await e.edit('F5');
      await e.changeChords();
      await tester.pumpAndSettle();

      await e.save();
      expect(find.text(_chordsTitle), findsOneWidget);
      // Both lines speak of what saving would do.
      expect(find.textContaining('If you save them'), findsOneWidget);
      expect(find.textContaining('Saving would also replace'), findsOneWidget);
      await e.answer('Cancel');

      expect(await e.storedPitch(), 'E5');
      expect(e.shownPitch, 'F5');
      expect(e.canSave, isTrue);
    });

    testWidgets('Save my notes anyway stores them set aside', (tester) async {
      final e = await _start(tester);
      final written = await e.song();
      await e.edit('F5');
      await e.changeChords();
      await e.save();
      expect(find.textContaining('Saving would also replace'), findsNothing);
      await e.answer(_saveAnyway);

      expect(await e.storedPitch(), 'F5');
      expect((await e.notes()).mismatch, isTrue);
      expect(jsonDecode((await e.scoreRows()).single.metadataJson), {
        chordBasisKey: chordBasisOf(written),
      });
      // Set aside: the editor shows the chords' notes, and says why.
      expect(e.canvas.score.sections.first.measures, hasLength(2));
      expect(e.shownPitch, 'F4');
      expect(
        find.byKey(const ValueKey('notes_mismatch_banner')),
        findsOneWidget,
      );
      expect(find.textContaining("won't be shown"), findsOneWidget);
    });
  });

  group('notes that do not fit the chords', () {
    for (final (button, stored) in [(_replaceSaved, 'F5'), ('Cancel', 'E5')]) {
      testWidgets(button, (tester) async {
        final e = _Editor(tester);
        await e.addSong();
        await e.write('E5');
        await e.changeChords();
        await e.pump();
        await e.open();
        // The chords' own notes, never the ones that do not fit.
        expect(e.shownPitch, 'F4');
        expect(
          find.byKey(const ValueKey('notes_mismatch_banner')),
          findsOneWidget,
        );

        await e.edit('F5');
        await e.save();
        expect(find.text(_replaceTitle), findsOneWidget);
        expect(e.scores.saves, 0);
        await e.answer(button);

        expect(await e.storedPitch(), stored);
        expect(e.shownPitch, 'F5');
        expect(
          find.byKey(const ValueKey('notes_mismatch_banner')),
          button == 'Cancel' ? findsOneWidget : findsNothing,
        );
      });
    }
  });

  testWidgets('everything changed: one question that says all of it', (
    tester,
  ) async {
    final e = await _start(tester, stored: 'E5');
    await e.edit('F5');
    await e.write('A4');
    await e.changeChords();
    await e.save();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(_changedTitle), findsOneWidget);
    expect(find.textContaining('The chords changed too'), findsOneWidget);
    expect(find.textContaining("don't match the chords"), findsOneWidget);
    await e.answer(_replaceMine);

    expect(find.byType(AlertDialog), findsNothing);
    expect(await e.storedPitch(), 'F5');
    expect((await e.notes()).mismatch, isTrue);
  });

  testWidgets('two copies undecided: Save keeps both', (tester) async {
    final e = _Editor(tester);
    await e.addSong();
    await e.write('E5');
    await e.cloudCopy();
    await e.pump();
    await e.open();
    final record = await e.h.db.select(e.h.db.cacheRecords).getSingle();

    await e.edit('F5');
    await e.save();

    expect(find.byType(AlertDialog), findsNothing);
    final notes = await e.notes();
    expect(await e.storedPitch(), 'F5');
    expect(notes.cloud, isNotNull);
    expect(await e.h.db.select(e.h.db.cacheRecords).getSingle(), record);
  });

  testWidgets('with two copies, a question says the cloud one stays', (
    tester,
  ) async {
    final e = await _start(tester, stored: 'E5');
    await e.cloudCopy();
    await e.edit('F5');
    await e.write('A4');
    await e.save();

    expect(find.textContaining('cloud copy stays'), findsOneWidget);
  });

  testWidgets('a song the first sync renamed takes the notes', (tester) async {
    const account = '11111111-1111-4111-8111-111111111111';
    final e = _Editor(tester);
    e.session.signInAs(null);
    await e.addSong(id: 'local-1');
    await e.pump();
    e.container.read(_accountProvider.notifier).set(null);
    await e.open('local-1');
    await e.edit('F5');

    await claimLocalData(e.h.db, account);
    await migrateLegacySongIds(e.h.db, account);
    e.session.signInAs(account);
    e.container.read(_accountProvider.notifier).set(account);
    await tester.pumpAndSettle();
    await e.save();

    final renamed = e.h.db.renamedSongIds['local-1']!;
    expect(find.byType(AlertDialog), findsNothing);
    expect(await e.h.db.select(e.h.db.songs).get(), hasLength(1));
    expect((await e.scoreRows()).single.songId, renamed);
    expect(await e.storedPitch(renamed), 'F5');

    await e.edit('G5');
    await e.save();
    expect(await e.storedPitch(renamed), 'G5');
  });

  group('the account changed', () {
    for (final (name, next) in [('signed out', null), ('another', 'u-ben')]) {
      Future<void> change(_Editor e) async {
        e.session.signInAs(next);
        e.container.read(_accountProvider.notifier).set(next);
        await e.tester.pumpAndSettle();
      }

      testWidgets('$name, with edits: nothing is saved', (tester) async {
        final e = await _start(tester, stored: 'E5');
        await e.edit('F5');
        await change(e);
        // Save stays on, to say why it can't save.
        expect(e.canSave, isTrue);
        await e.save();

        expect(find.textContaining('same account'), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(e.scores.saves, 0);
        expect((await e.scoreRows()).single.sectionsJson, contains('"E"'));
        expect(e.shownPitch, 'F5');
      });

      testWidgets('$name while the question is open: nothing is saved', (
        tester,
      ) async {
        final e = await _start(tester, stored: 'E5');
        await e.edit('F5');
        await e.write('A4');
        await e.save();
        final row = (await e.scoreRows()).single;

        await change(e);
        await e.answer(_replaceMine);

        expect(e.scores.saves, 0);
        expect((await e.scoreRows()).single, row);
        expect(find.textContaining('same account'), findsOneWidget);
      });
    }
  });

  testWidgets('a song you can only view cannot be saved', (tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    await e.h.db
        .update(e.h.db.songs)
        .write(const SongsCompanion(ownerId: Value('u-other')));
    await tester.pumpAndSettle();
    await e.save();

    expect(
      find.text('Only the owner can change this version.'),
      findsOneWidget,
    );
    expect(await e.scoreRows(), isEmpty);
  });

  testWidgets('a song that stops being yours has no Save', (tester) async {
    final e = await _start(tester);
    await e.h.db
        .update(e.h.db.songs)
        .write(const SongsCompanion(ownerId: Value('u-other')));
    await tester.pumpAndSettle();

    await e.edit('F5');

    expect(e.canSave, isFalse);
  });

  group('while the editor is open', () {
    testWidgets('without edits it follows newer notes and chords', (
      tester,
    ) async {
      final e = await _start(tester, stored: 'E5');

      await e.write('A4');
      await tester.pumpAndSettle();
      expect(e.shownPitch, 'A4');

      await e.changeChords();
      await tester.pumpAndSettle();
      expect(e.shownPitch, 'F4');
      expect(e.canSave, isFalse);
      expect(
        find.byKey(const ValueKey('notes_mismatch_banner')),
        findsOneWidget,
      );
    });

    testWidgets('a write elsewhere does not reload it', (tester) async {
      final e = await _start(tester, stored: 'E5');
      final controller = tester
          .widget<RhythmToolbar>(find.byType(RhythmToolbar))
          .controller;
      controller.nextNote();
      final cursor = controller.state.cursor;

      await e.addSong(id: 's2');
      await tester.pumpAndSettle();

      final after = tester
          .widget<RhythmToolbar>(find.byType(RhythmToolbar))
          .controller;
      expect(after, same(controller));
      expect(after.state.cursor, cursor);
    });

    testWidgets('edits undone catch up with what arrived', (tester) async {
      final e = await _start(tester, stored: 'E5');
      await e.edit('F5');
      await e.write('A4');
      await tester.pumpAndSettle();
      expect(e.shownPitch, 'F5');

      await e.edit('E5');

      expect(e.shownPitch, 'A4');
      expect(e.canSave, isFalse);
    });

    testWidgets('a deleted song leaves the edits; Save says it is gone', (
      tester,
    ) async {
      final e = await _start(tester);
      await e.edit('F5');
      await e.songs.deleteSong('s1');
      await tester.pumpAndSettle();
      expect(e.shownPitch, 'F5');

      await e.save();

      expect(find.textContaining('no longer available'), findsOneWidget);
      expect(e.shownPitch, 'F5');
      expect(await e.scoreRows(), isEmpty);
    });

    testWidgets('a deleted song with no edits says not found', (tester) async {
      final e = await _start(tester);
      await e.songs.deleteSong('s1');
      await tester.pumpAndSettle();

      expect(find.textContaining('not found'), findsOneWidget);
    });

    testWidgets('notes not downloaded yet are mentioned', (tester) async {
      final e = _Editor(tester);
      await e.addSong();
      await e.h.db
          .update(e.h.db.songs)
          .write(const SongsCompanion(remoteUpdatedAt: Value('2026-01-01')));
      await e.pump();
      await e.open();

      expect(
        find.text('Notes from another device may not be downloaded yet'),
        findsOneWidget,
      );
    });
  });

  group('reading the notes', () {
    testWidgets('no editor and no Save until they are read', (tester) async {
      final e = _Editor(tester);
      await e.addSong();
      await e.write('E5');
      await e.pump();
      e.scores.readGate = Completer<void>();
      unawaited(e.router.push(e.path()));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byType(ScoreEditorPage), findsOneWidget);
      expect(find.byType(StaffCanvas), findsNothing);
      expect(e.saveButton, findsNothing);

      e.scores.readGate!.complete();
      await tester.pumpAndSettle();
      expect(e.shownPitch, 'E5');
    });

    testWidgets('a failed read offers Retry, never an empty editor', (
      tester,
    ) async {
      final e = _Editor(tester);
      await e.addSong();
      await e.write('E5');
      e.scores.unreadable = true;
      await e.pump();
      await e.open();

      expect(find.textContaining("couldn't be read"), findsOneWidget);
      expect(find.byType(StaffCanvas), findsNothing);
      expect(e.saveButton, findsNothing);
      // The row itself is fine: nothing to write over.
      expect(find.text(_writeNew), findsNothing);

      e.scores.unreadable = false;
      await e.answer('Retry');
      expect(e.shownPitch, 'E5');
    });

    testWidgets('notes that stop being readable are replaced only after the '
        'question', (tester) async {
      final e = await _start(tester, stored: 'E5');
      await e.edit('F5');
      await e.breakNotes();
      await tester.pumpAndSettle();
      await e.save();

      expect(find.text(_replaceTitle), findsOneWidget);
      expect(find.textContaining(_unreadHere), findsOneWidget);
      expect(e.scores.saves, 0);
      await e.answer('Cancel');
      expect((await e.scoreRows()).single.sectionsJson, 'broken');
      expect(e.shownPitch, 'F5');
      expect(e.canSave, isTrue);

      await e.save();
      await e.answer(_replaceSaved);
      expect(await e.storedPitch(), 'F5');
    });
  });

  for (final (name, failure, text, tries) in [
    (
      'a failed write',
      const CacheFailure(message: 'disk full') as Failure,
      "couldn't be saved",
      1,
    ),
    // Never a loop without a question to stop it.
    (
      'a write that keeps being refused as stale',
      BackendErrorCode.notesChanged.failure(),
      "couldn't be saved",
      3,
    ),
  ]) {
    testWidgets('$name is said and keeps the edits', (tester) async {
      final e = await _start(tester);
      await e.edit('F5');
      e.scores.refusal = failure;
      await e.save();

      expect(find.textContaining(text), findsOneWidget);
      expect(e.scores.saves, tries);
      expect(e.shownPitch, 'F5');
      expect(e.canSave, isTrue);
    });
  }

  testWidgets('a double tap saves once', (tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    e.scores.readGate = Completer<void>();
    await tester.tap(e.saveButton);
    await tester.tap(e.saveButton);
    await tester.pump();
    expect(e.canSave, isFalse);

    e.scores.readGate!.complete();
    await tester.pumpAndSettle();

    expect(e.scores.saves, 1);
    expect(await e.scoreRows(), hasLength(1));
  });

  group('leaving', () {
    final ways = <String, Future<void> Function(_Editor)>{
      'Back': (e) => e.back(),
      'the system back': (e) async {
        await e.tester.binding.handlePopRoute();
        await e.tester.pumpAndSettle();
      },
      'another tab': (e) async {
        await e.tester.tap(find.text('Settings'));
        await e.tester.pumpAndSettle();
      },
      'a link': (e) async {
        e.router.go(AppRoutes.live);
        await e.tester.pumpAndSettle();
      },
    };

    for (final MapEntry(key: name, value: leave) in ways.entries) {
      testWidgets('by $name with edits asks first', (tester) async {
        final e = await _start(tester);
        await e.edit('F5');

        await leave(e);
        expect(find.text(_discardTitle), findsOneWidget);
        await e.answer(_keep);
        expect(find.byType(ScoreEditorPage), findsOneWidget);
        expect(e.shownPitch, 'F5');

        await leave(e);
        expect(find.byType(AlertDialog), findsOneWidget);
        await e.answer(_discard);
        expect(find.byType(ScoreEditorPage), findsNothing);
        expect(await e.scoreRows(), isEmpty);
        expect(tester.takeException(), isNull);
      });

      testWidgets('by $name without edits just leaves', (tester) async {
        final e = await _start(tester);

        await leave(e);

        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(ScoreEditorPage), findsNothing);
      });
    }

    testWidgets('during a save, discarding writes nothing', (tester) async {
      final e = await _start(tester);
      await e.edit('F5');
      final gate = e.scores.readGate = Completer<void>();
      await tester.tap(e.saveButton);
      await tester.pump();

      await tester.pageBack();
      // Long enough for leaving to stop waiting for the save.
      await tester.pump(const Duration(seconds: 6));
      await tester.pump(const Duration(seconds: 1));
      // The read ends right after the answer, while the page is still there.
      await tester.tap(find.text(_discard));
      gate.complete();
      await tester.pumpAndSettle();

      expect(e.scores.saves, 0);
      expect(await e.scoreRows(), isEmpty);
      expect(find.byType(ScoreEditorPage), findsNothing);
    });
  });
}

/// The plan's check by hand, on two real databases and an in-memory server.
void _twoDeviceTests() {
  const me = '11111111-1111-4111-8111-111111111111';
  const song = 'aaaaaaaa-0000-4000-8000-000000000001';

  testWidgets('edit on both with one offline, sync, choose', (tester) async {
    final server = FakeSongBackend();
    final phone = _Editor(tester);
    final session = FakeAccountSession(me);
    final ipad = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    addTearDown(ipad.close);
    final ipadSongs = DriftSongRepository(ipad, session: session);
    final ipadNotes = DriftScoreRepository(ipad, session: session);

    Future<Future<void> Function()> syncOf(AppDatabase db) async {
      final client = (await tester.runAsync(() => signedInClient(me, server)))!;
      addTearDown(client.dispose);
      final service = SupabaseCloudSyncService(
        db: db,
        clientManager: SupabaseClientManager(),
        clientProvider: () => client,
      );
      return () async {
        // Started here, where the pages watch the database; the client's own
        // isolate only answers in real time.
        CloudSyncResult? result;
        unawaited(service.syncAll().then((r) => result = r));
        for (var i = 0; i < 1000 && result == null; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
          await tester.pump();
        }
        expect(result?.isSuccess, isTrue, reason: result?.errorMessage);
        await tester.pumpAndSettle();
      };
    }

    final syncPhone = await syncOf(phone.h.db);
    final syncIpad = await syncOf(ipad);
    Future<SongNotes> ipadRead() async =>
        (await ipadNotes.getNotes(song)).getOrElse((f) => fail(f.message));
    String? pitch(StoredNotes? notes) => notes
        ?.score
        .sections
        .first
        .measures
        .first
        .events
        .first
        .pitch!
        .scientificNotation;

    phone.session.signInAs(me);
    await phone.pump();
    phone.container.read(_accountProvider.notifier).set(me);
    await ipadSongs.saveSong(
      Song(
        id: song,
        title: 'Hymn',
        artist: 'A',
        key: 'C',
        tempo: 90,
        sections: const [_verse],
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    await syncIpad();
    await syncPhone();

    // Both edit; the iPad is offline.
    await phone.open(song);
    await phone.edit('F5');
    await phone.save();
    final mine = (await ipadSongs.getSongById(song))
        .getOrElse((f) => fail('$f'));
    final offline = mine.toScore();
    expect(
      (await ipadNotes.saveNotes(
        song,
        offline.copyWith(
          sections: [
            offline.sections.first.copyWith(
              measures: [
                for (final measure in offline.sections.first.measures)
                  measure.copyWith(
                    events: [
                      for (final event in measure.events)
                        event.copyWith(pitch: Pitch.parse('A4')),
                    ],
                  ),
              ],
            ),
          ],
        ),
        expected: null,
        currentBasis: chordBasisOf(mine),
        writtenFor: chordBasisOf(mine),
      )).isRight(),
      isTrue,
    );

    await syncPhone();
    await syncIpad();
    // Both copies survive, and the iPad is asked to choose.
    expect(pitch((await ipadRead()).stored), 'A4');
    expect((await ipadRead()).cloud, isNotNull);

    // The phone has edits on screen while the iPad's choice arrives.
    await phone.edit('G5');
    expect(
      (await ipadNotes.resolveConflict(
        song,
        keepMine: true,
        shown: await ipadRead(),
      )).isRight(),
      isTrue,
    );
    await syncIpad();
    await syncPhone();
    expect(phone.shownPitch, 'G5');
    expect(await phone.storedPitch(song), 'A4');

    await phone.save();
    expect(find.text(_changedTitle), findsOneWidget);
    await phone.answer(_replaceMine);
    await syncPhone();
    await syncIpad();

    expect(await phone.storedPitch(song), 'G5');
    expect(pitch((await ipadRead()).stored), 'G5');
    expect((await ipadRead()).cloud, isNull);
    final active = server.tables['scores']!.where(
      (r) => r['deleted_at'] == null,
    );
    expect(active, hasLength(1));
  });
}

void _leaveTests() {
  /// Starts a save that waits on [e]'s gates.
  Future<void> startSave(_Editor e) async {
    await e.tester.tap(e.saveButton);
    await e.tester.pump();
  }

  Future<void> leave(_Editor e) async {
    await e.tester.pageBack();
    await e.tester.pump();
    await e.tester.pump(const Duration(seconds: 1));
  }

  /// The app's own way of ending an account.
  Future<void> end(_Editor e, AccountNotice notice) async {
    e.container.read(accountNoticeProvider.notifier).show(notice);
    e.session.signInAs(null);
    e.container.read(_accountProvider.notifier).set(null);
    e.h.auth.emit(null);
    await e.tester.pumpAndSettle();
  }

  for (final notice in AccountNotice.values.where(
    (n) => n != AccountNotice.sessionEnded,
  )) {
    testWidgets('a waiting "${notice.name}" shows once the editor is left', (
      tester,
    ) async {
      final e = _Editor(tester, continueOffline: true);
      await e.addSong();
      await e.pump();
      await e.open();
      await e.edit('F5');

      await end(e, notice);
      await e.answer(_keep);
      expect(find.byType(ScoreEditorPage), findsOneWidget);

      await e.back();
      await e.answer(_discard);

      expect(find.byType(ScoreEditorPage), findsNothing);
      expect(find.text('Welcome to Battuta'), findsOneWidget);
      expect(e.container.read(accountNoticeProvider), notice);
      expect(
        e.router.routerDelegate.currentConfiguration.uri.path,
        AppRoutes.welcome,
      );
    });
  }

  testWidgets('a refused tab is not asked about again', (tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await e.answer(_keep);

    // What makes the app look at the route again, with nowhere to send it.
    final notice = e.container.read(accountNoticeProvider.notifier);
    notice.show(AccountNotice.sessionEnded);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(e.shownPitch, 'F5');

    // Nor once there is nothing to lose: the tap is not followed later.
    await e.save();
    notice.clear();
    await tester.pumpAndSettle();
    expect(find.byType(ScoreEditorPage), findsOneWidget);
    expect(await e.storedPitch(), 'F5');
    await e.back();
    expect(find.byType(ScoreEditorPage), findsNothing);
    expect(
      e.router.routerDelegate.currentConfiguration.uri.path,
      isNot(AppRoutes.settings),
    );
  });

  testWidgets('a link to another song opens that song', (tester) async {
    final e = _Editor(tester);
    await e.addSong();
    await e.addSong(id: 's2');
    await e.pump();
    e.router.go(e.path());
    await tester.pumpAndSettle();
    await e.edit('F5');

    e.router.go(e.path('s2'));
    await tester.pumpAndSettle();
    await e.answer(_discard);

    expect(e.shownPitch, isNot('F5'));
    await e.edit('G5');
    await e.save();
    expect(await e.storedPitch('s2'), 'G5');
    expect((await e.notes()).stored, isNull);
  });

  testWidgets('a save question closes before the leave question', (
    tester,
  ) async {
    final e = await _start(tester, stored: 'E5');
    await e.edit('F5');
    await e.write('A4');
    await e.save();

    e.router.go(AppRoutes.live);
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(_discardTitle), findsOneWidget);
    await e.answer(_keep);
    expect(find.byType(AlertDialog), findsNothing);
    expect(e.shownPitch, 'F5');
    expect(e.scores.saves, 0);
    expect(e.canSave, isTrue);
  });

  testWidgets('no question outlives the page', (tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    await e.back();
    final route = ModalRoute.of(tester.element(find.byType(StaffCanvas)))!;

    route.navigator!.removeRoute(route);
    await tester.pumpAndSettle();

    expect(find.byType(ScoreEditorPage), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('leaving during a save that works asks nothing', (tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    final gate = e.scores.readGate = Completer<void>();
    await startSave(e);

    await leave(e);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(ScoreEditorPage), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(ScoreEditorPage), findsNothing);
    expect(await e.storedPitch(), 'F5');
  });

  testWidgets('leaving during a save that has to ask shows its question', (
    tester,
  ) async {
    final e = await _start(tester, stored: 'E5');
    await e.edit('F5');
    await e.write('A4');
    final gate = e.scores.readGate = Completer<void>();
    await startSave(e);

    await leave(e);
    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(_changedTitle), findsOneWidget);
    await e.answer('Cancel');
    expect(find.byType(ScoreEditorPage), findsOneWidget);
    await e.back();
    await e.answer(_discard);
    expect(find.byType(ScoreEditorPage), findsNothing);
    expect(await e.storedPitch(), 'A4');
  });

  testWidgets('leaving during a save that fails says so first', (tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    e.scores.refusal = const CacheFailure(message: 'disk full');
    final gate = e.scores.readGate = Completer<void>();
    await startSave(e);

    await leave(e);
    gate.complete();
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't be saved"), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(e.shownPitch, 'F5');
    await e.back();
    await e.answer(_discard);
    expect(find.byType(ScoreEditorPage), findsNothing);
  });

  testWidgets('a write that never answers does not hold the user', (
    tester,
  ) async {
    final e = await _start(tester);
    await e.edit('F5');
    e.scores.writeGate = Completer<void>();
    await startSave(e);

    await leave(e);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await e.answer(_keep);
    expect(find.byType(ScoreEditorPage), findsOneWidget);

    await leave(e);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await e.answer(_discard);
    expect(find.byType(ScoreEditorPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a write that hangs after its question does not trap either', (
    tester,
  ) async {
    final e = await _start(tester, stored: 'E5');
    await e.edit('F5');
    await e.write('A4');
    e.scores.writeGate = Completer<void>();
    await e.save();
    await e.answer(_replaceMine);

    await leave(e);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();

    expect(find.text(_discardTitle), findsOneWidget);
    await e.answer(_discard);
    expect(find.byType(ScoreEditorPage), findsNothing);
  });

  testWidgets('a write that ends under the leave question leaves', (
    tester,
  ) async {
    final e = await _start(tester);
    await e.edit('F5');
    final gate = e.scores.writeGate = Completer<void>();
    await startSave(e);
    await leave(e);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text(_discardTitle), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(ScoreEditorPage), findsNothing);
    expect(await e.storedPitch(), 'F5');
  });

  testWidgets('a save that has to ask waits behind the leave question', (
    tester,
  ) async {
    final e = await _start(tester, stored: 'E5');
    await e.edit('F5');
    await e.write('A4');
    final gate = e.scores.readGate = Completer<void>();
    await startSave(e);
    await leave(e);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(_discardTitle), findsOneWidget);
    await e.answer(_keep);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(_changedTitle), findsOneWidget);
    await e.answer('Cancel');
    expect(e.scores.saves, 0);
  });

  for (final (name, unfit) in [
    ('unfit notes', true),
    ('missing notes', false),
  ]) {
    testWidgets('a phone held sideways shows notes under the $name notice', (
      tester,
    ) async {
      final e = _Editor(tester);
      await e.addSong();
      if (unfit) {
        await e.write('E5');
        await e.changeChords();
      } else {
        await e.h.db
            .update(e.h.db.songs)
            .write(const SongsCompanion(remoteUpdatedAt: Value('2026-01-01')));
      }
      await e.pump(size: const Size(844, 390));
      await e.open();
      final text = unfit
          ? 'saved notes no longer match the chords'
          : 'may not be downloaded yet';

      expect(tester.getSize(find.byType(StaffCanvas)).height, greaterThan(110));
      expect(find.textContaining(text), findsOneWidget);
      final line = find.byKey(const ValueKey('notation_notice_line'));
      expect(tester.getSize(line).height, greaterThanOrEqualTo(44));
      // A tap shows all of it.
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(find.textContaining(text), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }
}

/// An editor over notes that can't be decoded, after "Write new notes".
Future<_Editor> _writeNewNotes(
  WidgetTester tester, {
  bool cloud = false,
  bool cloudReadable = true,
}) async {
  final e = _Editor(tester);
  await e.addSong();
  await e.write('E5');
  if (cloud) await e.cloudCopy(readable: cloudReadable);
  await e.breakNotes();
  await e.pump();
  await e.open();
  await e.answer(_writeNew);
  return e;
}

void _unreadableTests() {
  testWidgets('new notes replace them only after the question', (tester) async {
    final e = _Editor(tester);
    await e.addSong();
    await e.write('E5');
    await e.breakNotes();
    await e.pump();
    await e.open();
    final row = (await e.scoreRows()).single;
    expect(find.textContaining("couldn't be read"), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    await e.answer(_writeNew);
    final fromChords = e.shownPitch;
    expect(e.canSave, isFalse);
    await e.edit('F5');
    expect(e.shownPitch, isNot(fromChords));
    await e.save();

    expect(find.text(_replaceTitle), findsOneWidget);
    expect(find.textContaining(_unreadHere), findsOneWidget);
    expect(find.textContaining(_gone), findsOneWidget);
    expect(find.textContaining(_cloudStays), findsNothing);
    expect(find.textContaining(_earlierChords), findsNothing);
    expect(e.scores.saves, 0);
    await e.answer('Cancel');
    expect((await e.scoreRows()).single, row);
    expect(e.shownPitch, 'F5');

    await e.save();
    await e.answer(_replaceSaved);
    expect((await e.scoreRows()).single.id, row.id);
    expect(await e.storedPitch(), 'F5');
    expect(find.text(_saved), findsOneWidget);
    // The stored notes are readable again: the next Save asks nothing.
    await e.edit('G5');
    await e.save();
    expect(find.byType(AlertDialog), findsNothing);
    expect(await e.storedPitch(), 'G5');
  });

  testWidgets('notes made readable meanwhile are not replaced unasked', (
    tester,
  ) async {
    final e = await _writeNewNotes(tester);
    await e.edit('F5');
    await e.save();
    // A sync brings a readable row while the question is open.
    await e.h.db
        .update(e.h.db.scores)
        .write(const ScoresCompanion(sectionsJson: Value('[]')));
    await e.answer(_replaceSaved);

    expect(find.text(_changedTitle), findsOneWidget);
    expect((await e.scoreRows()).single.sectionsJson, '[]');
  });

  testWidgets('another unreadable row while the question is open asks again', (
    tester,
  ) async {
    final e = await _writeNewNotes(tester);
    await e.edit('F5');
    await e.save();
    await e.h.db
        .update(e.h.db.scores)
        .write(const ScoresCompanion(sectionsJson: Value('broken again')));
    await e.answer(_replaceSaved);

    expect(find.text(_replaceTitle), findsOneWidget);
    expect((await e.scoreRows()).single.sectionsJson, 'broken again');
    await e.answer(_replaceSaved);
    expect(await e.storedPitch(), 'F5');
  });

  testWidgets('a row repaired without a new revision still asks', (
    tester,
  ) async {
    final e = _Editor(tester);
    await e.addSong();
    await e.write('E5');
    final time = (await e.scoreRows()).single.timeSignatureJson;
    Future<void> timeSignature(String json) => e.h.db
        .update(e.h.db.scores)
        .write(ScoresCompanion(timeSignatureJson: Value(json)));
    await timeSignature('broken');
    await e.pump();
    await e.open();
    await e.answer(_writeNew);
    await e.edit('F5');

    await timeSignature(time);
    await tester.pumpAndSettle();
    await e.save();

    expect(find.text(_changedTitle), findsOneWidget);
    expect(await e.storedPitch(), 'E5');
  });

  for (final (name, readable) in [
    ('a cloud copy waiting', true),
    ('a cloud copy that cannot be read either', false),
  ]) {
    testWidgets('with $name, the question does not say every device', (
      tester,
    ) async {
      final e = await _writeNewNotes(
        tester,
        cloud: true,
        cloudReadable: readable,
      );
      final record = await e.h.db.select(e.h.db.cacheRecords).getSingle();
      await e.edit('F5');
      await e.save();

      expect(find.textContaining(_unreadHere), findsOneWidget);
      expect(find.textContaining('every device'), findsNothing);
      expect(
        find.textContaining(_cloudStays),
        readable ? findsOneWidget : findsNothing,
      );
      await e.answer(_replaceSaved);

      expect(await e.storedPitch(), 'F5');
      expect(await e.h.db.select(e.h.db.cacheRecords).getSingle(), record);
    });
  }

  testWidgets('chords that change before the first edit are followed', (
    tester,
  ) async {
    final e = await _writeNewNotes(tester);
    await e.changeChords();
    await tester.pumpAndSettle();

    expect(e.shownPitch, 'F4');
    await e.edit('F5');
    await e.save();
    expect(find.textContaining(_earlierChords), findsNothing);
    await e.answer(_replaceSaved);
    expect((await e.notes()).mismatch, isFalse);
  });

  testWidgets('chords that change after the first edit are in the question', (
    tester,
  ) async {
    final e = await _writeNewNotes(tester);
    await e.edit('F5');
    await e.changeChords();
    await tester.pumpAndSettle();
    await e.save();

    expect(find.textContaining(_earlierChords), findsOneWidget);
    await e.answer(_replaceSaved);
    expect((await e.notes()).mismatch, isTrue);
  });

  testWidgets('a row that breaks under unedited notes leaves them on screen', (
    tester,
  ) async {
    final e = await _start(tester, stored: 'E5');
    await e.breakNotes();
    await tester.pumpAndSettle();

    expect(e.shownPitch, 'E5');
    expect(find.text(_writeNew), findsNothing);
  });

  testWidgets('a song you can only view offers no new notes', (tester) async {
    final e = _Editor(tester);
    await e.addSong();
    await e.write('E5');
    await e.breakNotes();
    // As pulled: somebody else's unsent notes are never read.
    await e.h.db
        .update(e.h.db.scores)
        .write(const ScoresCompanion(isDirty: Value(false)));
    await e.pump();
    await e.open();
    expect(find.text(_writeNew), findsOneWidget);

    await e.h.db
        .update(e.h.db.songs)
        .write(const SongsCompanion(ownerId: Value('u-other')));
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't be read"), findsOneWidget);
    expect(find.text(_writeNew), findsNothing);
  });

  for (final (locale, write, save) in [
    ('en', _writeNew, 'Save'),
    ('es', 'Escribir notas nuevas', 'Guardar'),
  ]) {
    testWidgets('the page and its question fit 320 pt at 160% ($locale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final database = AppDatabase(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      addTearDown(database.close);
      final sampleNotesSong = Song(
        id: 'score-song-1',
        title: 'Holy, Holy, Holy',
        artist: 'Reginald Heber',
        key: 'C',
        tempo: 96,
        sections: const [_verse],
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      await DriftScoreRepository(database)
          .saveScore(sampleNotesSong.toScore(), songId: 'score-song-1');
      await database
          .update(database.scores)
          .write(const ScoresCompanion(sectionsJson: Value('broken')));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            songRepositoryProvider.overrideWithValue(
              InMemorySongRepository(initialSongs: [sampleNotesSong]),
            ),
            appDatabaseProvider.overrideWithValue(database),
          ],
          child: MaterialApp(
            locale: Locale(locale),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const ScoreEditorPage(songId: 'score-song-1'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.widgetWithText(TextButton, write);
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);

      await tester.tap(button);
      await tester.pumpAndSettle();
      tester
          .widget<RhythmToolbar>(find.byType(RhythmToolbar))
          .controller
          .assignDuration(RhythmicValue.eighth);
      await tester.pumpAndSettle();
      await tester.tap(find.text(save));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

void _slowSaveTests() {
  Future<void> systemBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  /// A save whose write is held, and the gate that lets it end.
  Future<(_Editor, Completer<void>)> held(WidgetTester tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    final gate = e.scores.writeGate = Completer<void>();
    await tester.tap(e.saveButton);
    await tester.pump();
    return (e, gate);
  }

  /// Leaves a held save by discarding, once leaving stops waiting for it.
  Future<void> discard(_Editor e) async {
    await e.tester.pageBack();
    await e.tester.pump(const Duration(seconds: 6));
    await e.tester.pumpAndSettle();
    await e.answer(_discard);
    expect(find.byType(ScoreEditorPage), findsNothing);
  }

  testWidgets('Back twice leaves once', (tester) async {
    final (e, gate) = await held(tester);

    await systemBack(tester);
    await systemBack(tester);
    gate.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(ScoreEditorPage), findsNothing);
    expect(find.text('Hymn'), findsOneWidget);
    expect(
      e.router.routerDelegate.currentConfiguration.uri.path,
      AppRoutes.repertoire,
    );
    expect(await e.storedPitch(), 'F5');
  });

  testWidgets('a save that lands after Discard says so', (tester) async {
    final (e, gate) = await held(tester);
    await discard(e);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.text(_tooLate), findsOneWidget);
    expect(await e.storedPitch(), 'F5');
  });

  testWidgets('a save refused after Discard says nothing', (tester) async {
    final e = await _start(tester);
    await e.edit('F5');
    e.scores.refusal = const CacheFailure(message: 'disk full');
    final gate = e.scores.writeGate = Completer<void>();
    await tester.tap(e.saveButton);
    await tester.pump();
    await discard(e);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
    expect(await e.scoreRows(), isEmpty);
  });

  testWidgets('a save that lands after the page was taken away says nothing', (
    tester,
  ) async {
    final (e, gate) = await held(tester);
    final route = ModalRoute.of(tester.element(find.byType(StaffCanvas)))!;
    route.navigator!.removeRoute(route);
    await tester.pumpAndSettle();

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
    expect(await e.storedPitch(), 'F5');
  });

  for (final saves in [false, true]) {
    testWidgets('an invite opens once the editor is left by '
        '${saves ? 'Save and Back' : 'Back and Discard'}', (tester) async {
      final e = await _start(tester);
      await e.edit('F5');

      e.container.read(pendingInviteTokenProvider.notifier).set('tok-1');
      await tester.pumpAndSettle();
      expect(find.byType(ScoreEditorPage), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(e.shownPitch, 'F5');

      if (saves) await e.save();
      expect(find.byType(ScoreEditorPage), findsOneWidget);
      await e.back();
      if (!saves) await e.answer(_discard);

      expect(find.byType(JoinPage), findsOneWidget);
      expect(
        e.router.routerDelegate.currentConfiguration.uri.path,
        AppRoutes.join('tok-1'),
      );
    });
  }
}
