---
status: done
commit: (this commit)
base_sha: 14640bd
rounds: 2 of 3
---
# 033: Stop hosting, Undo in setlists, profile counts

**Goal:** Stopping a session asks first, a song removed from a setlist can be brought back, and the numbers on My profile are right.

## What changed
- **Stop hosting** shows the same question as End, even with nobody connected. The dialog closes by itself if that session ends,
  and can only end the session it was opened for.
- **Undo.** A song leaves the setlist at once, with Undo for 10 seconds. Several removals in a row share one Undo. The song comes
  back with its key, tempo and notes, in its place, and keeps any edit made meanwhile. A setlist deleted meanwhile is never
  created again.
- **Errors.** A failed edit to a setlist shows at once, also while Undo is on screen, and Undo stays available.
- **Setlist writes** go through one queue that reads the stored setlist first, so no edit undoes another one.
- **New ids** for songs, setlists and entries are UUIDs; the first sync no longer has to rename them. Old ids keep working.
- **My profile.** Upcoming covers all my organizations. Versions counts only my songs that reached the server.

## Decisions
- The owner chose: Stop asks first; removal is immediate with Undo; Upcoming covers all organizations; Versions counts only
  uploaded songs (2026-12-22).
- Defaults of the plan, not confirmed yet: 10 seconds for Undo; a song with unsent changes still counts in Versions; services I
  declined count in Upcoming, as in "My services".
- `SetlistsNotifier.updateSetlist` is gone: use `change` or `changeItems`.

## Deferred
- See `backlog.md` "From 033".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1760 passed, 9 skipped. The reviewer also ran edits, removals, Undo, deletes and
pulled changes in random order: no edit was lost and no setlist came back. The dialog and messages were rendered at 320 pt with
160% text, in light and dark, English and Spanish. Not run on a device.
