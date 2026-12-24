---
status: done
commit: f58f2fd (part 1), (this commit) (part 2)
base_sha: 267b5ff
rounds: 2 of 3, each part
---
# 037: Setlist entries never lose their song

**Goal:** An entry keeps the link to its song until the user removes the entry, or the server unlinks it because the song was deleted or
left the band.

## What changed
- **Sending (part 1).** A sync sends a link the cloud can hold, or leaves the link alone. It never sends an empty one, except for a personal
  entry whose song its owner made private: the server refuses anything else.
- **Receiving (part 1).** A device keeps the link the cloud has even when the song isn't on it, gets back links it had forgotten, and keeps the
  song it knows when the cloud's link was emptied.
- **Titles (part 1).** An entry keeps its title when its song is deleted or leaves the band before the first sync.
- **Repair (part 2).** A device that still knows a lost link puts it back in the cloud without an edit. It only fills an empty link, never gives a song
  another entry of the setlist has, and never beats an edit. Only the owner's or an administrator's device can do it.

## Decisions
- Entries whose song no device and no cloud row knows are not guessed by title: the user removes them and adds the song again.
- A song put back in the band returns to its old entries, if a device remembers the link. Not confirmed by the owner.
- No migration and no change to the cloud's permissions.

## Deferred
- See `backlog.md` "From 037".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 2218 passed, 9 skipped. `test/integration/` on the local Supabase stack: 82 passed. The reviewer's
simulation, with the previous sync code on one device, found no lost link, entry or edit. Not run on a device.
