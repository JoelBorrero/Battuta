import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/presentation/pages/repertoire_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

/// Every song has notes, or none has.
class _Notes extends Fake implements ScoreRepository {
  _Notes(this.hasNotes);

  final bool hasNotes;

  @override
  Future<Either<Failure, SongNotes>> getNotes(String songId) async => Right(
    SongNotes(
      stored: hasNotes
          ? const StoredNotes(
              score: Score(id: 'n', title: 'Notes'),
              revision: (editedAtMs: 1, sectionsJson: '[]'),
            )
          : null,
    ),
  );
}

void main() {
  late InMemorySongRepository repository;

  final sampleSongs = [
    Song(
      id: 'song-1',
      title: 'Amazing Grace',
      artist: 'John Newton',
      key: 'G',
      tempo: 72,
      timeSignature: (3, 4),
      tags: const ['Hymn'],
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    ),
  ];

  setUp(() {
    repository = InMemorySongRepository(initialSongs: sampleSongs);
  });

  Widget buildSubject() {
    return ProviderScope(
      overrides: [songRepositoryProvider.overrideWithValue(repository)],
      child: const MaterialApp(home: RepertoirePage()),
    );
  }

  group('RepertoirePage', () {
    testWidgets('renders repertoire header, search icon, and song list', (
      tester,
    ) async {
      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(find.text('Repertoire'), findsOneWidget);
      expect(find.byIcon(Icons.search), findsOneWidget);
      expect(find.text('Amazing Grace'), findsOneWidget);
      expect(find.text('John Newton · 72 BPM · 3/4'), findsOneWidget);
      expect(find.widgetWithText(StageKeyPill, 'G'), findsOneWidget);
      expect(find.text('Search title, artist or tag'), findsOneWidget);
      expect(find.byIcon(Icons.add), findsOneWidget);
    });

    testWidgets('renders empty state when no songs are present', (
      tester,
    ) async {
      repository = InMemorySongRepository(initialSongs: []);

      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      expect(find.text('Your repertoire is empty'), findsOneWidget);
      expect(
        find.text('Tap the + button to add your first song'),
        findsOneWidget,
      );
    });

    testWidgets('search button opens search, filters songs, and clears back', (
      tester,
    ) async {
      await tester.pumpWidget(buildSubject());
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();

      expect(find.text('Type to search songs…'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Grace');
      await tester.pumpAndSettle();

      expect(find.text('Amazing Grace'), findsOneWidget);

      // Tap clear
      await tester.tap(find.byIcon(Icons.clear));
      await tester.pumpAndSettle();

      expect(find.text('Type to search songs…'), findsOneWidget);

      // Tap back to return to main page
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();

      expect(find.text('Repertoire'), findsOneWidget);
      expect(find.text('Amazing Grace'), findsOneWidget);
    });

    testWidgets(
      'renders song creation FAB for admin user and opens add options sheet',
      (tester) async {
        await tester.pumpWidget(buildSubject());
        await tester.pumpAndSettle();

        expect(find.byType(FloatingActionButton), findsOneWidget);
        // The add button is icon only; its tooltip names it.
        expect(find.byTooltip('Add song'), findsOneWidget);

        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        expect(find.text('Add Song to Repertoire'), findsOneWidget);
        expect(find.text('Import by Web URL'), findsOneWidget);
        expect(find.text('Scan with Gemini AI (OMR)'), findsOneWidget);
        expect(find.text('Write in Song Editor'), findsOneWidget);
        expect(find.text('Paste Text / Backup'), findsOneWidget);
      },
    );

    testWidgets(
      'a plain member still adds songs to their own library (ownership, not '
      'the organization role, decides)',
      (tester) async {
        repository = InMemorySongRepository(initialSongs: []);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              songRepositoryProvider.overrideWithValue(repository),
              isCurrentUserAdminProvider.overrideWithValue(false),
            ],
            child: const MaterialApp(home: RepertoirePage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(FloatingActionButton), findsOneWidget);
        expect(
          find.text('Tap the + button to add your first song'),
          findsOneWidget,
        );
      },
    );
  });

  group('layout', () {
    for (final size in [
      const Size(320, 700),
      const Size(375, 700),
      const Size(1180, 820),
    ]) {
      testWidgets('has no overflow at ${size.width.toInt()} x '
          '${size.height.toInt()}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        repository = InMemorySongRepository(
          initialSongs: [
            for (var i = 0; i < 12; i++)
              sampleSongs.first.copyWith(
                id: 'song-$i',
                title: 'A very long song title that has to be ellipsized $i',
                artist: 'An artist with a really rather long name number $i',
                tags: const ['Hymn', 'Classic', 'Communion', 'Slow'],
              ),
          ],
        );

        await tester.pumpWidget(buildSubject());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.textContaining('Setlists ('));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  void mockClipboard(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  }

  Future<void> openMoreMenu(
    WidgetTester tester,
    String locale, {
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          songRepositoryProvider.overrideWithValue(repository),
          ...overrides,
        ],
        child: MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const RepertoirePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
  }

  group('the more menu', () {
    testWidgets('is in Spanish, and so is the empty export message', (
      tester,
    ) async {
      repository = InMemorySongRepository(initialSongs: []);
      await openMoreMenu(tester, 'es');

      expect(find.byTooltip('Más opciones'), findsOneWidget);
      expect(find.text('Importar canción / partitura'), findsOneWidget);
      await tester.tap(find.text('Exportar repertorio (copia JSON)'));
      await tester.pumpAndSettle();
      expect(find.text('No hay canciones para exportar'), findsOneWidget);
    });

    for (final (locale, entry, message) in [
      ('es', 'Exportar repertorio (copia JSON)', 'Se copió 1 canción (JSON)'),
      (
        'en',
        'Export Repertoire (JSON Backup)',
        'Exported 1 song to clipboard (JSON)',
      ),
    ]) {
      testWidgets('exporting one song says so ($locale)', (tester) async {
        mockClipboard(tester);
        await openMoreMenu(tester, locale);
        await tester.tap(find.text(entry));
        await tester.pumpAndSettle();

        expect(find.text(message), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    for (final (hasNotes, message) in [
      (false, 'Exported 1 song to clipboard (JSON)'),
      (true, 'Exported 1 song to clipboard (JSON). Notes are not included'),
    ]) {
      testWidgets('the JSON backup of songs ${hasNotes ? 'with' : 'without'} '
          'notes says what it leaves out', (tester) async {
        mockClipboard(tester);
        await openMoreMenu(
          tester,
          'en',
          overrides: [
            scoreRepositoryProvider.overrideWithValue(_Notes(hasNotes)),
          ],
        );
        await tester.tap(find.text('Export Repertoire (JSON Backup)'));
        await tester.pumpAndSettle();

        expect(find.text(message), findsOneWidget);
      });
    }
  });
}
