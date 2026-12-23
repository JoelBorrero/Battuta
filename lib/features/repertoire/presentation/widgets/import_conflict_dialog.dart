/// Battuta — The question an import asks before it replaces stored songs.
library;

import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/features/repertoire/domain/services/song_import_export_service.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// What to import. Dismissing the question is cancelling it.
enum ImportChoice { onlyNew, replace }

/// A stored song of mine that the file has too.
class ImportConflictRow {
  const ImportConflictRow({
    required this.title,
    required this.deviceDate,
    required this.fileDate,
    this.fileDated = true,
    this.extraLines = const [],
  });

  final String title;
  final DateTime deviceDate;

  /// Without a time zone in the file it is not UTC.
  final DateTime fileDate;

  /// Whether the file had a date; [fileDate] means nothing otherwise.
  final bool fileDated;

  /// Anything else that replacing this song does.
  final List<String> extraLines;
}

class ImportConflictDialog extends StatelessWidget {
  const ImportConflictDialog({
    required this.rows,
    this.others = const [],
    this.newCount = 0,
    super.key,
  });

  final List<ImportConflictRow> rows;

  /// Titles of the songs that belong to someone else.
  final List<String> others;

  /// Songs of the file that are not stored here.
  final int newCount;

  /// Answers `null` when cancelled.
  static Future<ImportChoice?> show(
    BuildContext context, {
    required List<ImportConflictRow> rows,
    List<String> others = const [],
    int newCount = 0,
  }) => showDialog<ImportChoice>(
    context: context,
    builder: (_) =>
        ImportConflictDialog(rows: rows, others: others, newCount: newCount),
  );

  @override
  Widget build(BuildContext context) {
    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    final brand = BattutaBrand.of(context);
    final format = DateFormat.yMMMd(AppLocalizations.of(context)?.localeName)
        .add_jm();
    const minTarget = Size(44, 44);

    return AlertDialog(
      scrollable: true,
      actionsOverflowButtonSpacing: 8,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(l10n.importConflictTitle(rows.length)),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final row in rows) _row(row, l10n, brand, format),
            if (others.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                l10n.importOthersHeader,
                style: TextStyle(fontSize: 13, color: brand.inkMuted),
              ),
              for (final title in others)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: brand.ink,
            minimumSize: minTarget,
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        if (newCount > 0)
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: minTarget),
            onPressed: () => Navigator.of(context).pop(ImportChoice.onlyNew),
            child: Text(l10n.importOnlyNew(newCount)),
          ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: minTarget),
          onPressed: () => Navigator.of(context).pop(ImportChoice.replace),
          child: Text(l10n.importReplace),
        ),
      ],
    );
  }

  Widget _row(
    ImportConflictRow row,
    AppLocalizations l10n,
    BattutaBrand brand,
    DateFormat format,
  ) {
    final newer = SongImportExportService.newerCopy(
      device: row.deviceDate,
      file: row.fileDate,
      fileDated: row.fileDated,
    );
    String date(DateTime d) => format.format(d.toLocal());
    final style = TextStyle(fontSize: 13, color: brand.inkMuted);

    Widget copy(String text, {required bool isNewer}) => Wrap(
      spacing: 8,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(text, style: style),
        if (isNewer)
          Text(
            l10n.importNewer,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: brand.accentInk,
            ),
          ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(row.title, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          copy(
            l10n.importOnDevice(date(row.deviceDate)),
            isNewer: newer == NewerCopy.device,
          ),
          copy(
            row.fileDated
                ? l10n.importInFile(date(row.fileDate))
                : l10n.importInFileNoDate,
            isNewer: newer == NewerCopy.file,
          ),
          for (final line in row.extraLines) Text(line, style: style),
        ],
      ),
    );
  }
}
