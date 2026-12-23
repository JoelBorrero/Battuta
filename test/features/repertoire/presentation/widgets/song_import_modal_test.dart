import 'dart:async';
import 'dart:convert';

import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/services/song_import_export_service.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/widgets/import_conflict_dialog.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_import_modal.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

import '../../../../support/fake_account_session.dart';

void main() {
  Widget buildTestWidget({InMemorySongRepository? repo}) {
    final songRepo = repo ?? InMemorySongRepository();

    return ProviderScope(
      overrides: [
        songRepositoryProvider.overrideWithValue(songRepo),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => SongImportModal.show(context),
              child: const Text('Open Modal'),
            ),
          ),
        ),
      ),
    );
  }

  group('SongImportModal', () {
    testWidgets('opens modal and displays header and import mode options', (tester) async {
      await tester.pumpWidget(buildTestWidget());

      await tester.tap(find.text('Open Modal'));
      await tester.pumpAndSettle();

      expect(find.text('Import Song / Lead Sheet'), findsOneWidget);
      expect(find.text('By URL'), findsOneWidget);
      expect(find.text('Gemini Scan'), findsOneWidget);
      expect(find.text('Text / JSON'), findsOneWidget);
      expect(find.byKey(const ValueKey('song_import_url_field')), findsOneWidget);
      expect(find.text('Cifra Club'), findsOneWidget);
      expect(find.text('LaCuerda'), findsOneWidget);
    });

    testWidgets('switches to Gemini Scan tab and displays camera & gallery action buttons', (tester) async {
      await tester.pumpWidget(buildTestWidget());

      await tester.tap(find.text('Open Modal'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Gemini Scan'));
      await tester.pumpAndSettle();

      expect(find.text('Read Sheet Music with Gemini AI'), findsOneWidget);
      expect(find.text('Capture with Camera'), findsOneWidget);
      expect(find.text('Select from Photo Library'), findsOneWidget);
    });

    testWidgets('the scan icon sits on the info wash of the theme', (
      tester,
    ) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.tap(find.text('Open Modal'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gemini Scan'));
      await tester.pumpAndSettle();

      final icon = find.byIcon(Icons.document_scanner);
      final circle = tester.widget<Container>(
        find.ancestor(of: icon, matching: find.byType(Container)).first,
      );
      final brand = BattutaBrand.of(tester.element(icon));
      expect((circle.decoration! as BoxDecoration).color, brand.wash(brand.info));
    });

    testWidgets('typing plain text on Text tab updates preview and sections live', (tester) async {
      await tester.pumpWidget(buildTestWidget());

      await tester.tap(find.text('Open Modal'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Text / JSON'));
      await tester.pumpAndSettle();

      expect(find.text('Paste Clipboard'), findsOneWidget);
      expect(find.text('Load Sample'), findsOneWidget);
      expect(find.text('How to Format Your Lead Sheet'), findsOneWidget);

      const leadSheet = '''
// Title: Living Hope
// Artist: Phil Wickham
// Key: Eb
// Tempo: 72
// Time: 4/4

// Verse 1
[Eb]How great the chasm that lay between us

// Chorus (2x)
[Ab]Hallelujah praise the one who set me free
''';

      await tester.enterText(
        find.byKey(const ValueKey('song_import_text_field')),
        leadSheet,
      );
      await tester.pumpAndSettle();

      expect(find.text('Living Hope'), findsOneWidget);
      expect(find.text('Phil Wickham'), findsOneWidget);
      expect(find.text('Key: Eb'), findsOneWidget);
      expect(find.text('Plain Text Lead Sheet (with // comments)'), findsOneWidget);
      expect(find.text('2 sections • 72 BPM'), findsOneWidget);
    });

    testWidgets('tapping Load Sample on Text tab populates template and saves to repository', (tester) async {
      final repo = InMemorySongRepository();
      await tester.pumpWidget(buildTestWidget(repo: repo));

      await tester.tap(find.text('Open Modal'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Text / JSON'));
      await tester.pumpAndSettle();

      // Tap Load Sample
      await tester.tap(find.text('Load Sample'));
      await tester.pumpAndSettle();

      expect(find.text('Amazing Grace'), findsOneWidget);
      expect(find.text('John Newton'), findsOneWidget);
      expect(find.text('Key: G'), findsOneWidget);
      expect(find.text('2 sections • 72 BPM'), findsOneWidget);

      // Tap Import Song
      await tester.tap(find.widgetWithText(FilledButton, 'Import Song'));
      await tester.pumpAndSettle();

      final songsResult = await repo.getAllSongs();
      final songs = songsResult.fold((_) => [], (s) => s);
      expect(songs.any((s) => s.title == 'Amazing Grace'), isTrue);

      // Modal closed
      expect(find.byType(SongImportModal), findsNothing);
    });

    testWidgets('pasting JSON backup displays JSON badge and imports successfully', (tester) async {
      final repo = InMemorySongRepository();
      await tester.pumpWidget(buildTestWidget(repo: repo));

      await tester.tap(find.text('Open Modal'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Text / JSON'));
      await tester.pumpAndSettle();

      const jsonStr = r'''
{
  "id": "json-song-1",
  "title": "King of Kings",
  "artist": "Hillsong",
  "key": "D",
  "tempo": 68,
  "timeSignature": {"$1": 4, "$2": 4},
  "sections": [
    {
      "id": "sec-1",
      "name": "Verse 1",
      "chords": [],
      "lyrics": "In the darkness we were waiting",
      "repeatCount": 1,
      "orderIndex": 0
    }
  ],
  "tags": ["praise"],
  "createdAt": "2026-01-01T00:00:00.000",
  "updatedAt": "2026-01-01T00:00:00.000"
}
''';

      await tester.enterText(
        find.byKey(const ValueKey('song_import_text_field')),
        jsonStr,
      );
      await tester.pumpAndSettle();

      expect(find.text('King of Kings'), findsOneWidget);
      expect(find.text('Hillsong'), findsOneWidget);
      expect(find.text('Key: D'), findsOneWidget);
      expect(find.text('JSON Backup (1 song)'), findsOneWidget);
      expect(find.text('1 section • 68 BPM'), findsOneWidget);

      await tester.tap(find.text('Import Song'));
      await tester.pumpAndSettle();

      final songsResult = await repo.getAllSongs();
      final songs = songsResult.fold((_) => [], (s) => s);
      expect(songs.any((s) => s.title == 'King of Kings'), isTrue);
    });
  });

  group('SongImportModal, songs already stored', () {
    late AppDatabase db;
    late _Songs songs;
    final stored = DateTime(2026, 3, 1, 9);

    Song song(String id, {String key = 'C', String? title}) => Song(
      id: id,
      title: title ?? 'Title $id',
      artist: 'Band',
      key: key,
      tempo: 90,
      createdAt: stored,
      updatedAt: stored,
    );

    setUp(() {
      db = AppDatabase(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
      songs = _Songs(db, session: FakeAccountSession('me'));
    });
    tearDown(() => db.close());

    Future<List<SongEntry>> rows() => (db.select(
      db.songs,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get();

    Future<void> keep(String id) async =>
        (await songs.saveSong(song(id))).getOrElse((f) => throw f);

    /// A version of somebody else, cached from an organization.
    Future<void> keepTheirs(String id) async {
      await keep(id);
      await (db.update(db.songs)..where((t) => t.id.equals(id))).write(
        const SongsCompanion(ownerId: Value('them')),
      );
    }

    /// The spinner of the Import button never settles under the question.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<String> importText(
      WidgetTester tester,
      String text, {
      Locale locale = const Locale('en'),
      ThemeData? theme,
      Size size = const Size(800, 1200),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            songRepositoryProvider.overrideWithValue(songs),
            currentAccountIdProvider.overrideWithValue('me'),
          ],
          child: MaterialApp(
            locale: locale,
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => SongImportModal.show(
                    context,
                    initialTab: SongImportTab.text,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('song_import_text_field')),
        text,
      );
      await tester.pumpAndSettle();
      await tapImport(tester);
      return text;
    }

    String pasted(WidgetTester tester) => tester
        .widget<TextField>(
          find.byKey(const ValueKey('song_import_text_field')),
        )
        .controller!
        .text;

    String backup(List<Song> list) =>
        SongImportExportService.exportRepertoireToJson(list);

    Future<void> answer(WidgetTester tester, String button) async {
      // The window behind has a Cancel of its own.
      await tester.tap(
        find.descendant(
          of: find.byType(ImportConflictDialog),
          matching: find.text(button),
        ),
      );
      await settle(tester);
    }

    /// Ten songs in the file, the first three stored.
    Future<String> tenWithThree() async {
      for (final id in ['s0', 's1', 's2']) {
        await keep(id);
      }
      return backup([for (var i = 0; i < 10; i++) song('s$i', key: 'D')]);
    }

    testWidgets('asks once, and Cancel changes nothing', (tester) async {
      final file = await tenWithThree();
      final before = await rows();

      await importText(tester, file);
      expect(find.text('3 songs already exist'), findsOneWidget);
      expect(find.byType(ImportConflictDialog), findsOneWidget);
      expect(await rows(), before);
      await answer(tester, 'Cancel');

      expect(find.byType(ImportConflictDialog), findsNothing);
      expect(await rows(), before);
      expect(pasted(tester), file);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('Import only the new ones leaves mine alone', (tester) async {
      final file = await tenWithThree();
      final before = await rows();

      await importText(tester, file);
      await answer(tester, 'Import only the new ones (7)');
      await tester.pumpAndSettle();

      final after = await rows();
      expect(after, hasLength(10));
      expect(after.take(3), before);
      expect(
        find.text('Successfully imported 7 songs to repertoire'),
        findsOneWidget,
      );
      expect(find.byType(SongImportModal), findsNothing);
    });

    testWidgets('Replace replaces those listed and adds the new ones', (
      tester,
    ) async {
      final file = await tenWithThree();

      await importText(tester, file);
      await answer(tester, 'Replace');
      await tester.pumpAndSettle();

      final after = await rows();
      expect(after, hasLength(10));
      expect([for (final r in after) r.key], List.filled(10, 'D'));
      expect(find.byType(ImportConflictDialog), findsNothing);
      expect(
        find.text('Successfully imported 10 songs to repertoire'),
        findsOneWidget,
      );
    });

    testWidgets('the same song twice counts once, the last copy', (
      tester,
    ) async {
      await keep('a');

      await importText(
        tester,
        backup([song('a', key: 'D'), song('a', key: 'E')]),
      );
      expect(find.text('1 song already exists'), findsOneWidget);
      await answer(tester, 'Replace');
      await tester.pumpAndSettle();

      expect((await rows()).single.key, 'E');
      expect(songs.saves.where((s) => s.key != 'C'), hasLength(1));
    });

    testWidgets('new songs beside songs of others: no question', (
      tester,
    ) async {
      await keepTheirs('theirs');
      final before = (await rows()).single;

      await importText(
        tester,
        backup([song('theirs', key: 'D'), song('new')]),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ImportConflictDialog), findsNothing);
      final after = await rows();
      expect([for (final r in after) r.id], ['new', 'theirs']);
      expect(after.last, before);
      expect(
        find.text(
          'Successfully imported "Title new" to repertoire. '
          '1 song belongs to someone else and was skipped.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('songs of others are listed apart in the question', (
      tester,
    ) async {
      await keep('mine');
      await keepTheirs('theirs');
      final theirs = (await rows()).last;

      await importText(
        tester,
        backup([song('mine', key: 'D'), song('theirs', key: 'D')]),
      );
      expect(find.text('1 song already exists'), findsOneWidget);
      expect(
        find.text("Belongs to someone else, won't be changed"),
        findsOneWidget,
      );
      await answer(tester, 'Replace');
      await tester.pumpAndSettle();

      expect((await rows()).last, theirs);
      expect((await rows()).first.key, 'D');
    });

    for (final dark in [false, true]) {
      for (final locale in ['en', 'es']) {
        testWidgets('only songs of others: says why and writes nothing, '
            '$locale ${dark ? 'dark' : 'light'} at 320 pt', (tester) async {
          await keepTheirs('theirs');
          final before = await rows();
          final file = backup([song('theirs', key: 'D')]);

          await importText(
            tester,
            file,
            locale: Locale(locale),
            theme: dark ? AppTheme.dark : AppTheme.light,
            size: const Size(320, 1150),
            textScale: 1.6,
          );

          expect(find.byType(ImportConflictDialog), findsNothing);
          expect(
            find.text(
              locale == 'en'
                  ? 'Nothing was imported: the song belongs to someone else.'
                  : 'No se importó nada: la canción es de otra persona.',
            ),
            findsOneWidget,
          );
          // In sight, not somewhere below the pasted text.
          expect(
            find.byIcon(Icons.error_outline).hitTestable(),
            findsOneWidget,
          );
          expect(await rows(), before);
          expect(
            tester
                .widget<TextField>(
                  find.byType(TextField, skipOffstage: false),
                )
                .controller!
                .text,
            file,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('a change of only the chords while asking asks again', (
      tester,
    ) async {
      await keep('a');
      await keep('other');

      await importText(tester, backup([song('a', key: 'D')]));
      // Same date to the second: what was shown looks the same.
      await (db.update(db.songs)..where((t) => t.id.equals('a'))).write(
        const SongsCompanion(sectionsJson: Value('[]'), notes: Value('synced')),
      );
      final synced = await rows();
      await answer(tester, 'Replace');

      expect(find.byType(ImportConflictDialog), findsOneWidget);
      expect(await rows(), synced);

      // An unrelated song changing is no reason to ask a third time.
      await (db.update(db.songs)..where((t) => t.id.equals('other'))).write(
        const SongsCompanion(notes: Value('synced')),
      );
      await answer(tester, 'Replace');
      await tester.pumpAndSettle();

      expect(find.byType(ImportConflictDialog), findsNothing);
      expect((await rows()).first.key, 'D');
    });

    testWidgets('a song that cannot be read stops the import', (tester) async {
      await keep('a');
      final before = await rows();
      songs.unreadable = 'a';
      final file = backup([song('new'), song('a', key: 'D')]);

      await importText(tester, file);
      await tester.pumpAndSettle();

      expect(find.byType(ImportConflictDialog), findsNothing);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(await rows(), before);
      expect(pasted(tester), file);
    });

    testWidgets('a window closed while asking writes nothing', (tester) async {
      await keep('a');
      final before = await rows();

      await importText(tester, backup([song('a', key: 'D'), song('new')]));
      final sheet = tester.element(find.byType(SongImportModal));
      Navigator.of(sheet).removeRoute(ModalRoute.of(sheet)!);
      await settle(tester);
      await answer(tester, 'Replace');

      expect(await rows(), before);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a window swiped away while reading writes nothing', (
      tester,
    ) async {
      await keep('other');
      final before = await rows();
      final gate = songs.readGate = Completer<void>();

      await importText(tester, backup([song('new')]));
      // Popped, and still mounted while it animates out.
      Navigator.of(tester.element(find.byType(SongImportModal))).pop();
      gate.complete();
      await tester.pumpAndSettle();

      expect(await rows(), before);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a song found under a new id is replaced there', (
      tester,
    ) async {
      await keep('uuid');
      songs.renamed = {'song_1': 'uuid'};

      await importText(tester, backup([song('song_1', key: 'D')]));
      expect(find.text('1 song already exists'), findsOneWidget);
      await answer(tester, 'Replace');
      await tester.pumpAndSettle();

      expect([for (final r in await rows()) (r.id, r.key)], [('uuid', 'D')]);
    });

    testWidgets('after a partial Replace the rest is asked about again', (
      tester,
    ) async {
      await keep('a');
      await keep('b');
      await keepTheirs('c');
      songs.refused = 'a';
      final file = jsonEncode([
        {'id': 'a', 'title': 'Title a', 'key': 'D'},
        song('b', key: 'D').toJson(),
        song('c', key: 'D').toJson(),
      ]);

      await importText(tester, file);
      await answer(tester, 'Replace');

      expect(find.textContaining('Saved 1 of 2 songs.'), findsOneWidget);
      expect(
        find.textContaining('1 song belongs to someone else'),
        findsOneWidget,
      );
      final left = jsonDecode(pasted(tester)) as List;
      expect([for (final s in left) (s as Map)['id']], ['a']);
      expect((left.single as Map).containsKey('updatedAt'), isFalse);

      songs.refused = null;
      final before = await rows();
      await tapImport(tester);
      expect(find.text('1 song already exists'), findsOneWidget);
      expect(find.text('In the file: no date'), findsOneWidget);
      await answer(tester, 'Cancel');
      expect(await rows(), before);
    });
  });
}

Future<void> tapImport(WidgetTester tester) async {
  await tester.tap(find.textContaining(RegExp('^(Import|Importar) .*(Song|Canción)')));
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Stored songs that can refuse a save, fail a read or have moved to a new id.
class _Songs extends DriftSongRepository {
  _Songs(super.db, {super.session});

  final saves = <Song>[];
  String? refused;
  String? unreadable;
  Map<String, String> renamed = {};

  /// When set, reads wait for it.
  Completer<void>? readGate;

  @override
  Future<Either<Failure, Song>> getSongById(String id) async {
    await readGate?.future;
    if (id == unreadable) {
      return const Left(CacheFailure(message: 'disk gone'));
    }
    return super.getSongById(renamed[id] ?? id);
  }

  @override
  Future<Either<Failure, Song>> saveSong(Song song) async {
    saves.add(song);
    if (song.id == refused) return Left(BackendErrorCode.notOwner.failure());
    return super.saveSong(song);
  }
}
