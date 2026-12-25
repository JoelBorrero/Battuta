import 'dart:async';
import 'dart:convert';

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/services/device_preferences_storage.dart';
import 'package:battuta/features/audio/presentation/widgets/practice_player_bar.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_quality.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/services/song_transposer.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_editor_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/widgets/chord_lyrics_view.dart';
import 'package:battuta/features/repertoire/presentation/widgets/karaoke_chord_alignment_modal.dart';
import 'package:battuta/features/repertoire/presentation/widgets/transpose_stepper_card.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

import '../../../../support/memory_storage.dart';
import '../../../../support/open_song_harness.dart';

/// Saves a setlist only after a delay, like a slow disk or network.
class _SlowSetlistRepository extends InMemorySetlistRepository {
  _SlowSetlistRepository({super.initialSetlists});

  @override
  Future<Either<Failure, Setlist>> saveSetlist(Setlist setlist) async {
    await Future<void>.delayed(const Duration(seconds: 1));
    return super.saveSetlist(setlist);
  }
}

void main() {
  late InMemorySongRepository repository;

  final sampleSong = Song(
    id: 'song-detail-1',
    title: 'Fly Me to the Moon',
    artist: 'Bart Howard',
    key: 'C',
    tempo: 120,
    timeSignature: (4, 4),
    tags: const ['jazz', 'classic'],
    notes: 'Acoustic bossa style',
    sections: const [
      SongSection(
        id: 'sec-intro',
        name: 'Intro',
        repeatCount: 1,
        orderIndex: 0,
        chords: [
          ChordCell(root: 'A', quality: ChordQuality.minor7, beats: 4),
          ChordCell(root: 'D', quality: ChordQuality.minor7, beats: 4),
        ],
        lyrics: 'Fly me to the moon and let me play among the stars...',
      ),
    ],
    createdAt: DateTime.now(),
    updatedAt: DateTime.now(),
  );

  setUp(() {
    repository = InMemorySongRepository(initialSongs: [sampleSong]);
  });

  Widget buildSubject({
    required String songId,
    List<Override> extraOverrides = const [],
  }) {
    return ProviderScope(
      overrides: [
        songRepositoryProvider.overrideWithValue(repository),
        ...extraOverrides,
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SongDetailPage(songId: songId),
      ),
    );
  }

  group('SongDetailPage', () {
    testWidgets('the song menu and its messages are in Spanish', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [songRepositoryProvider.overrideWithValue(repository)],
          child: const MaterialApp(
            locale: Locale('es'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SongDetailPage(songId: 'song-detail-1'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> open() async {
        await tester.tap(find.byKey(const ValueKey('song_menu')));
        await tester.pumpAndSettle();
      }

      await open();
      for (final entry in [
        'Copiar texto / ChordPro',
        'Copiar JSON',
        'Exportar Partitura PDF',
        'Exportar Archivo MIDI',
      ]) {
        expect(find.text(entry), findsOneWidget);
      }
      await tester.tap(find.text('Copiar texto / ChordPro'));
      await tester.pumpAndSettle();
      expect(find.text('Canción copiada (ChordPro)'), findsOneWidget);

      ScaffoldMessenger.of(
        tester.element(find.byKey(const ValueKey('song_menu'))),
      ).removeCurrentSnackBar();
      await open();
      await tester.tap(find.text('Copiar JSON'));
      await tester.pumpAndSettle();
      expect(find.text('JSON de la canción copiado'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders full metadata, badges, and chord chart', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();

      expect(find.text('Fly Me to the Moon'), findsWidgets);
      expect(find.text('Bart Howard · Original: C (120 BPM)'), findsOneWidget);
      expect(find.text('Song'), findsOneWidget);
      expect(find.text('C'), findsWidgets);
      expect(find.text('120'), findsOneWidget);
      expect(find.text('4/4'), findsOneWidget);
      expect(find.text('jazz'), findsOneWidget);
      expect(find.text('Acoustic bossa style'), findsOneWidget);
      expect(find.text('Intro'), findsOneWidget);
      expect(find.text('Fly'), findsOneWidget);

      // Switching to Lyrics Only view mode displays lyrics without chords
      await tester.tap(find.text('Lyrics Only'));
      await tester.pumpAndSettle();
      expect(
        find.text('Fly me to the moon and let me play among the stars...'),
        findsOneWidget,
      );

      // Switching to Chords Only view mode displays chord cells and hides lyrics
      await tester.tap(find.text('Chords Only'));
      await tester.pumpAndSettle();
      expect(find.text('Am7'), findsOneWidget);
      expect(find.text('Dm7'), findsOneWidget);
      expect(find.text('4 beats'), findsNWidgets(2));
      expect(
        find.text('Fly me to the moon and let me play among the stars...'),
        findsNothing,
      );

      // Switching to Both view mode restores both chords and lyrics
      await tester.tap(find.text('Both'));
      await tester.pumpAndSettle();
      expect(find.text('Fly'), findsOneWidget);
    });

    testWidgets('stepper previews the transposition without saving', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();

      expect(find.text('0'), findsOneWidget);
      await tester.tap(find.byTooltip('Up 1 semitone'));
      await tester.pump();
      await tester.tap(find.byTooltip('Up 1 semitone'));
      await tester.pumpAndSettle();

      expect(find.text('+2'), findsOneWidget);
      // The key tile shows D; the original line still shows C.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('stat_key')),
          matching: find.text('D'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Original: C'), findsOneWidget);
      // Chart is transposed: Am7 -> Bm7.
      await tester.tap(find.text('Chords Only'));
      await tester.pumpAndSettle();
      expect(find.text('Bm7'), findsOneWidget);

      // Nothing was written.
      final stored = (await repository.getSongById('song-detail-1'))
          .fold<Song?>((_) => null, (s) => s);
      expect(stored?.key, 'C');

      // Tapping the value resets; down goes negative.
      await tester.tap(find.byKey(const ValueKey('transpose_value')));
      await tester.pumpAndSettle();
      expect(find.text('0'), findsOneWidget);
      await tester.tap(find.byTooltip('Down 1 semitone'));
      await tester.pumpAndSettle();
      expect(find.text('-1'), findsOneWidget);
    });

    for (final flats in [false, true]) {
      testWidgets('transposing C up 1 spells ${flats ? 'Db' : 'C#'} '
          'with prefer flats ${flats ? 'on' : 'off'}', (tester) async {
        tester.view.physicalSize = const Size(1024, 2048);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          buildSubject(
            songId: 'song-detail-1',
            extraOverrides: [
              devicePreferencesStorageProvider.overrideWithValue(
                MemoryStorage({'battuta_prefer_flats': flats.toString()}),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Up 1 semitone'));
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('stat_key')),
            matching: find.text(flats ? 'Db' : 'C#'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Chords Only'));
        await tester.pumpAndSettle();
        expect(find.text(flats ? 'Bbm7' : 'A#m7'), findsOneWidget);
      });
    }

    testWidgets('the saved chart text size scales the chart', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      Future<double> lyricWidth(String scale) async {
        await tester.pumpWidget(
          buildSubject(
            songId: 'song-detail-1',
            extraOverrides: [
              devicePreferencesStorageProvider.overrideWithValue(
                MemoryStorage({'battuta_chart_text_scale': scale}),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        return tester.getSize(find.text('Fly')).width;
      }

      final base = await lyricWidth('1.0');
      final big = await lyricWidth('1.5');
      expect(big, closeTo(base * 1.5, 1.0));
    });

    test('stepper wraps past 11 semitones', () {
      expect(TransposeStepperCard.step(11, 1), 0);
      expect(TransposeStepperCard.step(-11, -1), 0);
      expect(TransposeStepperCard.step(5, 1), 6);
      expect(TransposeStepperCard.signed(3), '+3');
      expect(TransposeStepperCard.signed(-3), '-3');
      expect(TransposeStepperCard.signed(0), '0');
    });

    testWidgets('menu "Transpose & save" persists the previewed key', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      // Nothing to save yet.
      final disabled = tester.widget<PopupMenuItem<String>>(
        find.widgetWithText(PopupMenuItem<String>, 'Transpose & save'),
      );
      expect(disabled.enabled, isFalse);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Up 1 semitone'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transpose & save'));
      await tester.pumpAndSettle();

      final stored = (await repository.getSongById('song-detail-1'))
          .fold<Song?>((_) => null, (s) => s);
      expect(stored?.key, isNot('C'));
      // The preview resets once the key is stored.
      expect(find.text('0'), findsOneWidget);
    });

    testWidgets('menu holds notation, exports and delete', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('song_edit')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      for (final label in [
        'Transpose & save',
        'Notation Editor',
        'Copy Plain Text / ChordPro',
        'Copy JSON',
        'Export PDF Lead Sheet',
        'Export MIDI File',
        'Delete Song',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('add to setlist sheet lists setlists and adds the song', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final now = DateTime.now();
      final setlistRepository = InMemorySetlistRepository(
        initialSetlists: [
          Setlist(
            id: 'sl-1',
            title: 'Sunday',
            items: const [],
            createdAt: now,
            updatedAt: now,
          ),
          Setlist(
            id: 'sl-2',
            title: 'Christmas',
            items: const [
              SetlistItem(id: 'i1', songId: 'song-detail-1', orderIndex: 0),
            ],
            createdAt: now,
            updatedAt: now,
          ),
        ],
      );
      await tester.pumpWidget(
        buildSubject(
          songId: 'song-detail-1',
          extraOverrides: [
            setlistRepositoryProvider.overrideWithValue(setlistRepository),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('add_to_setlist')));
      await tester.pumpAndSettle();
      expect(find.text('Sunday'), findsOneWidget);
      expect(find.text('Christmas'), findsOneWidget);
      expect(find.text('Already added'), findsOneWidget);

      // The setlist that holds the song is inert.
      await tester.tap(
        find.byKey(const ValueKey('add_to_setlist_sl-2')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.text('Sunday'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('add_to_setlist_sl-1')));
      await tester.pumpAndSettle();
      expect(find.text('Added to Sunday'), findsOneWidget);

      final saved = (await setlistRepository.getSetlistById('sl-1'))
          .fold<Setlist?>((_) => null, (s) => s);
      expect(saved?.items.map((i) => i.songId), ['song-detail-1']);
    });

    testWidgets('add to setlist sheet shows an empty state', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add_to_setlist')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('add_to_setlist_empty')),
        findsOneWidget,
      );
    });

    testWidgets('Add to setlist is the one filled action beside Go live', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('song_go_live')), findsOneWidget);
      expect(find.text('Go live'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(StageActionBar),
          matching: find.byType(FilledButton),
        ),
        findsOneWidget,
      );
      // The two actions share the 400 pt bar minus gutters and the gap.
      final goLive = tester.getSize(find.byKey(const ValueKey('song_go_live')));
      final add = tester.getSize(find.byKey(const ValueKey('add_to_setlist')));
      expect(goLive.width, add.width);
      expect(goLive.width * 2 + BattutaSpace.sm, 400 - 2 * BattutaSpace.lg);
    });

    testWidgets('practice audio card lines up with the other cards', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();
      final stepper = tester.getRect(find.byType(TransposeStepperCard));
      final audio = tester.getRect(
        find.descendant(
          of: find.byType(PracticePlayerBar),
          matching: find.byType(Card),
        ),
      );
      expect(audio.left, stepper.left);
      expect(audio.right, stepper.right);
    });

    testWidgets(
      'alignment cannot be saved while a transposition is previewed',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 2048);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
        await tester.pumpAndSettle();
        Object? onUpdated() => tester
            .widget<ChordLyricsView>(find.byType(ChordLyricsView))
            .onSaveAlignment;
        expect(onUpdated(), isNotNull);

        await tester.tap(find.byTooltip('Up 1 semitone'));
        await tester.pumpAndSettle();
        expect(onUpdated(), isNull);
        expect(find.text('+1'), findsOneWidget);

        // Back to the stored key: editing is possible again.
        await tester.tap(find.byKey(const ValueKey('transpose_value')));
        await tester.pumpAndSettle();
        expect(onUpdated(), isNotNull);
        final stored = (await repository.getSongById('song-detail-1'))
            .fold<Song?>((_) => null, (s) => s);
        expect(stored?.key, 'C');
      },
    );

    testWidgets('a slow save does not end in an error snackbar', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final now = DateTime.now();
      final slow = _SlowSetlistRepository(
        initialSetlists: [
          Setlist(
            id: 'sl-1',
            title: 'Sunday',
            items: const [],
            createdAt: now,
            updatedAt: now,
          ),
        ],
      );
      await tester.pumpWidget(
        buildSubject(
          songId: 'song-detail-1',
          extraOverrides: [setlistRepositoryProvider.overrideWithValue(slow)],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add_to_setlist')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add_to_setlist_sl-1')));
      // The sheet is gone long before the save ends.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('add_to_setlist_sl-1')), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Added to Sunday'), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    for (final width in [320.0, 1180.0]) {
      testWidgets('lays out without overflow at ${width.toInt()} pt', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Up 1 semitone'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        for (final key in [
          'transpose_down',
          'transpose_up',
          'transpose_value',
        ]) {
          final size = tester.getSize(find.byKey(ValueKey(key)));
          expect(size.height, greaterThanOrEqualTo(44), reason: key);
        }
        expect(
          tester.getSize(find.byKey(const ValueKey('add_to_setlist'))).height,
          greaterThanOrEqualTo(44),
        );
      });
    }

    testWidgets('deletes song with confirmation dialog', (tester) async {
      tester.view.physicalSize = const Size(1024, 2048);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
      await tester.pumpAndSettle();

      // Open the menu and pick Delete Song
      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Song'));
      await tester.pumpAndSettle();

      expect(find.text('Delete Song?'), findsOneWidget);

      // Tap confirm Delete
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      final songRes = await repository.getSongById('song-detail-1');
      final found = songRes.fold<Song?>((_) => null, (s) => s);
      expect(found, isNull);
    });

    testWidgets(
      'switches to Musical Staff mode on narrow 360px screen without layout overflow',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
        await tester.pumpAndSettle();

        // Switch to Musical Staff
        final staffFinder = find.text('Musical Staff');
        await tester.scrollUntilVisible(
          staffFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(staffFinder);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Interactive Notation View'), findsOneWidget);
        expect(find.text('Edit in Notation Editor'), findsOneWidget);
      },
    );
  });

  testWidgets('Copy JSON with a preview on gives the stored song', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1024, 2048);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(buildSubject(songId: 'song-detail-1'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('Up 1 semitone'));
      await tester.pumpAndSettle();
    }
    expect(find.text('+2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('song_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy JSON'));
    await tester.pumpAndSettle();

    final json = jsonDecode(copied!) as Map<String, dynamic>;
    expect(json['id'], 'song-detail-1');
    expect(json['key'], 'C');
    final chords = ((json['sections'] as List).single as Map)['chords'] as List;
    expect([for (final c in chords) (c as Map)['root']], ['A', 'D']);
  });

  _changedWhileOpen();
}

/// Transpose & save and the alignment sheet over a song that a sync changed
/// while the page was open. The list on screen is the old one, as after a sync
/// that ended with an error.
void _changedWhileOpen() {
  late OpenSongHarness h;

  Future<void> openDetail(WidgetTester tester, [Song? song]) async {
    await h.store(song ?? openSong());
    await h.open(tester, '/repertoire/s1');
  }

  group('Transpose & save over a song that changed', () {
    setUp(() => h = OpenSongHarness());

    Future<void> transposeAndSave(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transpose & save'));
      await tester.pump();
    }

    Future<void> openUp1(WidgetTester tester) async {
      await openDetail(tester);
      await tester.tap(find.byTooltip('Up 1 semitone'));
      await tester.pumpAndSettle();
    }

    List<String> roots(Song s) => [
      for (final c in s.sections.single.chords) c.root,
    ];

    testWidgets('newer lyrics only: no question, the stored song is '
        'transposed', (tester) async {
      await openUp1(tester);
      await h.arrive(
        (s) => s.copyWith(
          tempo: 100,
          sections: [s.sections.single.copyWith(lyrics: 'NEW words')],
        ),
      );

      await transposeAndSave(tester);
      await tester.pumpAndSettle();

      expect(find.text(songChangedQuestion), findsNothing);
      final stored = await h.stored();
      expect(stored.sections.single.lyrics, 'NEW words');
      expect(stored.tempo, 100);
      expect(roots(stored), ['Db', 'Ab']);
      // The preview resets once the key is stored.
      expect(find.text('0'), findsOneWidget);
    });

    testWidgets('newer chords: asks; Cancel writes nothing and shows the '
        'stored song', (tester) async {
      await openUp1(tester);
      late SongEntry arrived;

      await h.changeDuring(tester, () => transposeAndSave(tester), () async {
        await h.arrive(newerChart);
        arrived = await h.row();
      });
      await until(tester, find.text(songChangedQuestion));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(await h.row(), arrived);
      // The chart changed under the preview, so the preview is dropped.
      expect(find.text('0'), findsOneWidget);
      expect(find.text('words'), findsOneWidget);
      expect(find.text('NEW'), findsOneWidget);
    });

    testWidgets('Replace with mine saves the chart on screen', (tester) async {
      await openUp1(tester);

      await h.changeDuring(
        tester,
        () => transposeAndSave(tester),
        () => h.arrive(newerChart),
      );
      await until(tester, find.text(songChangedQuestion));
      await tester.tap(find.text(replaceWithMine));
      await tester.pumpAndSettle();

      final stored = await h.stored();
      expect(roots(stored), ['Db', 'Ab']);
      expect(stored.sections.single.lyrics, 'old words');
    });

    testWidgets('a second change while the question is open asks again', (
      tester,
    ) async {
      await openUp1(tester);
      await h.changeDuring(
        tester,
        () => transposeAndSave(tester),
        () => h.arrive(newerChart),
      );
      await until(tester, find.text(songChangedQuestion));

      await h.arrive((s) => s.copyWith(tempo: 100));
      final arrived = await h.row();
      await replaceAndBeAskedAgain(tester);
      expect(await h.row(), arrived);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(await h.row(), arrived);
    });

    testWidgets('a song deleted elsewhere is saved again', (tester) async {
      await openUp1(tester);

      await h.changeDuring(
        tester,
        () => transposeAndSave(tester),
        () => (h.db.delete(h.db.songs)..where((t) => t.id.equals('s1'))).go(),
      );
      await tester.pumpAndSettle();

      expect(find.text(songChangedQuestion), findsNothing);
      expect(roots(await h.stored()), ['Db', 'Ab']);
    });
  });

  group('an open page follows the stored song', () {
    setUp(() => h = OpenSongHarness());

    const resetNotice = 'The song changed, so the transposition is back to 0.';

    Future<void> openUp2(WidgetTester tester) async {
      await openDetail(tester);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('Up 1 semitone'));
        await tester.pumpAndSettle();
      }
      expect(find.text('+2'), findsOneWidget);
    }

    testWidgets('a key that changes under a preview puts it back to 0, says so '
        'and writes nothing', (tester) async {
      await openUp2(tester);

      await h.arrive((s) => s.copyWith(key: 'D'));
      final arrived = await h.row();
      await tester.pumpAndSettle();

      expect(find.text('0'), findsOneWidget);
      expect(find.text(resetNotice), findsOneWidget);
      expect(find.text('D'), findsWidgets);
      expect(await h.row(), arrived);
    });

    testWidgets('a song deleted and back with another chart too', (
      tester,
    ) async {
      await openUp2(tester);
      final song = await h.stored();

      await (h.db.delete(h.db.songs)..where((t) => t.id.equals('s1'))).go();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('version_unavailable')), findsOneWidget);
      await h.sync(song.copyWith(key: 'D'));
      await tester.pumpAndSettle();

      expect(find.text('0'), findsOneWidget);
      expect(find.text(resetNotice), findsOneWidget);
    });

    testWidgets('a new title keeps the preview', (tester) async {
      await openUp2(tester);

      await h.arrive((s) => s.copyWith(title: 'Renamed'));
      await tester.pumpAndSettle();

      expect(find.text('Renamed'), findsWidgets);
      expect(find.text('+2'), findsOneWidget);
      expect(find.text(resetNotice), findsNothing);
    });

    testWidgets('the user\'s own Transpose & save says nothing', (
      tester,
    ) async {
      await openUp2(tester);
      // The stored song reaches the page before the save has answered.
      final held = h.songs.savedGate = Completer<void>();

      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transpose & save'));
      await until(tester, find.text('0'));
      expect((await h.stored()).key, 'A');
      held.complete();
      await tester.pumpAndSettle();

      expect(find.text(resetNotice), findsNothing);
    });

    Future<void> transposeAndSave(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transpose & save'));
      await tester.pumpAndSettle();
    }

    Future<void> up(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Up 1 semitone'));
      await tester.pumpAndSettle();
    }

    testWidgets('a save that answers before the stored song arrives shows the '
        'new key, and keeps a new preview', (tester) async {
      await openUp2(tester);
      h.songs.holdRows = true;

      await transposeAndSave(tester);
      expect((await h.stored()).key, 'A');
      expect(find.textContaining('Original: A'), findsOneWidget);
      await up(tester);
      h.songs.releaseRows();
      await tester.pumpAndSettle();

      expect(find.text('+1'), findsOneWidget);
      expect(find.text(resetNotice), findsNothing);
    });

    testWidgets('another change that arrives instead of the saved song is '
        'shown and said', (tester) async {
      await openUp2(tester);
      h.songs.holdRows = true;

      await transposeAndSave(tester);
      await up(tester);
      await h.arrive((s) => s.copyWith(key: 'F'));
      await tester.pumpAndSettle();
      h.songs.releaseRows();
      await tester.pumpAndSettle();

      expect(find.textContaining('Original: F'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
      expect(find.text(resetNotice), findsOneWidget);
    });

    testWidgets('a change that arrived before the save answered is not '
        'covered by the saved song', (tester) async {
      await openUp2(tester);
      final held = h.songs.savedGate = Completer<void>();
      await transposeAndSave(tester);
      expect((await h.stored()).key, 'A');

      await h.arrive((s) => s.copyWith(key: 'F'));
      await tester.pumpAndSettle();
      held.complete();
      await tester.pumpAndSettle();

      expect(find.textContaining('Original: F'), findsOneWidget);
    });

    testWidgets('the old chart back after the saved one, before the save '
        'answered, is what shows', (tester) async {
      await openUp2(tester);
      final original = await h.stored();
      final held = h.songs.savedGate = Completer<void>();
      await transposeAndSave(tester);
      expect((await h.stored()).key, 'A');

      await h.sync(original);
      await tester.pumpAndSettle();
      held.complete();
      await tester.pumpAndSettle();

      expect((await h.stored()).key, 'G');
      expect(find.textContaining('Original: G'), findsOneWidget);
    });

    testWidgets('after a refused save, the same chart from another device is '
        'not taken for the user\'s own', (tester) async {
      await openDetail(tester);
      await up(tester);
      final original = await h.stored();
      final mine = SongTransposer.transposeSong(original, 1);
      h.songs.holdRows = true;
      // Newer chords land between what the save read and its write.
      h.songs.beforeSave = () => h.arrive(newerChart);

      await tester.tap(find.byKey(const ValueKey('song_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transpose & save'));
      await until(tester, find.text(songChangedQuestion));
      // Meanwhile another device stores the very chart this one tried to.
      await h.sync(mine);
      await tester.pump();
      h.songs.releaseRows();
      await until(tester, find.text(resetNotice));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('a second page of an open song drops its preview too', (
      tester,
    ) async {
      await openDetail(tester);
      h.router.push('/repertoire/s1');
      await tester.pumpAndSettle();
      await up(tester);

      await h.arrive((s) => s.copyWith(key: 'D'));
      await tester.pumpAndSettle();

      expect(find.text('0'), findsOneWidget);
      expect(find.text(resetNotice), findsOneWidget);
    });

    testWidgets('the "no longer available" page scrolls when it does not fit', (
      tester,
    ) async {
      await h.store(openSong());
      await h.open(
        tester,
        '/repertoire/gone',
        width: 320,
        height: 480,
        textScale: 1.6,
      );

      expect(find.byKey(const ValueKey('version_unavailable')), findsOneWidget);
      await tester.ensureVisible(find.text('Back to Repertoire'));
      await tester.pumpAndSettle();
      expect(find.text('Back to Repertoire').hitTestable(), findsOneWidget);
    });

    testWidgets('an edit saved in the editor shows on the page below it', (
      tester,
    ) async {
      await openDetail(tester);

      await tester.tap(find.byKey(const ValueKey('song_edit')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, 'Retitled');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.byType(SongEditorPage), findsNothing);
      expect(find.text('Retitled'), findsWidgets);
    });

    testWidgets('the editor saves with no page under it', (tester) async {
      await h.store(openSong());
      await h.open(tester, '/repertoire/s1/edit');
      expect(find.byType(SongDetailPage, skipOffstage: false), findsNothing);

      await tester.enterText(find.byType(TextFormField).first, 'Retitled');
      // The save is slow enough for a frame in which nothing watches the song.
      final gate = h.songs.gate = Completer<void>();
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      h.songs.gate = null;
      gate.complete();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect((await h.stored()).title, 'Retitled');
    });
  });

  group('the alignment sheet over a song that changed', () {
    setUp(() => h = OpenSongHarness());

    final saveButton = find.byKey(const ValueKey('save_alignment_btn'));

    Future<void> openSheet(WidgetTester tester, [Song? song]) async {
      await openDetail(tester, song);
      await tester.tap(find.text('Align Chords').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ChordPro Text'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '[D]my words');
      await tester.pump();
    }

    Future<void> saved(WidgetTester tester) async {
      await untilGone(tester, saveButton);
      expect(find.text(songChangedQuestion), findsNothing);
    }

    testWidgets('newer chords: no question, both are kept', (tester) async {
      await openSheet(tester);
      await h.arrive(
        (s) => s.copyWith(
          tempo: 100,
          sections: [
            s.sections.single.copyWith(chords: const [ChordCell(root: 'F')]),
          ],
        ),
      );

      await tester.tap(saveButton);
      await saved(tester);

      final stored = await h.stored();
      expect(stored.sections.single.lyrics, '[D]my words');
      expect([for (final c in stored.sections.single.chords) c.root], ['F']);
      expect(stored.tempo, 100);
    });

    testWidgets('newer lyrics in that section: asks before closing, and '
        'Cancel keeps the alignment', (tester) async {
      await openSheet(tester);
      await h.arrive(newerChart);
      final arrived = await h.row();

      for (var i = 0; i < 2; i++) {
        await tester.tap(saveButton);
        await until(tester, find.text(songChangedQuestion));
        await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
        await tester.pumpAndSettle();
        expect(await h.row(), arrived);
        expect(find.text('[D]my words'), findsOneWidget);
      }

      await tester.tap(saveButton);
      await until(tester, find.text(songChangedQuestion));
      await tester.tap(find.text(replaceWithMine));
      await saved(tester);

      final section = (await h.stored()).sections.single;
      expect(section.lyrics, '[D]my words');
      expect([for (final c in section.chords) c.root], ['F']);
    });

    testWidgets('newer lyrics while the question is open ask again', (
      tester,
    ) async {
      await openSheet(tester);
      await h.arrive(newerChart);
      await tester.tap(saveButton);
      await until(tester, find.text(songChangedQuestion));

      await h.arrive(
        (s) => s.copyWith(
          sections: [s.sections.single.copyWith(lyrics: 'NEWER words')],
        ),
      );
      final arrived = await h.row();
      await replaceAndBeAskedAgain(tester);
      expect(await h.row(), arrived);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      expect(await h.row(), arrived);
    });

    testWidgets('the section removed: says so, and nothing is written', (
      tester,
    ) async {
      await openSheet(tester);
      await h.arrive(
        (s) => s.copyWith(sections: [verse.copyWith(id: 'sec-other')]),
      );
      final arrived = await h.row();

      await tester.tap(saveButton);
      await until(tester, find.text(sectionGoneText));
      expect(find.text(replaceWithMine), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();

      expect(await h.row(), arrived);
      expect(find.text('[D]my words'), findsOneWidget);
    });

    testWidgets('a section added in front and the order changed: the lyrics go '
        'to the right section', (tester) async {
      final chorus = verse.copyWith(
        id: 'sec-b',
        name: 'Chorus',
        orderIndex: 1,
        lyrics: 'chorus words',
      );
      // The sheet opens on the last section, the chorus.
      await openSheet(tester, openSong(sections: [verse, chorus]));
      await h.arrive(
        (s) => s.copyWith(
          sections: [
            verse.copyWith(id: 'sec-intro', name: 'Intro', lyrics: null),
            verse.copyWith(orderIndex: 1),
            chorus.copyWith(orderIndex: 2),
          ],
        ),
      );

      await tester.tap(saveButton);
      await saved(tester);

      final sections = (await h.stored()).sections;
      expect([for (final s in sections) s.id], ['sec-intro', 'sec-a', 'sec-b']);
      expect(
        [for (final s in sections) s.lyrics],
        [null, 'old words', '[D]my words'],
      );
    });

    testWidgets('a song deleted elsewhere is saved again', (tester) async {
      await openSheet(tester);
      await (h.db.delete(h.db.songs)..where((t) => t.id.equals('s1'))).go();

      await tester.tap(saveButton);
      await saved(tester);
      expect((await h.stored()).sections.single.lyrics, '[D]my words');
    });

    testWidgets('lyrics that arrived are what the sheet opens with next, also '
        'after its question', (tester) async {
      await openSheet(tester);
      await h.arrive(newerChart);
      await tester.tap(saveButton);
      await until(tester, find.text(songChangedQuestion));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Align Chords').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ChordPro Text'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(TextField, 'NEW words'), findsOneWidget);
    });

    /// Saves and closes the sheet while the save is still running.
    Future<void> saveAndClose(WidgetTester tester) async {
      h.songs.gate = Completer<void>();
      await tester.tap(saveButton);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await untilGone(tester, saveButton);
    }

    void answer() {
      final gate = h.songs.gate!;
      h.songs.gate = null;
      gate.complete();
    }

    Future<void> expectBack(WidgetTester tester) async {
      await until(tester, saveButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ChordPro Text'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, '[D]my words'), findsOneWidget);
    }

    testWidgets('closed during a save that fails: it comes back with what was '
        'typed, and again after a second failure', (tester) async {
      await openSheet(tester);
      h.songs.readFailure = const CacheFailure(message: 'disk gone');

      for (var i = 0; i < 2; i++) {
        await saveAndClose(tester);
        answer();
        await until(tester, find.byType(AlertDialog));
        await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
        await untilGone(tester, find.byType(AlertDialog));
        await expectBack(tester);
      }
    });

    testWidgets('closed before the question answered Cancel: it comes back, '
        'also with the staff on screen', (tester) async {
      await openSheet(tester);
      await h.arrive(newerChart);
      final arrived = await h.row();

      await saveAndClose(tester);
      await tester.ensureVisible(find.text('Musical Staff'));
      await tester.tap(find.text('Musical Staff'));
      await tester.pumpAndSettle();
      expect(find.byType(ChordLyricsView), findsNothing);
      answer();
      await until(tester, find.text(songChangedQuestion));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await untilGone(tester, find.byType(AlertDialog));

      await expectBack(tester);
      expect(await h.row(), arrived);
    });

    testWidgets('what it holds cannot change while it saves, and can again '
        'after a refusal', (tester) async {
      await openSheet(tester);
      h.songs.readFailure = const CacheFailure(message: 'disk gone');
      TextField field() =>
          tester.widget<TextField>(find.byType(TextField).last);
      h.songs.gate = Completer<void>();
      await tester.tap(saveButton);
      await tester.pump();

      expect(field().readOnly, isTrue);
      await tester.tap(find.text('Visual Tap / Karaoke'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(
        find.descendant(
          of: find.byType(KaraokeChordAlignmentModal),
          matching: find.text('words'),
        ),
        warnIfMissed: false,
      );
      await tester.pump();
      await tester.tap(find.text('ChordPro Text'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.widgetWithText(TextField, '[D]my words'), findsOneWidget);

      answer();
      await until(tester, find.byType(AlertDialog));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await untilGone(tester, find.byType(AlertDialog));

      expect(field().readOnly, isFalse);
      await tester.enterText(find.byType(TextField).last, 'more');
      await tester.pump();
      expect(find.widgetWithText(TextField, 'more'), findsOneWidget);
    });

    testWidgets('a failed save of a closed sheet waits for the sheet opened '
        'meanwhile', (tester) async {
      await openSheet(tester);
      await saveAndClose(tester);
      await tester.tap(find.text('Align Chords').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('ChordPro Text'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'second');
      await tester.pump();

      h.songs.readFailure = const CacheFailure(message: 'disk gone');
      answer();
      await until(tester, find.byType(AlertDialog));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await untilGone(tester, find.byType(AlertDialog));
      await tester.pumpAndSettle();
      expect(saveButton, findsOneWidget);
      expect(find.widgetWithText(TextField, 'second'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await expectBack(tester);
      expect(saveButton, findsOneWidget);
    });

    testWidgets('closed during a save that works: it stays closed', (
      tester,
    ) async {
      await openSheet(tester);

      await saveAndClose(tester);
      answer();
      await tester.pumpAndSettle();

      expect(saveButton, findsNothing);
      expect((await h.stored()).sections.single.lyrics, '[D]my words');
    });

    testWidgets('closed with its page: it does not come back', (tester) async {
      await openSheet(tester);
      h.songs.readFailure = const CacheFailure(message: 'disk gone');

      await saveAndClose(tester);
      h.router.pop();
      await tester.pumpAndSettle();
      answer();
      await tester.pumpAndSettle();

      expect(find.text('home'), findsOneWidget);
      expect(saveButton, findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('a version that became somebody else\'s: today\'s message, the '
        'sheet stays', (tester) async {
      await openSheet(tester);
      await h.arrive((s) => s.copyWith(ownerId: 'u-x'));
      final arrived = await h.row();

      await tester.tap(saveButton);
      await until(tester, find.text('Only the owner can change this version.'));
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();

      expect(await h.row(), arrived);
      expect(find.text('[D]my words'), findsOneWidget);
    });
  });
}
