---
status: done
commit: f10b54a (1a), 13de0f1 (1b), 267b5ff (2), (this commit) (3)
base_sha: 985cfdd
rounds: 3 of 3 at most, each part
---
# 032: Store notation edits for real

**Goal:** A user edits notes in the notation editor, saves, and finds them later on every device. Notes are never replaced without asking.

## What changed
- **Storage (1a).** Notes live only in the `scores` row, with the chords they were written for. Saving them never writes the song.
- **Sync (1b).** Notes go up only over the copy this device last saw. When two devices hold different notes, both are kept until the user chooses.
- **Showing them (2).** Song detail, PDF and MIDI use the stored notes when they fit the chords, and say so when they don't. Changing chords asks
  first; Transpose & save can move the notes too.
- **Saving them (3).** The notation editor has Save and no preview notice. It asks one question at most when the stored notes or the chords changed, or when
  the notes would replace others. Leaving with unsaved notes asks, by any way out, and waits for a save under way.

## Decisions
- The owner chose to warn and ask before replacing notes, to offer moving them on Transpose & save, and that JSON copies don't include them.
- With two copies undecided, Save writes only this device's one; the choice stays on Song detail.
- A router refresh that would go nowhere is skipped while the notation editor has unsaved notes.

## Deferred
- See `backlog.md` "From 032".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 2274 passed, 9 skipped. `test/integration/` on the local Supabase stack: 82 passed. The reviewer's
simulation of two devices lost no notes. Not run on a device.
