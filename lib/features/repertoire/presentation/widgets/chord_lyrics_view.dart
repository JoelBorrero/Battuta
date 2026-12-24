/// Battuta — Chord-Over-Lyrics Stage View Widget.
///
/// Renders song lyrics with chords floating directly over their corresponding
/// words in a stage-ready, high-contrast, responsive layout.
/// Also supports dedicated Lyrics Only and Chords Only stage display modes.
library;

import 'dart:async';

import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_lyric_line.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/entities/song_view_mode.dart';
import 'package:battuta/features/repertoire/domain/services/song_transposer.dart';
import 'package:battuta/features/repertoire/presentation/widgets/karaoke_chord_alignment_modal.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

export 'package:battuta/features/repertoire/domain/entities/song_view_mode.dart';

/// Where the section [id], at [position] when it was read, is in [sections];
/// `null` when it is gone or cannot be told apart.
int? alignedSectionIndex(List<SongSection> sections, String id, int position) {
  final matches = [
    for (final (i, s) in sections.indexed)
      if (s.id == id) i,
  ];
  if (matches.length <= 1) return matches.firstOrNull;
  return matches.contains(position) ? position : null;
}

/// Full lead-sheet view presenting song sections with selectable display modes:
/// - Both (Lyrics & Chords floating above words)
/// - Lyrics Only (Clean, distraction-free stage text for vocalists)
/// - Chords Only (Pure chord charts & progression blocks for instrumentalists)
class ChordLyricsView extends StatelessWidget {
  const ChordLyricsView({
    required this.song,
    required this.transpositionSemitones,
    this.viewMode = SongViewMode.both,
    this.chartTextScale = 1.0,
    this.preferSharps = true,
    super.key,
    this.onSaveAlignment,
    this.account,
  });

  /// The song being displayed.
  final Song song;

  /// Active transposition in semitones (-12 to +12).
  final int transpositionSemitones;

  /// Current display mode (both, lyricsOnly, or chordsOnly).
  final SongViewMode viewMode;

  /// Multiplier for chord and lyric text (the stage "chart text size").
  final double chartTextScale;

  /// Spelling of transposed notes: sharps (`true`) or flats (`false`).
  final bool preferSharps;

  /// Saves the aligned lyrics of the section at `position` in `song`, the one
  /// the editor was opened on, and answers whether it did: the editor closes
  /// only then.
  final Future<bool> Function(Song song, int position, String lyrics)?
  onSaveAlignment;

  /// The account signed in, or the last one that was: an editor opened under
  /// one account does not come back under another.
  final ValueGetter<String?>? account;

  /// The editor that is open over a page, completed when it closes.
  static final _openSheets = Expando<Future<void>>();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);

    if (song.sections.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            l10n?.noSectionsYet ?? 'This song has no sections yet.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (position, section) in song.sections.indexed)
          ChordSectionCard(
            key: ValueKey(section.id),
            section: section,
            transpositionSemitones: transpositionSemitones,
            viewMode: viewMode,
            chartTextScale: chartTextScale,
            preferSharps: preferSharps,
            // No editor when edits cannot be saved (e.g. while a transposition
            // is only being previewed), so nothing is silently discarded.
            onEditAlignment: onSaveAlignment == null
                ? null
                : () => _openAlignmentModal(context, position),
          ),
      ],
    );
  }

  void _openAlignmentModal(BuildContext context, int position) {
    // Kept for as long as the sheet may come back: this view may be gone by
    // then, and the song here reloaded or gone under it.
    final current = account;
    final opener = current?.call();
    _showAlignmentSheet(
      navigator: Navigator.of(context),
      page: ModalRoute.of(context)!,
      opened: song,
      position: position,
      save: onSaveAlignment!,
      mayComeBack: () => opener == null || current?.call() == opener,
    );
  }

  /// Opens the editor over [page]. A save that does not happen after the sheet
  /// was closed opens it again with what was typed, once no other editor is
  /// open, unless the page is gone or [mayComeBack] says no.
  static void _showAlignmentSheet({
    required NavigatorState navigator,
    required ModalRoute<Object?> page,
    required Song opened,
    required int position,
    required Future<bool> Function(Song song, int position, String lyrics) save,
    required bool Function() mayComeBack,
    String? draft,
  }) {
    var closed = false;

    Future<void> comeBack(String lyrics) async {
      while (_openSheets[page] != null) {
        await _openSheets[page];
      }
      if (!page.isActive || !mayComeBack()) return;
      _showAlignmentSheet(
        navigator: navigator,
        page: page,
        opened: opened,
        position: position,
        save: save,
        mayComeBack: mayComeBack,
        draft: lyrics,
      );
    }

    late final Future<void> sheet;
    sheet =
        showModalBottomSheet<void>(
          context: navigator.context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (sheetContext) => KaraokeChordAlignmentModal(
            song: opened,
            section: opened.sections[position],
            draft: draft,
            onSave: (lyrics) async {
              final saved = await save(opened, position, lyrics);
              if (!saved && closed) unawaited(comeBack(lyrics));
              return saved;
            },
          ),
        ).whenComplete(() {
          closed = true;
          if (identical(_openSheets[page], sheet)) _openSheets[page] = null;
        });
    _openSheets[page] = sheet;
  }
}

/// A flush, stage-ready card displaying a single song section. Public so the
/// live performance chart lays out the same cards.
class ChordSectionCard extends StatelessWidget {
  const ChordSectionCard({
    required this.section,
    required this.transpositionSemitones,
    required this.viewMode,
    required this.chartTextScale,
    required this.preferSharps,
    this.onEditAlignment,
    super.key,
  });

  final SongSection section;
  final int transpositionSemitones;
  final SongViewMode viewMode;
  final double chartTextScale;
  final bool preferSharps;
  final VoidCallback? onEditAlignment;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final l10n = AppLocalizations.of(context);

    // Transpose lyrics if transposed
    final effectiveLyrics =
        transpositionSemitones != 0 && section.lyrics != null
        ? SongTransposer.transposeChordProText(
            section.lyrics!,
            transpositionSemitones,
            preferSharps: preferSharps,
          )
        : (section.lyrics ?? '');

    // Transpose section chord cells if transposed
    final effectiveChords = transpositionSemitones != 0
        ? section.chords
              .map(
                (c) => SongTransposer.transposeChord(
                  c,
                  transpositionSemitones,
                  preferSharps: preferSharps,
                ),
              )
              .toList()
        : section.chords;

    final parsedLines = ChordLyricsParser.parse(effectiveLyrics);
    final hasLyricsContent =
        parsedLines.isNotEmpty &&
        parsedLines.any((l) => l.rawLyrics.isNotEmpty);

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isDark ? AppTheme.slateBorder : AppTheme.pearlBorder,
          width: 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Section Header ──
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          section.name,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      if (section.repeatCount > 1) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.amberAccent.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: AppTheme.amberAccent.withValues(
                                alpha: 0.4,
                              ),
                            ),
                          ),
                          child: Text(
                            l10n?.repeatTimes(section.repeatCount) ??
                                'Repeat ${section.repeatCount}×',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.amberAccent,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // Karaoke / Align Chords Button (only in Both mode)
                if (viewMode == SongViewMode.both && onEditAlignment != null)
                  OutlinedButton.icon(
                    key: ValueKey('align_chords_btn_${section.id}'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      side: BorderSide(
                        color: AppTheme.amberAccent.withValues(alpha: 0.5),
                      ),
                    ),
                    icon: const Icon(
                      Icons.mic_external_on,
                      size: 15,
                      color: AppTheme.amberAccent,
                    ),
                    label: Text(
                      l10n?.alignChordsAction ?? 'Align Chords',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.amberAccent,
                      ),
                    ),
                    onPressed: onEditAlignment,
                  ),
              ],
            ),

            if (section.rehearsalNotes != null &&
                section.rehearsalNotes!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                section.rehearsalNotes!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],

            const SizedBox(height: 12),

            // ── Mode-Specific Body ──
            _ChartTextScale(
              scale: chartTextScale,
              child: Builder(
                builder: (context) => switch (viewMode) {
                  SongViewMode.lyricsOnly => _buildLyricsOnlyBody(
                    context,
                    parsedLines,
                    hasLyricsContent,
                    isDark,
                  ),
                  SongViewMode.chordsOnly => _buildChordsOnlyBody(
                    context,
                    effectiveChords,
                    effectiveLyrics,
                    isDark,
                  ),
                  _ => _buildBothBody(
                    context,
                    parsedLines,
                    effectiveChords,
                    isDark,
                  ),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Lyrics Only: Clean, legible stage text without chords ──
  Widget _buildLyricsOnlyBody(
    BuildContext context,
    List<ChordLyricLine> parsedLines,
    bool hasLyricsContent,
    bool isDark,
  ) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);

    if (!hasLyricsContent) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: isDark
              ? AppTheme.slateSurfaceLight
              : AppTheme.pearlSurfaceLight,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            const Icon(Icons.music_note, size: 18, color: AppTheme.amberAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n?.instrumentalSection ?? 'Instrumental (No lyrics)',
                style: TextStyle(
                  fontSize: 14,
                  fontStyle: FontStyle.italic,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in parsedLines)
          if (line.rawLyrics.isEmpty)
            const SizedBox(height: 12)
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3.0),
              child: Text(
                line.rawLyrics,
                style: TextStyle(
                  fontSize: 17,
                  height: 1.5,
                  fontWeight: FontWeight.w500,
                  color: isDark ? AppTheme.textOffWhite : AppTheme.charcoalText,
                ),
              ),
            ),
      ],
    );
  }

  // ── Chords Only: Pure chord progression blocks without lyrics ──
  Widget _buildChordsOnlyBody(
    BuildContext context,
    List<ChordCell> effectiveChords,
    String effectiveLyrics,
    bool isDark,
  ) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);

    // Prefer structured chord progression cells
    if (effectiveChords.isNotEmpty) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final chord in effectiveChords)
            _ChordBlockCard(
              chordLabel: chord.displayLabel,
              beats: chord.beats,
              isDark: isDark,
            ),
        ],
      );
    }

    // Fallback: extracted bracket chords from lyrics
    final extractedChords = ChordLyricsParser.extractChords(effectiveLyrics);
    if (extractedChords.isNotEmpty) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final chord in extractedChords)
            _ChordBlockCard(chordLabel: chord, beats: null, isDark: isDark),
        ],
      );
    }

    // No chords found
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.slateSurfaceLight : AppTheme.pearlSurfaceLight,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.music_off,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n?.noChordsForSection ?? 'No chords entered for this section.',
              style: TextStyle(
                fontSize: 14,
                fontStyle: FontStyle.italic,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Both: Interactive Chords floating over words ──
  Widget _buildBothBody(
    BuildContext context,
    List<ChordLyricLine> parsedLines,
    List<ChordCell> effectiveChords,
    bool isDark,
  ) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final hasContent = parsedLines.isNotEmpty;

    if (!hasContent) {
      // If lyrics are absent but section has chords, display chord progression
      if (effectiveChords.isNotEmpty) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final chord in effectiveChords)
                  _ChordBlockCard(
                    chordLabel: chord.displayLabel,
                    beats: chord.beats,
                    isDark: isDark,
                  ),
              ],
            ),
          ],
        );
      }

      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: isDark
              ? AppTheme.slateSurfaceLight
              : AppTheme.pearlSurfaceLight,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Column(
            children: [
              Icon(
                Icons.queue_music,
                size: 32,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n?.noLyricsForSection ??
                    'No lyrics or chord alignment for this section yet.',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (onEditAlignment != null) ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(l10n?.alignChordsAction ?? 'Align Chords'),
                  onPressed: onEditAlignment,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final hasAnyChordInLyrics = parsedLines.any((l) => l.hasChords);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!hasAnyChordInLyrics && effectiveChords.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final chord in effectiveChords)
                _ChordBlockCard(
                  chordLabel: chord.displayLabel,
                  beats: chord.beats,
                  isDark: isDark,
                ),
            ],
          ),
          const SizedBox(height: 14),
        ],
        for (var i = 0; i < parsedLines.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          _ChordLyricLineRow(line: parsedLines[i]),
        ],
      ],
    );
  }
}

/// Displays a high-contrast chord badge for chords-only view.
class _ChordBlockCard extends StatelessWidget {
  const _ChordBlockCard({
    required this.chordLabel,
    this.beats,
    required this.isDark,
  });

  final String chordLabel;
  final int? beats;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.slateSurfaceLight : AppTheme.pearlSurfaceLight,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: AppTheme.amberAccent.withValues(alpha: 0.5),
          width: 1.5,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            chordLabel,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: AppTheme.amberAccent,
            ),
          ),
          if (beats != null) ...[
            const SizedBox(height: 2),
            Text(
              l10n?.beatsCount(beats!) ?? '$beats beats',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Renders a single lyric line with responsive word-wrapped chords.
class _ChordLyricLineRow extends StatelessWidget {
  const _ChordLyricLineRow({required this.line});

  final ChordLyricLine line;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    if (line.tokens.isEmpty) {
      return const SizedBox(height: 10);
    }

    final hasAnyChordInLine = line.hasChords;

    return Wrap(
      spacing: 0,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        for (final token in line.tokens)
          _ChordWordPair(
            token: token,
            reserveChordSpace: hasAnyChordInLine,
            isDark: isDark,
          ),
      ],
    );
  }
}

/// Displays an individual word/syllable and its attached chord floating above.
class _ChordWordPair extends StatelessWidget {
  const _ChordWordPair({
    required this.token,
    required this.reserveChordSpace,
    required this.isDark,
  });

  final ChordLyricToken token;
  final bool reserveChordSpace;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final chord = token.chord?.trim();
    final hasChord = chord != null && chord.isNotEmpty;

    return Padding(
      padding: EdgeInsets.only(right: token.trailingSpace ? 6.0 : 0.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Chord floating above
          if (reserveChordSpace)
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(20),
              child: hasChord
                  ? Text(
                      chord,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.amberAccent,
                        letterSpacing: 0.5,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),

          // Lyric word below
          Text(
            token.word,
            style: TextStyle(
              fontSize: 16,
              height: 1.25,
              fontWeight: FontWeight.w500,
              color: isDark ? AppTheme.textOffWhite : AppTheme.charcoalText,
            ),
          ),
        ],
      ),
    );
  }
}

/// Scales the chart's chord and lyric text by [scale] on top of the system
/// text scale.
class _ChartTextScale extends StatelessWidget {
  const _ChartTextScale({required this.scale, required this.child});

  final double scale;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (scale == 1.0) return child;
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        textScaler: TextScaler.linear(media.textScaler.scale(1) * scale),
      ),
      child: child,
    );
  }
}
