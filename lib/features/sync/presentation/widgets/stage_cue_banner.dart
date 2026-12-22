/// Battuta — the director's queued "Next", shown to a musician who is looking
/// around instead of following.
///
/// Stage-ready: flush card surface with an amber 1.5px border and a one-shot
/// arrival flare, no Material elevation or ripple, flexible down to 320pt.
library;

import 'package:battuta/app/design_system/motion/pressable.dart';
import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/app/theme/battuta_tokens.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

class StageCueBanner extends StatelessWidget {
  const StageCueBanner({super.key, required this.label, this.onDismiss});

  /// What the director plays next ("Chorus", or the next song's title).
  final String label;

  /// Called when the banner is dismissed; no close button without it.
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final brand = BattutaBrand.of(context);

    // One-shot arrival flare: the surface starts as an amber wash and settles
    // onto the card colour. Finite, and instant under Reduce Motion.
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(begin: brand.accentWash, end: brand.card),
      duration: BattutaMotion.resolve(context, BattutaMotion.phrase),
      curve: BattutaMotion.downbeat,
      builder: (context, surface, child) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: surface,
          border: Border.all(color: brand.accent, width: 1.5),
          borderRadius: BattutaRadius.mdAll,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: child,
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: brand.accent,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (l10n?.liveDirectorNext ?? 'Director next').toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: brand.inkMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                  ),
                ),
                Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: brand.accentInk,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
          if (onDismiss != null) ...[
            const SizedBox(width: 8),
            BattutaPressable(
              key: const ValueKey('stage_cue_dismiss_button'),
              onTap: onDismiss,
              semanticLabel: MaterialLocalizations.of(context)
                  .closeButtonTooltip,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Icon(Icons.close, size: 20, color: brand.inkMuted),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
