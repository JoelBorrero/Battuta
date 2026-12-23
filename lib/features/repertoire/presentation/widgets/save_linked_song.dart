/// Battuta — the one way a scanned or imported song is saved.
library;

import 'package:battuta/app/localization/backend_error_messages.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/scanner/presentation/providers/scan_controller.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/sharing/presentation/widgets/song_link_sheet.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What became of a [saveLinkedSong].
sealed class LinkedSave {
  const LinkedSave();
}

class LinkedSaved extends LinkedSave {
  const LinkedSaved(this.song);
  final Song song;
}

class LinkedSaveFailed extends LinkedSave {
  const LinkedSaveFailed(this.failure);
  final Failure failure;
}

/// The user dismissed the "which song is it?" question.
class LinkedSaveDismissed extends LinkedSave {
  const LinkedSaveDismissed();
}

/// Links [song] to an existing one (asking with [context] while it is on
/// screen) and saves it. Finishes even if the widget that asked is closed
/// meanwhile, which is why it works on the [container] and not on a `ref`.
///
/// Pass [scan] for a scanned song. A scan is only ever a new song: if its id
/// is stored already, nothing is written over it (it may have been edited).
Future<LinkedSave> saveLinkedSong(
  BuildContext context,
  ProviderContainer container,
  Song song, {
  Score? scan,
}) async {
  // The repertoire is auto-disposed: without a listener its notifier can die
  // in the middle of the save.
  final listener = container.listen(repertoireProvider, (_, _) {});
  final repository = container.read(songRepositoryProvider);

  /// The outcome if the scan must not be written, else `null`.
  Future<LinkedSave?> alreadyStored() async {
    if (scan == null) return null;
    return (await repository.getSongById(song.id)).fold(
      (failure) => failure.errorCode == BackendErrorCode.versionNotFound
          ? null
          : LinkedSaveFailed(failure),
      LinkedSaved.new,
    );
  }

  LinkedSave finish(LinkedSave result) {
    if (scan != null && result is LinkedSaved) {
      container.read(scanControllerProvider.notifier).forgetSaved(scan);
    }
    return result;
  }

  try {
    if (await alreadyStored() case final result?) return finish(result);
    // Without a context to ask with, it is saved as a new song.
    final linked = context.mounted
        ? await linkSongBeforeSave(context, container, song)
        : song;
    if (linked == null) return const LinkedSaveDismissed();
    // Again: the question may have stayed open for a while.
    if (await alreadyStored() case final result?) return finish(result);
    final failure = await container
        .read(repertoireProvider.notifier)
        .addSong(linked);
    return finish(
      failure == null ? LinkedSaved(linked) : LinkedSaveFailed(failure),
    );
  } finally {
    listener.close();
  }
}

/// Whether [context] is still on screen and nothing was opened over it, so it
/// is safe to navigate from it.
bool isRouteCurrent(BuildContext context) {
  if (!context.mounted) return false;
  final route = ModalRoute.of(context);
  if (route == null) return true;
  // A dialog on the root navigator covers the route that holds this one's
  // navigator, not this one.
  return route.isCurrent && isRouteCurrent(route.navigator!.context);
}

/// The failed save of a scan, with a way to try the same scan again.
void showSaveFailure(
  ScaffoldMessengerState messenger,
  AppLocalizations? l10n,
  String message,
  VoidCallback retry,
) {
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      showCloseIcon: true,
      // With an action it would stay, and hold back every later message.
      persist: false,
      duration: const Duration(seconds: 30),
      action: SnackBarAction(label: l10n?.retry ?? 'Retry', onPressed: retry),
    ),
  );
}

/// Saves a scan made from a page: says it is being added, then calls
/// [onSaved], or shows why it failed.
Future<void> saveScannedScore(
  BuildContext context, {
  required ProviderContainer container,
  required ScaffoldMessengerState messenger,
  required AppLocalizations? l10n,
  required Score score,
  required void Function(Song song) onSaved,
}) async {
  // Also removes a Retry left over from an earlier attempt.
  messenger
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(l10n?.addingToRepertoire ?? 'Adding to your repertoire…'),
        duration: const Duration(minutes: 1),
      ),
    );
  final result = await saveLinkedSong(
    context,
    container,
    score.toSong(),
    scan: score,
  );
  messenger.clearSnackBars();
  switch (result) {
    case LinkedSaved(:final song):
      onSaved(song);
    case LinkedSaveFailed(:final failure):
      showSaveFailure(
        messenger,
        l10n,
        l10n == null ? failure.message : backendErrorMessage(l10n, failure),
        () => saveScannedScore(
          context,
          container: container,
          messenger: messenger,
          l10n: l10n,
          score: score,
          onSaved: onSaved,
        ),
      );
    case LinkedSaveDismissed():
      break;
  }
}
