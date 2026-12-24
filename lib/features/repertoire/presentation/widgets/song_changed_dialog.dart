/// Battuta — What a save says when the stored song got something newer.
library;

import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

/// What saving a song does to its saved notes.
enum NotesEffect {
  /// Notes that fit go on fitting, or there are none.
  kept,

  /// Notes that fit stop fitting.
  setAside,

  /// Notes that fit go on fitting while a transposition moves the key, so they
  /// stay at the old pitch unless they are moved too.
  stays,

  /// The notes couldn't be read.
  unknown,
}

/// The answer to a question a save asks.
enum SaveChoice { cancel, save, moveNotes, openNotes }

/// What a question says about [notes], `null` when there is nothing to say.
String? notesEffectText(AppLocalizations l10n, NotesEffect notes) =>
    switch (notes) {
      NotesEffect.kept => null,
      NotesEffect.setAside => l10n.notesSetAsideBody,
      NotesEffect.stays => l10n.notesStayBody,
      NotesEffect.unknown => l10n.notesUnreadBody,
    };

/// Asks whether to replace the stored song with the one on screen. Dismissing
/// the question is cancelling it.
Future<bool> askReplaceSong(BuildContext context) async =>
    await askReplaceSongOverNotes(context) == SaveChoice.save;

/// [askReplaceSong] when the save also does something to the saved [notes]:
/// the one question covers both. [canMove] offers to move them too.
Future<SaveChoice> askReplaceSongOverNotes(
  BuildContext context, {
  NotesEffect notes = NotesEffect.kept,
  bool canMove = false,
}) {
  final l10n = _l10n(context);
  return askSaveQuestion(
    context,
    title: l10n.songChangedTitle,
    body: notesEffectText(l10n, notes),
    saveLabel: l10n.songChangedReplace,
    canMove: canMove,
  );
}

/// A question with Cancel and [saveLabel], and before them "Move the notes
/// too" when [canMove], or [openLabel] to open what is stored instead.
Future<SaveChoice> askSaveQuestion(
  BuildContext context, {
  required String title,
  required String saveLabel,
  String? body,
  bool canMove = false,
  String? openLabel,
  ValueChanged<ModalRoute<Object?>>? onShown,
}) async {
  final choice = await showDialog<SaveChoice>(
    context: context,
    builder: (context) {
      // For a caller that may have to take the question off the screen.
      onShown?.call(ModalRoute.of(context)!);
      return _SaveRefusedDialog(
        message: title,
        body: body,
        replaceLabel: saveLabel,
        canMove: canMove,
        openLabel: openLabel,
      );
    },
  );
  return choice ?? SaveChoice.cancel;
}

/// Says why nothing was saved, over the sheet that stays open.
Future<void> showSaveRefused(BuildContext context, String message) =>
    showDialog<void>(
      context: context,
      builder: (_) => _SaveRefusedDialog(message: message),
    );

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));

class _SaveRefusedDialog extends StatelessWidget {
  const _SaveRefusedDialog({
    required this.message,
    this.body,
    this.replaceLabel,
    this.canMove = false,
    this.openLabel,
  });

  final String message;
  final String? body;
  final bool canMove;
  final String? openLabel;

  /// `null` when Cancel is the only choice.
  final String? replaceLabel;

  @override
  Widget build(BuildContext context) {
    const minTarget = Size(44, 44);
    final replaceLabel = this.replaceLabel;
    return AlertDialog(
      scrollable: true,
      actionsOverflowButtonSpacing: 8,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(message),
      content: body == null ? null : Text(body!),
      actions: [
        if (canMove)
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: minTarget),
            onPressed: () => Navigator.of(context).pop(SaveChoice.moveNotes),
            child: Text(_l10n(context).notesMoveToo),
          ),
        if (openLabel case final label?)
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: minTarget),
            onPressed: () => Navigator.of(context).pop(SaveChoice.openNotes),
            child: Text(label),
          ),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: BattutaBrand.of(context).ink,
            minimumSize: minTarget,
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(_l10n(context).cancel),
        ),
        if (replaceLabel != null)
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: minTarget),
            onPressed: () => Navigator.of(context).pop(SaveChoice.save),
            child: Text(replaceLabel),
          ),
      ],
    );
  }
}
