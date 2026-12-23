import 'dart:async';
import 'dart:io';

import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/presentation/pages/repertoire_page.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_import_modal.dart';
import 'package:battuta/features/scanner/presentation/pages/scanner_page.dart';
import 'package:battuta/features/scanner/presentation/providers/scan_controller.dart';
import 'package:battuta/features/scanner/presentation/widgets/scan_flow_modal.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/save_harness.dart';

const _notOwner = 'Only the owner can change this version.';
const _openButton = ValueKey('open_in_repertoire_btn');

Future<void> _scanFromModal(WidgetTester tester) async {
  await tester.tap(find.text('open import'));
  await tester.pumpAndSettle();
  await tester.tap(find.byIcon(Icons.document_scanner_outlined));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('gemini_scan_camera_btn')));
  await tester.pumpAndSettle();
  await analyzeScan(tester);
}

Future<void> _scanFromScannerPage(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('open_camera_button')));
  await tester.pumpAndSettle();
  await analyzeScan(tester);
}

Future<void> _openRepertoireScan(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.add).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Scan with Gemini AI (OMR)'));
  await tester.pumpAndSettle();
}

/// Lets a pending save go on. Spinners never settle, so it pumps by time.
Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _backup = '''
[
 {"id":"a","title":"First","artist":"X","key":"C","tempo":80,
  "createdAt":"2026-01-01T00:00:00.000","updatedAt":"2026-01-01T00:00:00.000"}
]''';

/// What the user does to the scanned song afterwards.
Future<Song> _editStored(SaveApp app) async {
  final edited = (await app.songs.stored).single.copyWith(
    title: 'Way Maker (mine)',
  );
  await app.songs.saveSong(edited);
  return edited;
}

void main() {
  group('a scan from the import modal', () {
    testWidgets('is saved and opened', (tester) async {
      final app = SaveApp();
      await app.pump(tester);
      await _scanFromModal(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.text('detail scan-1'), findsOneWidget);
      expect(find.byType(SongImportModal), findsNothing);
      expect(find.text('Added "Way Maker" to Repertoire!'), findsOneWidget);
      expect(app.container.read(scanControllerProvider).extractedScore, isNull);
    });

    for (final duringExit in [false, true]) {
      testWidgets('is saved when the sheet is closed during the lookup'
          '${duringExit ? ', even while it animates out' : ''}', (
        tester,
      ) async {
        final search = SlowSearch();
        final app = SaveApp(search: search);
        await app.pump(tester);
        await _scanFromModal(tester);
        await tapOpenInRepertoire(tester);
        await tester.pump(const Duration(milliseconds: 500));
        expect(search.isWaiting, isTrue);
        expect(find.text('Adding to your repertoire…'), findsOneWidget);

        if (duringExit) {
          await tester.tap(find.byIcon(Icons.close));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byType(SongImportModal), findsOneWidget);
        } else {
          await tester.fling(
            find.text('Add Song to Repertoire'),
            const Offset(0, 900),
            3000,
          );
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(find.byType(SongImportModal), findsNothing);
        }
        search.answer();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect((await app.songs.stored).single.id, 'scan-1');
        expect(find.text('Added "Way Maker" to Repertoire!'), findsOneWidget);
        expect(find.byType(SongImportModal), findsNothing);
        expect(find.text('open import'), findsOneWidget);
        expect(find.textContaining('detail'), findsNothing);
      });
    }

    testWidgets('is saved as new, unasked, when matches arrive too late', (
      tester,
    ) async {
      final search = SlowSearch();
      final app = SaveApp(
        search: search,
        songs: RecordingSongs(
          initialSongs: [
            Song(
              id: 'old',
              title: 'Way Maker',
              artist: 'Sinach',
              key: 'E',
              tempo: 70,
              songWorkId: 'w-1',
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          ],
        ),
      );
      await app.pump(tester);
      await _scanFromModal(tester);
      await tapOpenInRepertoire(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      search.answer();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('song_link_new')), findsNothing);
      expect((await app.songs.stored).map((s) => s.id), contains('scan-1'));
    });

    testWidgets('is saved when the page left before "Open in Repertoire"', (
      tester,
    ) async {
      final app = SaveApp();
      await app.pump(tester);
      await _scanFromModal(tester);
      app.router.go('/other');
      await tester.pumpAndSettle();
      expect(find.byKey(_openButton), findsOneWidget);

      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.text('Added "Way Maker" to Repertoire!'), findsOneWidget);
      expect(find.text('other page'), findsOneWidget);
    });

    testWidgets('a refused save stays open with Retry', (tester) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(tester);
      await _scanFromModal(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      expect(find.text(_notOwner), findsOneWidget);
      expect(find.byType(SongImportModal), findsOneWidget);
      expect(find.textContaining('Added'), findsNothing);
      expect(find.textContaining('detail'), findsNothing);
      expect(
        app.container.read(scanControllerProvider).extractedScore,
        isNotNull,
      );

      app.songs.refuse = (_) => false;
      await tester.tap(find.byKey(const ValueKey('retry_scan_save_btn')));
      await tester.pumpAndSettle();
      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.text('detail scan-1'), findsOneWidget);
    });

    testWidgets('its Retry never writes over a song saved meanwhile', (
      tester,
    ) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(tester);
      await _scanFromModal(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      app.songs.refuse = (_) => false;
      await app.songs.saveSong(app.omr.score.toSong());
      final edited = await _editStored(app);
      await tester.tap(find.byKey(const ValueKey('retry_scan_save_btn')));
      await tester.pumpAndSettle();

      expect((await app.songs.stored).single, edited);
    });

    testWidgets('dismissing the link question leaves the sheet open', (
      tester,
    ) async {
      final app = SaveApp(
        songs: RecordingSongs(
          initialSongs: [
            Song(
              id: 'old',
              title: 'Way Maker',
              artist: 'Sinach',
              key: 'E',
              tempo: 70,
              songWorkId: 'w-1',
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          ],
        ),
      );
      await app.pump(tester);
      await _scanFromModal(tester);
      await tapOpenInRepertoire(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('song_link_new')), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      expect(app.songs.saves, isEmpty);
      expect(find.byType(SongImportModal), findsOneWidget);
      expect(find.text('Adding to your repertoire…'), findsNothing);
    });

    testWidgets('failure and progress fit 320 px in Spanish', (tester) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(
        tester,
        locale: const Locale('es'),
        size: const Size(320, 900),
      );
      await tester.tap(find.text('open import'));
      await tester.pumpAndSettle();
      // Whatever the closed sheet itself does at this width is not ours.
      tester.takeException();
      await tester.tap(find.byIcon(Icons.document_scanner_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('gemini_scan_camera_btn')));
      await tester.pumpAndSettle();
      await analyzeScan(tester);
      tester.takeException();
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      expect(find.text('Solo el dueño puede cambiar esta versión.'), findsOne);
      expect(tester.takeException(), isNull);
    });
  });

  group('a scan from the scanner page', () {
    testWidgets('is saved when the page is left during the lookup', (
      tester,
    ) async {
      final search = SlowSearch();
      final app = SaveApp(search: search);
      await app.pump(tester, home: const ScannerPage());
      await _scanFromScannerPage(tester);
      await tapOpenInRepertoire(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Adding to your repertoire…'), findsOneWidget);

      app.router.go('/other');
      await tester.pumpAndSettle();
      search.answer();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.text('Added "Way Maker" to Repertoire!'), findsOneWidget);
      expect(find.text('other page'), findsOneWidget);
    });

    testWidgets('a refused save says so, stays, and offers Retry', (
      tester,
    ) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(tester, home: const ScannerPage());
      await _scanFromScannerPage(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      expect(find.text(_notOwner), findsOneWidget);
      expect(find.textContaining('Added'), findsNothing);
      expect(find.textContaining('detail'), findsNothing);

      app.songs.refuse = (_) => false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.text('detail scan-1'), findsOneWidget);
    });

    testWidgets('an old Retry keeps the edit of a song saved meanwhile', (
      tester,
    ) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(tester, home: const ScannerPage());
      await _scanFromScannerPage(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      app.songs.refuse = (_) => false;
      await app.songs.saveSong(app.omr.score.toSong());
      final edited = await _editStored(app);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect((await app.songs.stored).single, edited);
    });

    testWidgets('a failed lookup of the scan id writes nothing', (
      tester,
    ) async {
      final app = SaveApp();
      app.songs.lookupFails = true;
      await app.pump(tester, home: const ScannerPage());
      await _scanFromScannerPage(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      expect(app.songs.saves, isEmpty);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.textContaining('Added'), findsNothing);
    });

    testWidgets('saving it from another attempt removes the old failure', (
      tester,
    ) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(tester, home: const ScannerPage());
      await _scanFromScannerPage(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();
      expect(find.text(_notOwner), findsOneWidget);

      app.songs.refuse = (_) => false;
      await _scanFromScannerPage(tester);
      // The failure is shown over the scan sheet too, so call the button.
      tester.widget<FilledButton>(find.byKey(_openButton)).onPressed!();
      await tester.pumpAndSettle();

      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.text(_notOwner), findsNothing);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('a picture taken while it is saved survives', (tester) async {
      final search = SlowSearch();
      final app = SaveApp(search: search);
      await app.pump(tester, home: const ScannerPage());
      await _scanFromScannerPage(tester);
      await tapOpenInRepertoire(tester);
      await tester.pump(const Duration(milliseconds: 500));

      await app.container
          .read(scanControllerProvider.notifier)
          .captureFromCamera();
      search.answer();
      await tester.pumpAndSettle();

      final scan = app.container.read(scanControllerProvider);
      expect(scan.hasImage, isTrue);
      expect(scan.extractedScore, isNull);
    });
  });

  group('a scan from the repertoire page', () {
    testWidgets('once saved is not offered again, so an edit stays', (
      tester,
    ) async {
      final app = SaveApp();
      await app.pump(tester, home: const RepertoirePage());
      await _openRepertoireScan(tester);
      await app.container
          .read(scanControllerProvider.notifier)
          .captureFromCamera();
      await tester.pumpAndSettle();
      await analyzeScan(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();
      expect(find.text('detail scan-1'), findsOneWidget);

      final edited = await _editStored(app);
      app.router.pop();
      // Let the success message leave: it covers the add button.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await _openRepertoireScan(tester);

      expect(find.byKey(_openButton), findsNothing);
      expect((await app.songs.stored).single, edited);
    });

    testWidgets('a refused save says so and does not navigate', (tester) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(tester, home: const RepertoirePage());
      await _openRepertoireScan(tester);
      await app.container
          .read(scanControllerProvider.notifier)
          .captureFromCamera();
      await tester.pumpAndSettle();
      await analyzeScan(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();

      expect(find.text(_notOwner), findsOneWidget);
      expect(find.textContaining('Added'), findsNothing);
      expect(find.textContaining('detail'), findsNothing);
    });

    testWidgets('its Retry leaves by itself and the scan is still offered', (
      tester,
    ) async {
      final app = SaveApp();
      app.songs.refuse = (_) => true;
      await app.pump(tester, home: const RepertoirePage());
      await _openRepertoireScan(tester);
      await app.container
          .read(scanControllerProvider.notifier)
          .captureFromCamera();
      await tester.pumpAndSettle();
      await analyzeScan(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      ScaffoldMessenger.of(tester.element(find.byType(RepertoirePage)))
          .showSnackBar(const SnackBar(content: Text('a later message')));

      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();

      expect(find.text('Retry'), findsNothing);
      expect(find.text(_notOwner), findsNothing);
      expect(find.text('a later message'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await _openRepertoireScan(tester);
      expect(find.byKey(_openButton), findsOneWidget);
    });
  });

  group('a save that ends under a second scan', () {
    Future<void> finishSave(WidgetTester tester, SaveApp app) async {
      // The second scan has its picture and waits to be analyzed.
      expect(find.byType(ScanFlowModal), findsOneWidget);
      app.songs.gate!.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.byType(ScanFlowModal), findsOneWidget);
      expect(find.textContaining('detail', skipOffstage: false), findsNothing);
      // Over the page and over the dialog, which has a scaffold of its own.
      expect(find.text('Added "Way Maker" to Repertoire!'), findsWidgets);
    }

    testWidgets('from the scanner page stays behind it', (tester) async {
      final app = SaveApp();
      app.songs.gate = Completer();
      await app.pump(tester, home: const ScannerPage());
      await _scanFromScannerPage(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('open_camera_button')));
      await tester.pumpAndSettle();

      await finishSave(tester, app);
      expect(find.byType(ScannerPage, skipOffstage: false), findsOneWidget);
    });

    testWidgets('from the repertoire page stays behind it', (tester) async {
      final app = SaveApp();
      app.songs.gate = Completer();
      await app.pump(tester, home: const RepertoirePage());
      await _openRepertoireScan(tester);
      await app.container
          .read(scanControllerProvider.notifier)
          .captureFromCamera();
      await tester.pumpAndSettle();
      await analyzeScan(tester);
      await tapOpenInRepertoire(tester);
      await tester.pumpAndSettle();
      // The progress message covers the add button; the menu scans too.
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan sheet music'));
      await tester.pumpAndSettle();
      await app.container
          .read(scanControllerProvider.notifier)
          .captureFromCamera();
      await tester.pumpAndSettle();

      await finishSave(tester, app);
      expect(app.router.canPop(), isTrue, reason: 'only the dialog is open');
      expect(find.byType(RepertoirePage, skipOffstage: false), findsOneWidget);
    });
  });

  group('an import window left under a dialog', () {
    const urlTab = '''
| ARTISTA: Coalo Zamorano
| CANCION: POR QUIEN ERES TU

VERSO:
G          Am
Por quien eres Tu
''';
    const twoSongs = '''
[
 {"id":"a","title":"First","artist":"X","key":"C","tempo":80,
  "createdAt":"2026-01-01T00:00:00.000","updatedAt":"2026-01-01T00:00:00.000"},
 {"id":"b","title":"Second","artist":"X","key":"C","tempo":80,
  "createdAt":"2026-01-01T00:00:00.000","updatedAt":"2026-01-01T00:00:00.000"}
]''';
    final textField = find.byKey(const ValueKey('song_import_text_field'));
    final urlSave = find.byKey(const ValueKey('save_url_song_btn'));
    final camera = find.byKey(const ValueKey('gemini_scan_camera_btn'));
    final scanRetry = find.byKey(const ValueKey('retry_scan_save_btn'));

    bool isEnabled(WidgetTester tester, Finder button) =>
        tester.widget<ButtonStyleButton>(button).onPressed != null;

    Finder importButton() => find.byType(FilledButton).last;

    String typed(WidgetTester tester) => tester
        .widget<EditableText>(
          find.descendant(of: textField, matching: find.byType(EditableText)),
        )
        .controller
        .text;

    Future<SaveApp> openWindow(
      WidgetTester tester, {
      bool Function(Song song)? refuse,
    }) async {
      final app = SaveApp();
      app.songs.gate = Completer();
      if (refuse != null) app.songs.refuse = refuse;
      await app.pump(tester);
      return app;
    }

    Future<void> showTab(WidgetTester tester, IconData icon) async {
      await tester.tap(find.byIcon(icon));
      await tester.pumpAndSettle();
    }

    /// Starts importing [text], then opens a scan from the Scan tab.
    Future<void> importUnderScan(WidgetTester tester, String text) async {
      await tester.tap(find.text('open import'));
      await tester.pumpAndSettle();
      await showTab(tester, Icons.content_paste_outlined);
      await tester.enterText(textField, text);
      await tester.pumpAndSettle();
      final import = importButton();
      await tester.tap(import);
      await tester.pump();
      expect(isEnabled(tester, import), isFalse);
      await tester.tap(find.byIcon(Icons.document_scanner_outlined));
      await _pumpFrames(tester);
      await tester.tap(camera);
      await _pumpFrames(tester);
    }

    Future<void> fetchUrl(WidgetTester tester) async {
      await tester.enterText(
        find.byKey(const ValueKey('song_import_url_field')),
        'coalo_zamorano/por_quien_eres_tu-5',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.ensureVisible(urlSave);
      await tester.pumpAndSettle();
    }

    /// The scan tab's buttons are off during a URL or scan save, so this
    /// opens the dialog over the window directly.
    Future<void> openDialog(WidgetTester tester) async {
      unawaited(
        ScanFlowModal.show(tester.element(find.byType(SongImportModal))),
      );
      await _pumpFrames(tester);
    }

    Future<void> saveUrlUnderDialog(WidgetTester tester) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = PageHttp(urlTab);
      addTearDown(() => HttpOverrides.global = previous);
      await tester.tap(find.text('open import'));
      await tester.pumpAndSettle();
      await fetchUrl(tester);
      await tester.tap(urlSave);
      await tester.pump();
      expect(isEnabled(tester, urlSave), isFalse);
      await openDialog(tester);
    }

    Future<void> saveScanUnderDialog(WidgetTester tester) async {
      await _scanFromModal(tester);
      await tapOpenInRepertoire(tester);
      await _pumpFrames(tester);
      expect(isEnabled(tester, camera), isFalse);
      await openDialog(tester);
    }

    /// Ends the save while the dialog still covers the window.
    Future<void> endSave(WidgetTester tester, SaveApp app) async {
      expect(find.byType(ScanFlowModal), findsOneWidget);
      app.songs.gate!.complete();
      await _pumpFrames(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(ScanFlowModal), findsOneWidget);
      expect(find.byType(SongImportModal), findsOneWidget);
    }

    /// Stays in the dialog until every message has left.
    Future<void> outlastMessages(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 31));
      await _pumpFrames(tester);
    }

    Future<void> closeDialog(WidgetTester tester) async {
      // Its own close button: a failure message over it has one too.
      await tester.tap(
        find.descendant(
          of: find.descendant(
            of: find.byType(ScanFlowModal),
            matching: find.byType(AppBar),
          ),
          matching: find.byIcon(Icons.close),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ScanFlowModal), findsNothing);
      expect(find.byType(SongImportModal), findsOneWidget);
      expect(find.textContaining('detail'), findsNothing);
    }

    testWidgets('keeps the reason a text import was refused', (tester) async {
      const message = 'Saved 0 of 1 songs. $_notOwner';
      final app = await openWindow(tester, refuse: (_) => true);
      await importUnderScan(tester, _backup);
      await endSave(tester, app);
      // Said on top too.
      expect(find.byType(SnackBar), findsWidgets);
      await outlastMessages(tester);
      await closeDialog(tester);
      await showTab(tester, Icons.content_paste_outlined);

      expect(find.text(message), findsOneWidget);
      expect(isEnabled(tester, importButton()), isTrue);
    });

    testWidgets('keeps the reason a URL save was refused', (tester) async {
      final app = await openWindow(tester, refuse: (_) => true);
      await saveUrlUnderDialog(tester);
      await endSave(tester, app);
      expect(find.byType(SnackBar), findsWidgets);
      await outlastMessages(tester);
      await closeDialog(tester);

      expect(find.text(_notOwner), findsOneWidget);
      expect(isEnabled(tester, urlSave), isTrue);
    });

    testWidgets('keeps the Retry of the scan that was refused', (tester) async {
      final app = await openWindow(tester, refuse: (_) => true);
      await saveScanUnderDialog(tester);
      await endSave(tester, app);
      expect(find.byType(SnackBar), findsWidgets);
      await outlastMessages(tester);
      // Another picture replaces the result the scan sheet offered.
      app.omr.score = const Score(id: 'scan-2', title: 'Another');
      await app.container
          .read(scanControllerProvider.notifier)
          .captureFromCamera();
      await tester.pumpAndSettle();
      await analyzeScan(tester);
      await closeDialog(tester);

      expect(find.text(_notOwner), findsOneWidget);
      expect(isEnabled(tester, camera), isTrue);
      app.songs.refuse = (_) => false;
      await tester.ensureVisible(scanRetry);
      await tester.pumpAndSettle();
      await tester.tap(scanRetry);
      await tester.pumpAndSettle();
      expect((await app.songs.stored).single.id, 'scan-1');
      expect(find.text('detail scan-1'), findsOneWidget);
    });

    testWidgets('imports only what a partial import missed', (tester) async {
      final app = await openWindow(tester, refuse: (s) => s.id == 'b');
      await importUnderScan(tester, twoSongs);
      await endSave(tester, app);
      await outlastMessages(tester);
      await closeDialog(tester);
      await showTab(tester, Icons.content_paste_outlined);
      expect(find.text('Saved 1 of 2 songs. $_notOwner'), findsOneWidget);
      expect(typed(tester), contains('Second'));
      expect(typed(tester), isNot(contains('First')));

      app.songs.refuse = (_) => false;
      await app.songs.saveSong(
        (await app.songs.stored).single.copyWith(title: 'Edited meanwhile'),
      );
      app.songs.saves.clear();
      await tester.tap(importButton());
      await tester.pumpAndSettle();

      expect(app.songs.saves.map((s) => s.id), ['b']);
      expect((await app.songs.stored).map((s) => s.title), [
        'Edited meanwhile',
        'Second',
      ]);
    });

    testWidgets('has no text left to import after a success', (tester) async {
      final app = await openWindow(tester);
      await importUnderScan(tester, _backup);
      await endSave(tester, app);
      await closeDialog(tester);
      await showTab(tester, Icons.content_paste_outlined);
      await app.songs.saveSong(
        (await app.songs.stored).single.copyWith(title: 'Edited meanwhile'),
      );

      expect(typed(tester), isEmpty);
      expect(isEnabled(tester, importButton()), isFalse);
      expect((await app.songs.stored).single.title, 'Edited meanwhile');
      // And it is usable again.
      await tester.enterText(textField, twoSongs);
      await tester.pumpAndSettle();
      expect(isEnabled(tester, importButton()), isTrue);
    });

    testWidgets('keeps text typed while the import ran', (tester) async {
      final app = await openWindow(tester);
      await tester.tap(find.text('open import'));
      await tester.pumpAndSettle();
      await showTab(tester, Icons.content_paste_outlined);
      await tester.enterText(textField, _backup);
      await tester.pumpAndSettle();
      await tester.tap(importButton());
      await tester.pump();
      await tester.enterText(textField, twoSongs);
      await tester.pump();
      await tester.tap(find.byIcon(Icons.document_scanner_outlined));
      await _pumpFrames(tester);
      await tester.tap(camera);
      await _pumpFrames(tester);
      await endSave(tester, app);
      await closeDialog(tester);
      await showTab(tester, Icons.content_paste_outlined);

      expect(typed(tester), twoSongs);
      expect(isEnabled(tester, importButton()), isTrue);
    });

    testWidgets('has no URL song left to save after a success', (tester) async {
      final app = await openWindow(tester);
      await saveUrlUnderDialog(tester);
      await endSave(tester, app);
      await closeDialog(tester);
      await app.songs.saveSong(
        (await app.songs.stored).single.copyWith(title: 'Edited meanwhile'),
      );

      expect(urlSave, findsNothing);
      expect((await app.songs.stored).single.title, 'Edited meanwhile');
      // And it is usable again.
      await fetchUrl(tester);
      expect(isEnabled(tester, urlSave), isTrue);
    });

    testWidgets('keeps a URL song fetched while another was saved', (
      tester,
    ) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = PageHttp(urlTab);
      addTearDown(() => HttpOverrides.global = previous);
      final app = await openWindow(tester);
      await tester.tap(find.text('open import'));
      await tester.pumpAndSettle();
      await fetchUrl(tester);
      await tester.tap(urlSave);
      await tester.pump();
      // Submitting the field still fetches while the save runs.
      await tester.showKeyboard(
        find.byKey(const ValueKey('song_import_url_field')),
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _pumpFrames(tester);
      await openDialog(tester);
      await endSave(tester, app);
      await closeDialog(tester);

      expect(isEnabled(tester, urlSave), isTrue);
    });

    testWidgets('has no scan left to save after a success', (tester) async {
      final app = await openWindow(tester);
      await saveScanUnderDialog(tester);
      await endSave(tester, app);
      await closeDialog(tester);
      final edited = await _editStored(app);

      expect(scanRetry, findsNothing);
      expect(app.container.read(scanControllerProvider).extractedScore, isNull);
      expect((await app.songs.stored).single, edited);
      expect(isEnabled(tester, camera), isTrue);
    });
  });

  group('URL import', () {
    const tab = '''
| ARTISTA: Coalo Zamorano
| CANCION: POR QUIEN ERES TU

VERSO:
G          Am
Por quien eres Tu
''';

    Future<SaveApp> save(WidgetTester tester, {required bool refused}) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = PageHttp(tab);
      addTearDown(() => HttpOverrides.global = previous);
      final app = SaveApp();
      if (refused) app.songs.refuse = (_) => true;
      await app.pump(tester);
      await tester.tap(find.text('open import'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('song_import_url_field')),
        'coalo_zamorano/por_quien_eres_tu-5',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('save_url_song_btn'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      return app;
    }

    testWidgets('saves and closes', (tester) async {
      final app = await save(tester, refused: false);
      expect((await app.songs.stored), hasLength(1));
      expect(find.byType(SongImportModal), findsNothing);
      expect(find.textContaining('Successfully imported'), findsOneWidget);
    });

    testWidgets('a refused save stays open with the reason', (tester) async {
      await save(tester, refused: true);
      expect(find.byType(SongImportModal), findsOneWidget);
      expect(find.text(_notOwner), findsOneWidget);
      expect(find.textContaining('Successfully'), findsNothing);
    });
  });

  group('text import', () {
    const backup = '''
[
 {"id":"a","title":"First","artist":"X","key":"C","tempo":80,
  "createdAt":"2026-01-01T00:00:00.000","updatedAt":"2026-01-01T00:00:00.000"},
 {"id":"b","title":"Second","artist":"X","key":"C","tempo":80,
  "createdAt":"2026-01-01T00:00:00.000","updatedAt":"2026-01-01T00:00:00.000"}
]''';

    for (final (locale, width, expected) in [
      (
        const Locale('en'),
        1024.0,
        'Saved 1 of 2 songs. Only the owner can change this version.',
      ),
      (
        const Locale('es'),
        320.0,
        'Se guardaron 1 de 2 canciones. Solo el dueño puede cambiar esta '
            'versión.',
      ),
    ]) {
      testWidgets('with one song refused says so (${locale.languageCode}, '
          '${width.toInt()} px)', (tester) async {
        final app = SaveApp();
        app.songs.refuse = (song) => song.id == 'b';
        await app.pump(tester, locale: locale, size: Size(width, 1200));
        await tester.tap(find.text('open import'));
        await tester.pumpAndSettle();
        // The URL tab, shown first, overflows at 320 px; not this test's tab.
        tester.takeException();
        await tester.tap(find.byIcon(Icons.content_paste_outlined));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('song_import_text_field')),
          backup,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byType(FilledButton).last);
        await tester.pumpAndSettle();

        expect((await app.songs.stored).single.id, 'a');
        expect(find.byType(SongImportModal), findsOneWidget);
        expect(find.text(expected), findsOneWidget);
        expect(find.textContaining('Successfully'), findsNothing);

        app.songs.saves.clear();
        await tester.tap(find.byType(FilledButton).last);
        await tester.pumpAndSettle();
        expect(app.songs.saves.map((s) => s.id), ['b']);
      });
    }
  });

  for (final locale in [const Locale('en'), const Locale('es')]) {
    for (final scale in [1.0, 1.6]) {
      testWidgets('the Text tab fits 320 pt (${locale.languageCode}, $scale)', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final app = SaveApp();
        await app.pump(tester, locale: locale, size: const Size(320, 1200));
        await tester.tap(find.text('open import'));
        await tester.pumpAndSettle();
        tester.takeException();
        await tester.tap(find.byIcon(Icons.content_paste_outlined));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        for (final text in [
          '// Title: Grace\n// Verse 1\n[G]Amazing [C]grace',
          '[{"id":"a","title":"First","artist":"X","key":"C","tempo":80,'
              '"createdAt":"2026-01-01T00:00:00.000",'
              '"updatedAt":"2026-01-01T00:00:00.000"}]',
        ]) {
          await tester.enterText(
            find.byKey(const ValueKey('song_import_text_field')),
            text,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.text(lookupAppLocalizations(locale).openInEditor),
            findsOneWidget,
          );
        }
      });
    }
  }
}
