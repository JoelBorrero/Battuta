---
status: done
commit: b85a153 (part 1), (this commit) (part 2)
base_sha: dd04086
rounds: part 1, 2 of 3; part 2, 1 of 3
---
# 038: Song pages always show the current song and notes

**Goal:** An open song page follows the stored song, and nothing the user typed, saved or was promised goes missing without a word.

## What changed
- **Song page (part 1).** The page, the song editor and a one-song performance follow the stored song, whatever changes it. A failed read or a sign-out
  never takes a song off the screen, and another account never sees it. A transpose preview returns to 0, with a message, when the chart changes.
- **Performance (part 1).** Signing in keeps the place in a song whose old id is renamed. A hosted song ends when another account signs in.
- **Alignment sheet (part 1).** A sheet closed while its save runs comes back with the text if the save is refused or fails, only for its account.
- **Copies and texts (part 1).** An offline copy says when the notes are missing. Clearer texts for unreadable notes and two copies of the notes.
- **Notation editor (part 2).** Notes that can't be read can be replaced with new ones, after a question. Back twice leaves once. A save that lands after
  "Discard" says so.
- **Way back (part 2).** An invite opens once the editor is left, and Back from a song opened by the scanner or the inbox shows the session-ended message.

## Decisions
- Three defaults wait for the owner's confirmation: see `backlog.md` "From 038".
- The page remembers its song per open song, not per page: a second page on the same song still shows it, read-only, after a sign-out.
- No migration, cloud change or new dependency.

## Deferred
- See `backlog.md` "From 038".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 2457 passed, 9 skipped. `test/integration/` on the local Supabase stack: 82 passed. Not run on a device.
