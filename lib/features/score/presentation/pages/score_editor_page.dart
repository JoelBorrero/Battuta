/// Battuta — Score & Musical Notation Editor Page.
///
/// An interactive sheet music editor combining [StaffCanvas] with vertical
/// drag-and-snap pitch manipulation and [RhythmToolbar] for rhythm assignment.
///
/// The editor opens the song's saved notes, or the notes of its chords, and
/// stores them only on Save, which never replaces anything the user has not
/// seen without asking.
library;

import 'dart:async';

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/widgets/notes_warnings.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_changed_dialog.dart';
import 'package:battuta/features/score/domain/entities/pitch.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/features/score/presentation/providers/rhythm_editor_controller.dart';
import 'package:battuta/features/score/presentation/rendering/rendered_note_box.dart';
import 'package:battuta/features/score/presentation/services/score_preview_player.dart';
import 'package:battuta/features/score/presentation/services/tone_synthesizer.dart';
import 'package:battuta/features/score/presentation/widgets/rhythm_toolbar.dart';
import 'package:battuta/features/score/presentation/widgets/score_playback_bar.dart';
import 'package:battuta/features/score/presentation/widgets/staff_canvas.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Lets the route ask the open editor before navigation takes it away: a tab
/// or a link leaves it without passing through its [PopScope].
final notationLeaveProvider = Provider((ref) => NotationLeaveGuard());

class NotationLeaveGuard {
  /// Set by the open editor. `true` when it may be left.
  Future<bool> Function()? confirm;

  /// Whether the editor on screen has unsaved notes.
  bool Function()? unsaved;

  bool get holdsEdits => unsaved?.call() ?? false;

  Future<bool> canLeave() async => await confirm?.call() ?? true;
}

/// The song and its notes as read together, or why they weren't.
sealed class _Read {}

class _Found extends _Read {
  _Found(this.song, this.notes);

  final Song song;
  final SongNotes notes;
}

class _Gone extends _Read {}

class _Failed extends _Read {}

/// How long leaving waits for a save before it asks anyway.
const _saveWait = Duration(seconds: 5);

/// Full-screen interactive musical score & staff notation editor.
class ScoreEditorPage extends ConsumerStatefulWidget {
  const ScoreEditorPage({required this.songId, super.key, this.synthesizer});

  final String songId;
  final ToneSynthesizer? synthesizer;

  @override
  ConsumerState<ScoreEditorPage> createState() => _ScoreEditorPageState();
}

class _ScoreEditorPageState extends ConsumerState<ScoreEditorPage> {
  RhythmEditorController? _controller;
  ScorePreviewPlayer? _previewPlayer;
  ToneSynthesizer? _synthesizer;

  // What the editor opened, or last saved. A Save compares against it.
  Song? _song;
  NotesRevision? _revision;
  Map<String, Object?> _basis = const {};
  Score? _clean;
  String? _account;
  bool _mismatch = false;
  bool _mayBeMissing = false;

  bool _gone = false;
  bool _failed = false;
  bool _saving = false;

  /// Something changed while the screen couldn't follow it.
  bool _stale = false;

  /// The user chose to drop the edits: nothing is written any more.
  bool _left = false;
  Future<bool>? _leaving;

  /// The answer to the leave question, while it is on screen.
  Future<bool>? _discarding;

  /// What the save under way came to: `true` once written, `false` once it has
  /// something to say or ask.
  Completer<bool?>? _outcome;

  /// The questions on screen, so that none is stacked or left behind.
  ModalRoute<Object?>? _question;
  ModalRoute<Object?>? _leaveQuestion;
  int _reads = 0;
  StreamSubscription<SongNotes>? _changes;
  late final NotationLeaveGuard _guard;

  bool get _dirty => _controller != null && _controller!.state.score != _clean;

  AppLocalizations get _l10n =>
      AppLocalizations.of(context) ??
      lookupAppLocalizations(const Locale('en'));

  @override
  void initState() {
    super.initState();
    _guard = ref.read(notationLeaveProvider)
      ..confirm = _confirmLeave
      ..unsaved = _holdsEdits;
    // It also emits when nothing changed for this song: [_show] tells.
    _changes = ref
        .read(scoreRepositoryProvider)
        .watchNotes(widget.songId)
        .listen((_) => _refresh(), onError: (Object _) => _refresh());
    _refresh();
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    if (_guard.confirm == _confirmLeave) {
      _guard
        ..confirm = null
        ..unsaved = null;
    }
    final questions = [?_question, ?_leaveQuestion];
    if (questions.isNotEmpty) {
      // The navigator can't be changed while the tree is being taken apart.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => questions.forEach(_close),
      );
    }
    _previewPlayer?.removeListener(_onPreviewPlayerChanged);
    _previewPlayer?.dispose();
    _controller?.removeListener(_onControllerChanged);
    _controller?.dispose();
    if (widget.synthesizer == null) {
      _synthesizer?.dispose();
    }
    super.dispose();
  }

  Future<_Read> _read() async {
    final songs = ref.read(songRepositoryProvider);
    final scores = ref.read(scoreRepositoryProvider);
    // The id the song had last: the first sync may have renamed it.
    final read = await songs.getSongById(_song?.id ?? widget.songId);
    final song = read.toNullable();
    if (song == null) {
      final code = read.getLeft().toNullable()?.errorCode;
      return code == BackendErrorCode.versionNotFound ? _Gone() : _Failed();
    }
    return (await scores.getNotes(song.id))
        .fold((_) => _Failed(), (notes) => _Found(song, notes));
  }

  /// Follows the stored song and notes, unless there are edits on screen.
  Future<void> _refresh() async {
    if (!mounted) return;
    if (_saving || _dirty) {
      _stale = true;
      return;
    }
    _stale = false;
    final ticket = ++_reads;
    final read = await _read();
    if (!mounted || ticket != _reads) return;
    if (_saving || _dirty) {
      _stale = true;
      return;
    }
    switch (read) {
      case _Found():
        _show(read);
      case _Gone():
        setState(() => _gone = true);
      // With something on screen it stays: a Save says what is wrong.
      case _Failed():
        setState(() => _failed = _controller == null);
    }
  }

  /// Puts what was read on screen, in place of whatever is there.
  void _show(_Found read) {
    final song = read.song;
    final stored = read.notes.stored;
    final fitted = stored == null ? null : fittedScore(song, stored.score);
    final score = fitted ?? song.toScore();
    setState(() {
      _song = song;
      _revision = stored?.revision;
      _basis = chordBasisOf(song);
      _account = ref.read(currentAccountIdProvider);
      _mismatch = stored != null && fitted == null;
      _mayBeMissing = read.notes.mayBeMissing;
      _gone = false;
      _failed = false;
      _clean = score;
      // The same notes keep their cursor and their playback.
      if (score != _controller?.state.score) _edit(score);
    });
  }

  void _edit(Score score) {
    final old = _controller;
    old?.removeListener(_onControllerChanged);
    old?.dispose();
    _controller = RhythmEditorController(initialScore: score)
      ..addListener(_onControllerChanged);
    final player = _previewPlayer;
    if (player == null) {
      _synthesizer ??= widget.synthesizer ?? ToneSynthesizer();
      _synthesizer!.preWarm();
      _previewPlayer = ScorePreviewPlayer(
        score: score,
        synthesizer: _synthesizer,
      )..addListener(_onPreviewPlayerChanged);
    } else {
      player
        ..stop()
        ..updateScore(score);
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _previewPlayer?.updateScore(_controller!.state.score);
    setState(() {});
    // The edits were undone: catch up with what arrived meanwhile.
    if (_stale && !_saving && !_dirty) _refresh();
  }

  /// Signed out, or another account, since the notes were opened.
  bool get _otherAccount =>
      _account != null && ref.read(currentAccountIdProvider) != _account;

  void _say(String message) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  bool _holdsEdits() => !_left && _dirty;

  /// Takes a question off the screen: its answer is then Cancel.
  void _close(ModalRoute<Object?> question) {
    if (question.isActive) question.navigator?.removeRoute(question);
  }

  void _settle(bool saved) {
    final outcome = _outcome;
    if (outcome != null && !outcome.isCompleted) outcome.complete(saved);
  }

  Future<void> _save() async {
    if (_saving || !_dirty) return;
    setState(() => _saving = true);
    _outcome = Completer<bool?>();
    try {
      await _saveAsking();
    } finally {
      _settle(false);
      if (mounted) {
        setState(() => _saving = false);
        if (_stale) await _refresh();
      }
    }
  }

  /// Saves the notes on screen, asking one question first when the save would
  /// replace or set aside something. Whatever changes meanwhile is read and
  /// asked about again.
  Future<void> _saveAsking() async {
    final scores = ref.read(scoreRepositoryProvider);
    var silentRetries = 0;
    while (true) {
      // Nothing of the song is read or written for another account.
      if (_otherAccount) return _say(_l10n.notationSaveOtherAccount);
      final read = await _read();
      // Left, or about to be: a late save writes nothing.
      if (!mounted || _left) return;
      // Behind the leave question nothing is asked or written.
      if (await _discarding ?? false) return;
      if (!mounted || _left) return;
      if (read is! _Found) {
        return _say(
          read is _Gone ? _l10n.notationSaveGone : _l10n.notationSaveUnread,
        );
      }
      if (_otherAccount) return _say(_l10n.notationSaveOtherAccount);
      final song = read.song;
      if (!song.isEditableBy(ref.read(currentAccountIdProvider))) {
        return _say(_l10n.backendErrorNotOwner);
      }
      final stored = read.notes.stored;
      final currentBasis = chordBasisOf(song);
      final chordsChanged = !sameChordBasis(currentBasis, _basis);
      final storedAside =
          stored != null && fittedScore(song, stored.score) == null;
      final question = stored?.revision != _revision
          ? NotesSaveQuestion.notesChanged
          : chordsChanged
          ? NotesSaveQuestion.chordsChanged
          : storedAside
          ? NotesSaveQuestion.replacesAsideNotes
          : null;
      if (question != null) {
        _settle(false);
        final choice = await askSaveNotes(
          context,
          question,
          chordsChanged: chordsChanged,
          hasStored: stored != null,
          storedAside: storedAside,
          hasCloudCopy: read.notes.cloud != null,
          onShown: (route) => _question = route,
        );
        _question = null;
        // What is written next is waited for again.
        _outcome = Completer<bool?>();
        if (!mounted || _left || choice == SaveChoice.cancel) return;
        if (choice == SaveChoice.openNotes) return _show(read);
        if (_otherAccount) return _say(_l10n.notationSaveOtherAccount);
      }

      final mine = _controller!.state.score;
      final result = await scores.saveNotes(
        song.id,
        mine,
        expected: stored?.revision,
        currentBasis: currentBasis,
        writtenFor: _basis,
      );
      if (!mounted) return;
      final failure = result.getLeft().toNullable();
      if (failure == null) {
        _revision = result.toNullable()!.revision;
        _clean = mine;
        _settle(true);
        // Nothing left to discard: the leave question is out of date.
        if (_leaveQuestion case final question?) _close(question);
        // What is shown after a save is what is stored.
        _stale = true;
        return _say(
          chordsChanged ? _l10n.notationSavedSetAside : _l10n.notationSaved,
        );
      }
      switch (failure.errorCode) {
        case BackendErrorCode.notesChanged || BackendErrorCode.chordsChanged
            when question != null || ++silentRetries < 3:
          continue;
        case BackendErrorCode.versionNotFound:
          return _say(_l10n.notationSaveGone);
        case BackendErrorCode.notOwner:
          return _say(_l10n.backendErrorNotOwner);
        default:
          return _say(_l10n.notationSaveFailed);
      }
    }
  }

  /// Whether the editor may be left, asking when that drops edits.
  Future<bool> _confirmLeave() async {
    if (!mounted || _left || !_dirty) return true;
    return _leaving ??= _askToLeave().whenComplete(() => _leaving = null);
  }

  Future<bool> _askToLeave() async {
    final question = _question;
    if (question != null) {
      _question = null;
      _close(question);
    } else if (_saving) {
      // Saved notes need no question. Anything else the save says or asks
      // stays on screen, and the user can leave again from there. A write that
      // never answers must not hold the user.
      final saved = await _outcome!.future.timeout(
        _saveWait,
        onTimeout: () => null,
      );
      if (!mounted) return true;
      if (saved == false) return false;
      if (!_dirty) return true;
    }
    final asking = _discarding = askDiscardNotes(
      context,
      onShown: (route) => _leaveQuestion = route,
    );
    final discard = await asking;
    _discarding = null;
    _leaveQuestion = null;
    if (discard && mounted) setState(() => _left = true);
    // It was taken off the screen if the edits have been saved meanwhile.
    return discard || !mounted || !_dirty;
  }

  void _onPreviewPlayerChanged() {
    if (mounted) {
      if (_previewPlayer != null && _previewPlayer!.isPlaying) {
        final cur = _previewPlayer!.currentCursor;
        if (cur != null && cur != _controller?.state.cursor) {
          _controller?.setCursor(
            sectionId: cur.sectionId,
            measureNumber: cur.measureNumber,
            eventIndex: cur.eventIndex,
          );
        }
      }
      setState(() {});
    }
  }

  void _onNoteTapped(RenderedNoteBox note) {
    // Audition sound on note tap
    _synthesizer?.playPitch(note.pitch);

    // Sync editing cursor
    _controller?.setCursor(
      sectionId: note.sectionId,
      measureNumber: note.measureNumber,
      eventIndex: note.eventIndex,
    );
  }

  void _onNotePitchChanged(
    String sectionId,
    int measureNumber,
    int eventIndex,
    Pitch newPitch,
  ) {
    final controller = _controller;
    if (controller == null) return;
    final score = controller.state.score;

    // Instant sound audition as note snaps to new pitch
    _synthesizer?.playPitch(newPitch);

    final updatedSections = score.sections.map((section) {
      if (section.id != sectionId) return section;

      final updatedMeasures = section.measures.map((measure) {
        if (measure.number != measureNumber) return measure;

        final updatedEvents = List.of(measure.events);
        if (eventIndex >= 0 && eventIndex < updatedEvents.length) {
          final oldEvent = updatedEvents[eventIndex];
          updatedEvents[eventIndex] = oldEvent.copyWith(pitch: newPitch);
        }

        return measure.copyWith(events: updatedEvents);
      }).toList();

      return section.copyWith(measures: updatedMeasures);
    }).toList();

    controller
      ..setScore(score.copyWith(sections: updatedSections))
      ..setCursor(
        sectionId: sectionId,
        measureNumber: measureNumber,
        eventIndex: eventIndex,
      );
  }

  /// The notice on one line; a tap shows all of it.
  Widget _buildNoticeLine(BuildContext context) {
    final brand = BattutaBrand.of(context);
    final text = _mismatch
        ? _l10n.notesMismatchBanner
        : _l10n.notesMayBeMissing;
    return Tooltip(
      key: const ValueKey('notation_notice_line'),
      message: text,
      triggerMode: TooltipTriggerMode.tap,
      showDuration: const Duration(seconds: 15),
      margin: const EdgeInsets.symmetric(horizontal: BattutaSpace.md),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.only(left: BattutaSpace.md),
          child: Row(
            children: [
              Icon(
                _mismatch ? Icons.music_off_outlined : Icons.info_outline,
                size: 18,
                color: brand.accentInk,
              ),
              const SizedBox(width: BattutaSpace.sm),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: brand.ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// What the user should know about the stored notes, `null` when nothing.
  Widget? _buildNotice(BuildContext context) {
    if (_mismatch) return const NotesMismatchBanner();
    if (!_mayBeMissing) return null;
    return Padding(
      padding: const EdgeInsets.only(bottom: BattutaSpace.sm),
      child: Text(
        _l10n.notesMayBeMissing,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: BattutaBrand.of(context).inkMuted),
      ),
    );
  }

  Widget _buildHintBanner(ThemeData theme) {
    final activeEvent = _controller?.state.activeEvent;
    final activeMeasure = _controller?.state.activeMeasure;

    final String infoText;
    if (activeEvent != null && activeMeasure != null) {
      final pitchText = activeEvent.pitch != null
          ? 'Pitch: ${activeEvent.pitch!.scientificNotation}'
          : (activeEvent.isRest ? 'Rest' : 'Note');
      final rhythmText = activeEvent.rhythmicValue.isUnassigned
          ? 'Unassigned rhythm'
          : '${activeEvent.rhythmicValue.name} (${activeEvent.rhythmicValue.ticks}t)';
      infoText =
          'Selected: M${activeMeasure.number} • $pitchText • $rhythmText. Drag noteheads vertically to change pitch (C4–B5), or tap toolbar to assign rhythm.';
    } else {
      infoText = 'Tap or drag any notehead to select. Drag noteheads vertically to change pitch (C4–B5). Use the toolbar below to assign rhythmic values.';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Row(
        children: [
          Icon(
            activeEvent != null ? Icons.music_note : Icons.touch_app,
            size: 18,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(infoText, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = _l10n;
    final account = ref.watch(currentAccountIdProvider);

    Widget message(Widget body) => Scaffold(
      appBar: AppBar(title: Text(l10n.scoreEditor)),
      body: Center(child: body),
    );

    if (_gone) return message(Text(l10n.songNotFound));
    if (_failed) {
      return message(
        SingleChildScrollView(
          padding: const EdgeInsets.all(BattutaSpace.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.notationLoadFailed, textAlign: TextAlign.center),
              const SizedBox(height: BattutaSpace.md),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: () {
                  setState(() => _failed = false);
                  _refresh();
                },
                child: Text(l10n.retry),
              ),
            ],
          ),
        ),
      );
    }
    final controller = _controller;
    if (controller == null) return message(const CircularProgressIndicator());

    // After a sign-out it stays on, to say why nothing can be saved.
    final canSave =
        _dirty && !_saving && (_otherAccount || _song!.isEditableBy(account));
    final notice = _buildNotice(context);
    return PopScope(
      canPop: _left || !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await _confirmLeave();
        if (!leave || !context.mounted) return;
        // Something else may have taken the page away meanwhile.
        if (ModalRoute.of(context)?.isCurrent ?? false) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('${controller.state.score.title} (Notation)'),
          actions: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: BattutaSpace.sm),
              child: FilledButton(
                key: const Key('notation_save_btn'),
                style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: canSave ? _save : null,
                child: Text(l10n.save),
              ),
            ),
          ],
        ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            // A phone held sideways: every point of height is the staff's.
            final short = constraints.maxHeight < 420;
            // The instructions are left out there, and sooner when there is a
            // notice to show.
            final hint = constraints.maxHeight >= (notice == null ? 420 : 640);
            final player = _previewPlayer == null
                ? null
                : ScorePlaybackBar(player: _previewPlayer!);
            return Column(
              children: [
                // Scrolls when large text would leave the staff no room.
                if (notice != null && !short)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * (hint ? 0.22 : 0.3),
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(
                        BattutaSpace.md,
                        BattutaSpace.sm,
                        BattutaSpace.md,
                        0,
                      ),
                      child: SizedBox(width: double.infinity, child: notice),
                    ),
                  ),

                // Dynamic Selected Note / Instructions Banner
                if (hint) _buildHintBanner(theme),

                // Audio Playback & Sound Control Bar, with the notice beside it
                // on a short screen.
                if (player != null)
                  if (notice != null && short)
                    Row(
                      children: [
                        Expanded(child: _buildNoticeLine(context)),
                        Flexible(child: player),
                      ],
                    )
                  else
                    player,

                // Staff Canvas
                Expanded(
                  child: StaffCanvas(
                    score: controller.state.score,
                    selectedCursor: controller.state.cursor,
                    onNotePitchChanged: _onNotePitchChanged,
                    onNoteTapped: _onNoteTapped,
                  ),
                ),

                // Rhythm Toolbar
                SafeArea(
                  top: false,
                  child: RhythmToolbar(controller: controller),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
