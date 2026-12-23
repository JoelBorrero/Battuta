/// Battuta — Song Import & Creation Modal.
///
/// Enables musicians to import songs into their repertoire:
/// 1. Import by URL (Cifra Club active, LaCuerda soon).
/// 2. Scan sheet music with Gemini AI (Camera & Gallery OMR).
/// 3. Paste plain text / ChordPro / JSON backup.
library;

import 'dart:async';

import 'package:battuta/app/localization/backend_error_messages.dart';
import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/repertoire/data/datasources/song_url_import_service.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/domain/services/song_import_export_service.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/widgets/import_conflict_dialog.dart';
import 'package:battuta/features/repertoire/presentation/widgets/notes_warnings.dart';
import 'package:battuta/features/repertoire/presentation/widgets/save_linked_song.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_changed_dialog.dart';
import 'package:battuta/features/scanner/presentation/providers/scan_controller.dart';
import 'package:battuta/features/scanner/presentation/widgets/scan_flow_modal.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Available import modes in the unified import hub.
enum SongImportTab {
  url('Import by URL', Icons.link),
  geminiScan('Scan with Gemini', Icons.document_scanner_outlined),
  text('Paste Text / JSON', Icons.content_paste_outlined);

  const SongImportTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

class SongImportModal extends ConsumerStatefulWidget {
  const SongImportModal({
    this.initialTab = SongImportTab.url,
    super.key,
  });

  final SongImportTab initialTab;

  /// Opens the [SongImportModal] in a bottom sheet.
  static Future<void> show(
    BuildContext context, {
    SongImportTab initialTab = SongImportTab.url,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      useSafeArea: true,
      builder: (_) => SongImportModal(initialTab: initialTab),
    );
  }

  @override
  ConsumerState<SongImportModal> createState() => _SongImportModalState();
}

class _SongImportModalState extends ConsumerState<SongImportModal> {
  late SongImportTab _currentTab;

  // ── URL Import State ──
  final TextEditingController _urlController = TextEditingController();
  final SongUrlImportService _urlService = SongUrlImportService();
  bool _isFetchingUrl = false;
  String? _urlError;

  // ── Saving (URL and scan) ──
  bool _isSaving = false;
  String? _scanError;
  VoidCallback? _retryScan;
  ScrapedSongResult? _urlParsedSong;
  Song? _urlConvertedSong;

  // ── Text / Backup Import State ──
  final TextEditingController _textController = TextEditingController();
  List<Song> _parsedSongs = [];

  /// Those of [_parsedSongs] the file gave no date for.
  Set<Song> _undatedSongs = Set.identity();
  bool _isJsonMode = false;
  bool _isImportingText = false;
  String? _textErrorMessage;
  final _textErrorKey = GlobalKey();

  static const String _sampleLeadSheet = '''
// Title: Amazing Grace
// Artist: John Newton
// Key: G
// Tempo: 72
// Time: 3/4
// Tags: hymn, worship

// Verse 1
[G]Amazing grace how [C]sweet the [G]sound
That saved a wretch like [D]me
[G]I once was lost but [C]now am [G]found
Was blind but [D]now I [G]see

// Chorus (2x)
[G]My chains are gone I've [C]been set [G]free
My God my Savior has [D]ransomed me
And [G/B]like a flood His [C]mercy [G]reigns
Unending [D]love amazing [G]grace
''';

  @override
  void initState() {
    super.initState();
    _currentTab = widget.initialTab;
  }

  @override
  void dispose() {
    _urlController.dispose();
    _textController.dispose();
    super.dispose();
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // URL IMPORT HANDLERS
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _fetchFromUrl() async {
    final l10n = AppLocalizations.of(context);
    final rawUrl = _urlController.text.trim();
    if (rawUrl.isEmpty) {
      setState(() => _urlError = l10n?.urlImportError ?? 'Please enter or paste a valid song URL');
      return;
    }

    setState(() {
      _isFetchingUrl = true;
      _urlError = null;
    });

    try {
      final parsed = await _urlService.fetchPreview(rawUrl);
      final song = parsed.toSong();

      if (mounted) {
        setState(() {
          _urlParsedSong = parsed;
          _urlConvertedSong = song;
          _isFetchingUrl = false;
        });
      }
    } catch (e) {
      if (mounted) {
        final errStr = e.toString();
        final is403 = errStr.contains('403') || errStr.contains('anti-bot');
        setState(() {
          _isFetchingUrl = false;
          _urlError = is403
              ? (l10n?.cifraClubBlockedNotice ??
                  'Could not access Cifra Club due to anti-bot protection. Please copy the chords and paste into the Text Import tab, or import from LaCuerda.')
              : 'Failed to fetch song from URL: $e';
        });
      }
    }
  }

  Future<void> _pasteUrlFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim();
      if (text != null && text.isNotEmpty) {
        _urlController.text = text;
        setState(() => _urlError = null);
        await _fetchFromUrl();
      }
    } catch (_) {}
  }

  Future<void> _saveUrlSongToRepertoire() async {
    final converted = _urlConvertedSong;
    if (converted == null || _isSaving) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context);
    setState(() {
      _isSaving = true;
      _urlError = null;
    });

    final result = await saveLinkedSong(context, container, converted);
    // A sheet that was swiped away stays mounted while it animates out.
    final open = mounted && isRouteCurrent(context);
    switch (result) {
      case LinkedSaved(:final song):
        if (open && mounted) {
          Navigator.of(context).pop();
        } else if (mounted) {
          // It stays under a dialog: nothing left to save a second time.
          setState(() {
            _isSaving = false;
            if (identical(_urlConvertedSong, converted)) {
              _urlParsedSong = null;
              _urlConvertedSong = null;
            }
          });
        }
        messenger.showSnackBar(
          SnackBar(
            backgroundColor: AppTheme.stageGreen,
            content: Text(
              l10n?.urlImportSuccess(song.title) ??
                  'Successfully imported "${song.title}" to Repertoire!',
            ),
          ),
        );
      case LinkedSaveFailed(:final failure):
        final message = _failureMessage(l10n, failure);
        // In the window, where it stays; a snackbar would be hidden behind it.
        if (mounted) {
          setState(() {
            _isSaving = false;
            _urlError = message;
          });
        }
        // Under a dialog the window is out of sight: say it on top too.
        if (!open) {
          messenger.showSnackBar(
            SnackBar(
              backgroundColor: AppTheme.stageRed,
              content: Text(message),
            ),
          );
        }
      case LinkedSaveDismissed():
        if (mounted) setState(() => _isSaving = false);
    }
  }

  String _failureMessage(AppLocalizations? l10n, Failure failure) =>
      l10n == null ? failure.message : backendErrorMessage(l10n, failure);

  void _openUrlSongInEditor() {
    if (_urlConvertedSong == null) return;
    final song = _urlConvertedSong!;
    Navigator.of(context).pop();
    context.push('/repertoire/new', extra: song);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // GEMINI SCAN HANDLERS
  // ═══════════════════════════════════════════════════════════════════════════

  void _launchGeminiScanner(BuildContext context, {required bool isCamera}) {
    // Captured now: the sheet may be gone when the scan is ready.
    final sheet = context;
    final container = ProviderScope.containerOf(context);
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.maybeOf(context);
    final l10n = AppLocalizations.of(context);

    ScanFlowModal.show(
      context,
      onScoreExtracted: (Score score) => _saveScan(
        sheet: sheet,
        container: container,
        messenger: messenger,
        router: router,
        l10n: l10n,
        score: score,
      ),
    );

    final controller = ref.read(scanControllerProvider.notifier);
    if (isCamera) {
      controller.captureFromCamera();
    } else {
      controller.pickFromGallery();
    }
  }

  Future<void> _saveScan({
    required BuildContext sheet,
    required ProviderContainer container,
    required ScaffoldMessengerState messenger,
    required GoRouter? router,
    required AppLocalizations? l10n,
    required Score score,
  }) async {
    // Also removes a Retry left over from an earlier attempt.
    messenger.clearSnackBars();
    if (mounted) {
      setState(() {
        _isSaving = true;
        _scanError = null;
        _retryScan = null;
      });
    }
    Future<void> retry() => _saveScan(
      sheet: sheet,
      container: container,
      messenger: messenger,
      router: router,
      l10n: l10n,
      score: score,
    );

    final result = await saveLinkedSong(
      sheet,
      container,
      score.toSong(),
      scan: score,
    );
    final open = sheet.mounted && isRouteCurrent(sheet);
    switch (result) {
      case LinkedSaved(:final song):
        if (open && sheet.mounted) {
          Navigator.of(sheet).pop();
        } else if (mounted) {
          setState(() => _isSaving = false);
        }
        messenger.showSnackBar(
          SnackBar(
            backgroundColor: AppTheme.stageGreen,
            content: Text(
              l10n?.addedToRepertoireSuccess(song.title) ??
                  'Added "${song.title}" to Repertoire!',
            ),
          ),
        );
        if (open) router?.push('/repertoire/${song.id}');
      case LinkedSaveFailed(:final failure):
        final message = _failureMessage(l10n, failure);
        if (mounted) {
          setState(() {
            _isSaving = false;
            _scanError = message;
            _retryScan = retry;
          });
        }
        if (!open) showSaveFailure(messenger, l10n, message, retry);
      case LinkedSaveDismissed():
        if (mounted) setState(() => _isSaving = false);
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // TEXT & BACKUP IMPORT HANDLERS
  // ═══════════════════════════════════════════════════════════════════════════

  void _onTextChanged(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _parsedSongs = [];
        _textErrorMessage = null;
        _isJsonMode = false;
      });
      return;
    }

    try {
      final isJson = SongImportExportService.isJson(trimmed);
      final backup = SongImportExportService.parseBackup(trimmed);
      setState(() {
        _parsedSongs = backup.songs;
        _undatedSongs = backup.undated;
        _isJsonMode = isJson;
        _textErrorMessage = null;
      });
    } catch (e) {
      setState(() {
        _parsedSongs = [];
        _textErrorMessage = e.toString();
      });
    }
  }

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text != null && text.trim().isNotEmpty) {
        _textController.text = text;
        _onTextChanged(text);
      }
    } catch (_) {}
  }

  void _loadSampleTemplate() {
    _textController.text = _sampleLeadSheet.trim();
    _onTextChanged(_textController.text);
  }

  void _clearText() {
    _textController.clear();
    _onTextChanged('');
  }

  Future<void> _saveTextSongsToRepertoire() async {
    if (_parsedSongs.isEmpty || _isImportingText) return;

    setState(() {
      _isImportingText = true;
      _textErrorMessage = null;
    });
    final l10n = AppLocalizations.of(context);
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final songs = _parsedSongs;
    final undated = _undatedSongs;
    final container = ProviderScope.containerOf(context);
    // Keeps the auto-disposed notifier alive until every song is written.
    final listener = container.listen(repertoireProvider, (_, _) {});

    try {
      final approved = await _approveImport(
        songs,
        undated,
        container: container,
        messenger: scaffoldMessenger,
        l10n: l10n,
      );
      if (approved == null) {
        if (mounted) setState(() => _isImportingText = false);
        return;
      }
      final toWrite = approved.songs;
      final count = toWrite.length;
      final skipped = approved.skippedOthers == 0
          ? null
          : _strings(l10n).importSkippedOthers(approved.skippedOthers);
      final result = await container
          .read(repertoireProvider.notifier)
          .importSongs(toWrite);
      final open = mounted && isRouteCurrent(context);
      // Text changed while it was importing is not what was saved.
      bool unchanged() => identical(_parsedSongs, songs);
      if (result.failure case final failure?) {
        final reason = _failureMessage(l10n, failure);
        final message = [
          l10n?.partialImportError(result.saved, count, reason) ??
              'Saved ${result.saved} of $count songs. $reason',
          ?skipped,
        ].join(' ');
        if (mounted) {
          setState(() {
            _isImportingText = false;
            _textErrorMessage = message;
            // Keep only what is missing: a second import must not write the
            // saved ones again.
            if (result.saved > 0 && unchanged()) {
              _parsedSongs = result.unsaved;
              _undatedSongs = approved.undated;
              _textController.text =
                  SongImportExportService.exportRemainingToJson(
                    result.unsaved,
                    approved.undated,
                  );
            }
          });
        }
        if (!open) {
          scaffoldMessenger.showSnackBar(
            SnackBar(
              backgroundColor: AppTheme.stageRed,
              content: Text(message),
            ),
          );
        }
        return;
      }
      if (open && mounted) {
        Navigator.of(context).pop();
      } else if (mounted) {
        setState(() {
          _isImportingText = false;
          if (unchanged()) {
            _parsedSongs = [];
            _isJsonMode = false;
            _textController.clear();
          }
        });
      }
      final imported = count == 1
          ? _strings(l10n).importedSong(toWrite.first.title)
          : _strings(l10n).importedSongs(count);
      scaffoldMessenger.showSnackBar(
        SnackBar(
          backgroundColor: AppTheme.stageGreen,
          content: Text(
            skipped == null ? imported : '$imported. $skipped',
          ),
        ),
      );
    } finally {
      listener.close();
    }
  }

  static AppLocalizations _strings(AppLocalizations? l10n) =>
      l10n ?? lookupAppLocalizations(const Locale('en'));

  /// What of [songs] may be written, asking first when songs of mine are
  /// already stored. `null` when nothing may: cancelled, the window closed
  /// meanwhile, nothing left to import or a song could not be read.
  Future<({List<Song> songs, Set<Song> undated, int skippedOthers})?>
  _approveImport(
    List<Song> songs,
    Set<Song> undated, {
    required ProviderContainer container,
    required ScaffoldMessengerState messenger,
    required AppLocalizations? l10n,
  }) async {
    List<ImportEntry>? asked;
    var askedNotes = <String, NotesEffect>{};
    ImportChoice? choice;
    while (true) {
      final read = await _readImport(songs, container);
      if (!mounted || !_isStillOpen(context)) return null;
      final entries = read.entries;
      if (entries == null) {
        _stopImport(_failureMessage(l10n, read.failure!), messenger);
        return null;
      }
      final mine = [
        for (final e in entries)
          if (e.kind == ImportKind.mine) e,
      ];
      final others = [
        for (final e in entries)
          if (e.kind == ImportKind.viewOnly) e,
      ];
      final newCount = entries.length - mine.length - others.length;
      // Nothing changed since the question was shown: the answer holds.
      final answered =
          asked != null &&
          _sameStored(asked, entries) &&
          mapEquals(askedNotes, read.notes);
      if (answered || mine.isEmpty) {
        final written = [
          for (final e in entries)
            if (e.kind == ImportKind.isNew ||
                (e.kind == ImportKind.mine && choice == ImportChoice.replace))
              e,
        ];
        if (written.isEmpty) {
          if (others.isNotEmpty) {
            _stopImport(
              _strings(l10n).importNothingOthers(others.length),
              messenger,
            );
          }
          return null;
        }
        final toWrite = <Song>[];
        final stillUndated = Set<Song>.identity();
        for (final e in written) {
          final song = e.toWrite;
          toWrite.add(song);
          if (undated.contains(e.file)) stillUndated.add(song);
        }
        return (
          songs: toWrite,
          undated: stillUndated,
          skippedOthers: others.length,
        );
      }
      choice = await ImportConflictDialog.show(
        context,
        rows: [
          for (final e in mine)
            ImportConflictRow(
              title: e.stored!.song.title,
              deviceDate: e.stored!.song.updatedAt,
              fileDate: e.file.updatedAt,
              fileDated: !undated.contains(e.file),
              extraLines: [
                if (read.notes[e.stored!.song.id] == NotesEffect.setAside)
                  _strings(l10n).notesImportSetAside,
                if (read.notes[e.stored!.song.id] == NotesEffect.unknown)
                  _strings(l10n).notesImportUnread,
              ],
            ),
        ],
        others: [for (final e in others) e.stored!.song.title],
        newCount: newCount,
      );
      if (choice == null || !mounted || !_isStillOpen(context)) return null;
      asked = entries;
      askedNotes = read.notes;
    }
  }

  /// The songs of the file against what is stored now, not against the list,
  /// which can be old.
  Future<
    ({
      List<ImportEntry>? entries,
      Map<String, NotesEffect> notes,
      Failure? failure,
    })
  >
  _readImport(
    List<Song> songs,
    ProviderContainer container,
  ) async {
    final repository = container.read(songRepositoryProvider);
    final stored = <String, Song>{};
    Failure? failure;
    for (final song in songs) {
      (await repository.getSongById(song.id)).fold((f) {
        if (f.errorCode != BackendErrorCode.versionNotFound) failure = f;
      }, (found) => stored[song.id] = found);
      if (failure != null) {
        return (
          entries: null,
          notes: <String, NotesEffect>{},
          failure: failure,
        );
      }
    }
    final entries = SongImportExportService.sortImport(
      songs,
      stored,
      container.read(currentAccountIdProvider),
    );
    // What replacing each stored song of mine does to its saved notes.
    final scores = container.read(scoreRepositoryProvider);
    final notes = <String, NotesEffect>{};
    for (final e in entries) {
      if (e.kind != ImportKind.mine) continue;
      final before = e.stored!.song;
      notes[before.id] = (await readNotesEffect(
        scores,
        before: before,
        after: e.toWrite,
      )).effect;
    }
    return (entries: entries, notes: notes, failure: null);
  }

  /// Whether the stored songs, mine and of others, are those of the question.
  static bool _sameStored(List<ImportEntry> before, List<ImportEntry> after) {
    Map<String, StoredCopy> of(List<ImportEntry> entries, ImportKind kind) => {
      for (final e in entries)
        if (e.kind == kind) e.stored!.song.id: e.stored!,
    };
    return [ImportKind.mine, ImportKind.viewOnly].every(
      (kind) => mapEquals(of(before, kind), of(after, kind)),
    );
  }

  /// Unlike [isRouteCurrent], true under a dialog: the window is still there.
  static bool _isStillOpen(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null) return true;
    return route.isActive && _isStillOpen(route.navigator!.context);
  }

  /// Says why nothing was imported; the pasted text stays.
  void _stopImport(String message, ScaffoldMessengerState messenger) {
    setState(() => _textErrorMessage = message);
    // With large text the message starts below what shows of the window.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = _textErrorKey.currentContext;
      if (box != null) unawaited(Scrollable.ensureVisible(box));
    });
    if (!isRouteCurrent(context)) {
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: AppTheme.stageRed,
          content: Text(message),
        ),
      );
    }
  }

  void _openTextInEditor() {
    if (_parsedSongs.isEmpty) return;
    final firstSong = _parsedSongs.first;
    Navigator.of(context).pop();
    context.push('/repertoire/new', extra: firstSong);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // BUILD METHOD & VIEWS
  // ═══════════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final l10n = AppLocalizations.of(context);

    final bgColor = isDark ? AppTheme.slateBackground : AppTheme.pureWhiteSurface;
    final surfaceColor = isDark ? AppTheme.slateSurface : AppTheme.pearlSurfaceLight;
    final borderColor = isDark ? AppTheme.slateBorder : AppTheme.pearlBorder;
    final primaryTextColor = isDark ? AppTheme.textOffWhite : AppTheme.charcoalText;
    final mutedTextColor = isDark ? AppTheme.textMuted : AppTheme.charcoalMuted;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.92,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(
          top: BorderSide(color: borderColor, width: 1.5),
          left: BorderSide(color: borderColor, width: 1),
          right: BorderSide(color: borderColor, width: 1),
        ),
      ),
      child: Column(
        children: [
          // ── Grab Handle ──
          const SizedBox(height: 10),
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: borderColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),

          // ── Header Bar ──
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n?.addSongToRepertoire ?? 'Import Song / Lead Sheet',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: primaryTextColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n?.importByWebUrlSubtitle ??
                            'Import from web URL, Gemini sheet music scan, or paste',
                        style: TextStyle(
                          fontSize: 12,
                          color: mutedTextColor,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: l10n?.cancel ?? 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),

          // ── Mode Switcher (URL vs Gemini Scan vs Text) ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: SegmentedButton<SongImportTab>(
              segments: [
                ButtonSegment(
                  value: SongImportTab.url,
                  icon: const Icon(Icons.link, size: 18),
                  label: Text(l10n?.importTabUrl ?? 'By URL'),
                ),
                ButtonSegment(
                  value: SongImportTab.geminiScan,
                  icon: const Icon(Icons.document_scanner_outlined, size: 18),
                  label: Text(l10n?.importTabScan ?? 'Gemini Scan'),
                ),
                ButtonSegment(
                  value: SongImportTab.text,
                  icon: const Icon(Icons.content_paste_outlined, size: 18),
                  label: Text(l10n?.importTabText ?? 'Text / JSON'),
                ),
              ],
              selected: {_currentTab},
              onSelectionChanged: (vals) {
                setState(() => _currentTab = vals.first);
              },
            ),
          ),

          const Divider(height: 1),

          // ── Tab Body Content ──
          Expanded(
            child: switch (_currentTab) {
              SongImportTab.url => _buildUrlImportView(
                  surfaceColor,
                  borderColor,
                  primaryTextColor,
                  mutedTextColor,
                  isDark,
                ),
              SongImportTab.geminiScan => _buildGeminiScanView(
                  surfaceColor,
                  borderColor,
                  primaryTextColor,
                  mutedTextColor,
                ),
              SongImportTab.text => _buildTextImportView(
                  surfaceColor,
                  borderColor,
                  primaryTextColor,
                  mutedTextColor,
                  isDark,
                  l10n,
                ),
            },
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // TAB 1: URL IMPORT VIEW
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildUrlImportView(
    Color surfaceColor,
    Color borderColor,
    Color primaryTextColor,
    Color mutedTextColor,
    bool isDark,
  ) {
    final l10n = AppLocalizations.of(context);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Provider tags
        Row(
          children: [
            _buildProviderChip('Cifra Club', isActive: true),
            const SizedBox(width: 8),
            _buildProviderChip('LaCuerda', isActive: true),
          ],
        ),
        const SizedBox(height: 12),

        // URL Input
        TextField(
          key: const ValueKey('song_import_url_field'),
          controller: _urlController,
          style: TextStyle(fontSize: 14, color: primaryTextColor),
          decoration: InputDecoration(
            labelText: l10n?.urlInputLabel ?? 'Full Song URL or Slug',
            hintText: l10n?.urlInputHint ?? 'e.g. cifraclub.com/... or lacuerda.net/...',
            prefixIcon: const Icon(Icons.link, color: AppTheme.stageAmber),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.content_paste, size: 20),
                  tooltip: l10n?.pasteFromClipboard ?? 'Paste from clipboard',
                  onPressed: _pasteUrlFromClipboard,
                ),
                if (_urlController.text.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.clear, size: 20),
                    tooltip: l10n?.clear ?? 'Clear',
                    onPressed: () {
                      _urlController.clear();
                      setState(() {
                        _urlParsedSong = null;
                        _urlConvertedSong = null;
                        _urlError = null;
                      });
                    },
                  ),
              ],
            ),
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (_) => _fetchFromUrl(),
        ),

        const SizedBox(height: 12),

        // Fetch Button
        FilledButton.icon(
          key: const ValueKey('fetch_url_btn'),
          onPressed: _isFetchingUrl || _isSaving ? null : _fetchFromUrl,
          style: FilledButton.styleFrom(
            backgroundColor: AppTheme.stageAmber,
            foregroundColor: AppTheme.obsidianText,
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
          icon: _isFetchingUrl
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.obsidianText,
                  ),
                )
              : const Icon(Icons.cloud_download_outlined),
          label: Text(
            _isFetchingUrl
                ? (l10n?.fetchingSong ?? 'Fetching Song & Chords...')
                : (l10n?.fetchSong ?? 'Fetch & Preview Song'),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
        ),

        const SizedBox(height: 16),

        // Error message if any
        if (_urlError != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.stageRed.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppTheme.stageRed.withValues(alpha: 0.4)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: AppTheme.stageRed, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _urlError!,
                    style: const TextStyle(fontSize: 13, color: AppTheme.stageRed),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],

        // Fetched Preview Card
        if (_urlConvertedSong != null && _urlParsedSong != null) ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: surfaceColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.stageAmber.withValues(alpha: 0.5), width: 1.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _urlParsedSong!.title,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: primaryTextColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _urlParsedSong!.artist,
                            style: const TextStyle(
                              fontSize: 14,
                              color: AppTheme.stageAmber,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppTheme.stageGreen.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: AppTheme.stageGreen),
                      ),
                      child: const Text(
                        'Ready to Import',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.stageGreen,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Badges: Provider, Key, Tempo, Tuning, Capo
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _buildMetaChip(_urlParsedSong!.provider.displayName),
                    _buildMetaChip('Key: ${_urlParsedSong!.key}'),
                    if (_urlParsedSong!.bpm != null)
                      _buildMetaChip('${_urlParsedSong!.bpm} BPM'),
                    _buildMetaChip('Tuning: ${_urlParsedSong!.tuning}'),
                    if (_urlParsedSong!.capo > 0)
                      _buildMetaChip('Capo: ${_urlParsedSong!.capo}'),
                    _buildMetaChip(
                      l10n?.sectionsCount(_urlParsedSong!.sections.length) ??
                          '${_urlParsedSong!.sections.length} Sections',
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Chords used list
                Text(
                  l10n?.chordsUsedCount(_urlParsedSong!.chordsUsed.length) ??
                      'Chords used: ${_urlParsedSong!.chordsUsed.join(" • ")}',
                  style: TextStyle(fontSize: 12, color: mutedTextColor),
                ),
                const SizedBox(height: 16),

                // Actions: Save vs Open in Editor
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: primaryTextColor,
                          side: BorderSide(color: borderColor),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: const Icon(Icons.edit_note, size: 18),
                        label: Text(l10n?.openInEditor ?? 'Edit First'),
                        onPressed: _isSaving ? null : _openUrlSongInEditor,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        key: const ValueKey('save_url_song_btn'),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.stageGreen,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: const Icon(Icons.check, size: 18),
                        label: Text(
                          l10n?.addToRepertoire ?? 'Save to Repertoire',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        onPressed: _isSaving ? null : _saveUrlSongToRepertoire,
                      ),
                    ),
                  ],
                ),
                if (_isSaving) ...[
                  const SizedBox(height: 12),
                  _buildSavingProgress(l10n),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // TAB 2: GEMINI SCAN VIEW
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildGeminiScanView(
    Color surfaceColor,
    Color borderColor,
    Color primaryTextColor,
    Color mutedTextColor,
  ) {
    final l10n = AppLocalizations.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: BattutaBrand.of(context).wash(
                  BattutaBrand.of(context).info,
                ),
                shape: BoxShape.circle,
                border: Border.all(color: AppTheme.stageBlue.withValues(alpha: 0.5), width: 2),
              ),
              child: const Icon(
                Icons.document_scanner,
                size: 52,
                color: AppTheme.stageBlue,
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            l10n?.scanWithGemini ?? 'Read Sheet Music with Gemini AI',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: primaryTextColor,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            l10n?.fullSheetDesc ??
                'Photograph a physical sheet music page or chord chart. Gemini Optical Music Recognition (OMR) transcribes the staves, chords, and lyrics directly into your library.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, height: 1.4, color: mutedTextColor),
          ),
          const SizedBox(height: 28),

          if (_isSaving) ...[
            _buildSavingProgress(l10n),
            const SizedBox(height: 12),
          ],
          if (_scanError != null) ...[
            Text(
              _scanError!,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: AppTheme.stageRed),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('retry_scan_save_btn'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 44),
              ),
              icon: const Icon(Icons.refresh),
              label: Text(l10n?.retry ?? 'Retry'),
              onPressed: _retryScan,
            ),
            const SizedBox(height: 12),
          ],

          FilledButton.icon(
            key: const ValueKey('gemini_scan_camera_btn'),
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.stageAmber,
              foregroundColor: AppTheme.obsidianText,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            icon: const Icon(Icons.camera_alt_outlined),
            label: Text(
              l10n?.scanCameraAction ?? 'Capture with Camera',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            onPressed: _isSaving
                ? null
                : () => _launchGeminiScanner(context, isCamera: true),
          ),
          const SizedBox(height: 12),

          OutlinedButton.icon(
            key: const ValueKey('gemini_scan_gallery_btn'),
            style: OutlinedButton.styleFrom(
              foregroundColor: primaryTextColor,
              side: BorderSide(color: borderColor),
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(
              l10n?.scanGalleryAction ?? 'Select from Photo Library',
              style: const TextStyle(fontSize: 14),
            ),
            onPressed: _isSaving
                ? null
                : () => _launchGeminiScanner(context, isCamera: false),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // TAB 3: TEXT / JSON IMPORT VIEW
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildTextImportView(
    Color surfaceColor,
    Color borderColor,
    Color primaryTextColor,
    Color mutedTextColor,
    bool isDark,
    AppLocalizations? l10n,
  ) {
    return Column(
      children: [
        // Action toolbar
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.stageAmber,
                    side: const BorderSide(color: AppTheme.stageAmber),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                  label: Text(l10n?.pasteFromClipboard ?? 'Paste Clipboard'),
                  onPressed: _pasteFromClipboard,
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: primaryTextColor,
                    side: BorderSide(color: borderColor),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: Text(l10n?.loadSample ?? 'Load Sample'),
                  onPressed: _loadSampleTemplate,
                ),
                const SizedBox(width: 8),
                if (_textController.text.isNotEmpty)
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: AppTheme.stageRed),
                    icon: const Icon(Icons.clear, size: 18),
                    label: Text(l10n?.clear ?? 'Clear'),
                    onPressed: _clearText,
                  ),
              ],
            ),
          ),
        ),

        // Text area
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Container(
                height: 180,
                decoration: BoxDecoration(
                  color: surfaceColor,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: borderColor),
                ),
                padding: const EdgeInsets.all(12),
                child: TextField(
                  key: const ValueKey('song_import_text_field'),
                  controller: _textController,
                  maxLines: null,
                  expands: true,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    height: 1.45,
                    color: primaryTextColor,
                  ),
                  decoration: InputDecoration.collapsed(
                    hintText:
                        'Paste lead sheet or JSON here...\n\nExample:\n// Title: Amazing Grace\n// Verse 1\n[G]Amazing grace how [C]sweet...',
                    hintStyle: TextStyle(
                      fontFamily: 'monospace',
                      color: isDark ? AppTheme.textDim : AppTheme.charcoalDim,
                    ),
                  ),
                  onChanged: _onTextChanged,
                ),
              ),

              const SizedBox(height: 12),

              if (_parsedSongs.isNotEmpty) ...[
                Row(
                  children: [
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: _isJsonMode
                              ? AppTheme.stageBlue.withValues(alpha: 0.2)
                              : AppTheme.stageAmber.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: _isJsonMode ? AppTheme.stageBlue : AppTheme.stageAmber,
                            width: 1,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _isJsonMode ? Icons.data_object : Icons.music_note,
                              size: 15,
                              color: _isJsonMode ? AppTheme.stageBlue : AppTheme.stageAmber,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _isJsonMode
                                    ? 'JSON Backup (${_parsedSongs.length} ${_parsedSongs.length == 1 ? "song" : "songs"})'
                                    : 'Plain Text Lead Sheet (with // comments)',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: _isJsonMode ? AppTheme.stageBlue : AppTheme.stageAmber,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],

              if (_textErrorMessage != null)
                Container(
                  key: _textErrorKey,
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.stageRed.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.stageRed.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.error_outline, color: AppTheme.stageRed, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _textErrorMessage!,
                          style: const TextStyle(fontSize: 13, color: AppTheme.stageRed),
                        ),
                      ),
                    ],
                  ),
                ),

              if (_parsedSongs.isEmpty && _textErrorMessage == null)
                _buildInstructionsCard(surfaceColor, borderColor, primaryTextColor, mutedTextColor),

              if (_parsedSongs.isNotEmpty)
                ..._parsedSongs.map((song) => _buildSongPreviewCard(
                      song,
                      surfaceColor,
                      borderColor,
                      primaryTextColor,
                      mutedTextColor,
                      isDark,
                    )),
            ],
          ),
        ),

        // Text Action Buttons
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            border: Border(top: BorderSide(color: borderColor)),
          ),
          child: SafeArea(
            top: false,
            // Import goes to its own line when the three do not fit.
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                runSpacing: 8,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: primaryTextColor,
                          side: BorderSide(color: borderColor),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        ),
                        child: Text(l10n?.cancel ?? 'Cancel'),
                      ),
                      if (_parsedSongs.length == 1)
                        OutlinedButton.icon(
                          onPressed: _openTextInEditor,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.stageAmber,
                            side: const BorderSide(color: AppTheme.stageAmber),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          ),
                          icon: const Icon(Icons.edit_note, size: 18),
                          label: Text(l10n?.openInEditor ?? 'Open in Editor'),
                        ),
                    ],
                  ),
                  FilledButton.icon(
                    onPressed: _parsedSongs.isEmpty || _isImportingText ? null : _saveTextSongsToRepertoire,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.stageAmber,
                      foregroundColor: AppTheme.obsidianText,
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    ),
                    icon: _isImportingText
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.obsidianText),
                          )
                        : const Icon(Icons.check, size: 18),
                    label: Text(
                      l10n?.importSongCount(_parsedSongs.length) ??
                          (_parsedSongs.length > 1
                              ? 'Import All (${_parsedSongs.length})'
                              : 'Import Song'),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // HELPER WIDGETS
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildSavingProgress(AppLocalizations? l10n) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      const SizedBox(width: 12),
      Flexible(
        child: Text(l10n?.addingToRepertoire ?? 'Adding to your repertoire…'),
      ),
    ],
  );

  Widget _buildProviderChip(String name, {required bool isActive, String? label}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: isActive
            ? AppTheme.stageGreen.withValues(alpha: 0.15)
            : AppTheme.slateBorder.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: isActive ? AppTheme.stageGreen : AppTheme.textMuted.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isActive ? Icons.check_circle : Icons.schedule,
            size: 14,
            color: isActive ? AppTheme.stageGreen : AppTheme.textMuted,
          ),
          const SizedBox(width: 6),
          Text(
            label != null ? '$name ($label)' : name,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isActive ? AppTheme.stageGreen : AppTheme.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetaChip(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppTheme.stageAmber.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppTheme.stageAmber.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: AppTheme.stageAmber,
        ),
      ),
    );
  }

  Widget _buildInstructionsCard(
    Color surfaceColor,
    Color borderColor,
    Color primaryTextColor,
    Color mutedTextColor,
  ) {
    final l10n = AppLocalizations.of(context);
    final isEs = l10n?.localeName.startsWith('es') ?? false;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.lightbulb_outline, size: 20, color: AppTheme.stageAmber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n?.textImportHeader ?? 'How to Format Your Lead Sheet',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: primaryTextColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildBulletItem(
            isEs ? 'Dividir secciones:' : 'Section dividers:',
            isEs
                ? 'Usa // Verso 1, // Coro, // Puente para separar secciones.'
                : 'Use // Verse 1, // Chorus, // Bridge to split sections.',
            primaryTextColor,
            mutedTextColor,
          ),
          const SizedBox(height: 8),
          _buildBulletItem(
            isEs ? 'Acordes y letra:' : 'Chords & lyrics:',
            isEs
                ? 'ChordPro [G]Sublime [C]gracia o acordes sobre la letra.'
                : 'ChordPro [G]Amazing [C]grace or standard chord lines.',
            primaryTextColor,
            mutedTextColor,
          ),
          const SizedBox(height: 8),
          _buildBulletItem(
            isEs ? 'Respaldos JSON:' : 'JSON backups:',
            isEs
                ? 'Pega archivos JSON exportados para restaurar repertorios completos al instante.'
                : 'Paste complete exported JSON repertoire files for instant restore.',
            primaryTextColor,
            mutedTextColor,
          ),
        ],
      ),
    );
  }

  Widget _buildBulletItem(
    String boldPrefix,
    String text,
    Color primaryTextColor,
    Color mutedTextColor,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('• ', style: TextStyle(color: AppTheme.stageAmber, fontWeight: FontWeight.bold)),
        Expanded(
          child: RichText(
            text: TextSpan(
              style: TextStyle(fontSize: 12.5, height: 1.4, color: mutedTextColor),
              children: [
                TextSpan(
                  text: '$boldPrefix ',
                  style: TextStyle(fontWeight: FontWeight.bold, color: primaryTextColor),
                ),
                TextSpan(text: text),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSongPreviewCard(
    Song song,
    Color surfaceColor,
    Color borderColor,
    Color primaryTextColor,
    Color mutedTextColor,
    bool isDark,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  song.title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: primaryTextColor,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppTheme.stageAmber.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Key: ${song.key}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.stageAmber,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            song.artist,
            style: TextStyle(fontSize: 13, color: mutedTextColor),
          ),
          const SizedBox(height: 8),
          Text(
            '${song.sections.length} ${song.sections.length == 1 ? "section" : "sections"} • ${song.tempo} BPM',
            style: TextStyle(fontSize: 12, color: mutedTextColor),
          ),
        ],
      ),
    );
  }
}
