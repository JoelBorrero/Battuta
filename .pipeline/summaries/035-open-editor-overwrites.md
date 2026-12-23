---
status: done
commit: (this commit)
base_sha: f10b54a
rounds: 1 of 3
---
# 035: An open song page must not overwrite newer lyrics and chords

**Goal:** Saving from a page that was open while a sync brought newer lyrics or chords asks first, instead of replacing them.

## What changed
- **Song editor.** Save asks "This song changed since you opened it" when a newer change would be lost. Replace saves what is on
  screen; Cancel writes nothing and keeps everything typed.
- **Alignment sheet.** Only the new lyrics go onto the stored song. It asks when that section's lyrics changed, says so when the
  section is gone, and closes only once the save worked.
- **Transpose & save** transposes the stored song, with its newer lyrics, and asks when its chords, sections, key or time signature
  changed.
- Nobody is asked after a push, a rename by the first sync, a sharing change, or when both devices made the same edit.

## Decisions
- The check and the write share one transaction (`saveSongIfUnchanged`). Fields are compared one by one: a field counts only if
  the stored one changed since the page opened and the save would lose it.
- `askReplaceSong` is the one question of all three places; 032 part 2 adds its notes warning there and needs a song parameter.

## Deferred
- See `backlog.md` "From 035".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1919 passed, 9 skipped. The reviewer also ran 300 random sequences of syncs, edits and
answers through the real pages and database: no newer change was lost without its question. Not run on a device.
