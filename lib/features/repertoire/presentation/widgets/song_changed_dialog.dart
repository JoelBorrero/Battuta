/// Battuta — What a save says when the stored song got something newer.
library;

import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

/// Asks whether to replace the stored song with the one on screen. Dismissing
/// the question is cancelling it.
Future<bool> askReplaceSong(BuildContext context) async {
  final l10n = _l10n(context);
  final replace = await showDialog<bool>(
    context: context,
    builder: (_) => _SaveRefusedDialog(
      message: l10n.songChangedTitle,
      replaceLabel: l10n.songChangedReplace,
    ),
  );
  return replace ?? false;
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
  const _SaveRefusedDialog({required this.message, this.replaceLabel});

  final String message;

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
      actions: [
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
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(replaceLabel),
          ),
      ],
    );
  }
}
