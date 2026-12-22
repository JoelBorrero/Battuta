---
status: done
commit: (this commit)
base_sha: 6585105
rounds: 1 of 3
---
# 027: Silent failures and wrong saves

**Goal:** No scan or notation save overwrites a stored song with a poorer copy, and a failed save is never reported as a
success.

## What changed
- **The notation editor is a preview.** Save is gone and a permanent notice (en/es) says changes to the notes aren't saved
  yet. Save never stored a note edit; it wrote a rebuilt song without lyrics, rehearsal notes, chord lengths, extensions
  or custom labels over the original. Viewing, playback and export are unchanged.
- **A saved scan is not offered again.** Before, saving the same scan later overwrote the song and any edits made since. A
  scan whose song is already stored is opened, not rewritten.
- **Failed writes revert only their own song.** Add, update and delete no longer restore the whole list, so other
  changes stay on screen. A song that is already gone does not come back.
- **No false success.** The repertoire page, scanner page and import window show the failure and stay where they are. A
  partial text import says how many songs were saved.
- **Scans from the import window are kept.** Saving goes through `saveLinkedSong`, which finishes even if the sheet or
  page is closed. A failed scan save offers Retry.

## Decisions
- Stop the data loss now and store notation for real in a later task, because using the `scores` table safely needs more
  (see `backlog.md` "Store notation for real").
- Closing a sheet during a save is made harmless instead of being blocked.
- JSON import still replaces a song with the same id; that is an open owner question.

## Deferred
- Songs already damaged by the old notation Save can't be repaired.
- See `backlog.md` "From 027".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1546 passed, 9 skipped. Not tried on a device.
