---
status: done
commit: (this commit)
base_sha: 40eb191
rounds: 2 of 3
---
# 031: Late saves and stale lists

**Goal:** Things that finish late, or stay open for long, leave the screen right.

## What changed
- **Calendar.** Today and the list of services move on at midnight, on returning to the app, and on reopening the Calendar on
  another day. A day picked by hand stays while the Calendar is open.
- **Retry message.** It leaves by itself after 30 seconds, so later messages show. The scan sheet still offers the scan.
- **Late saves.** A save that ends while another scan dialog is open no longer closes it or opens a song behind it.
- **Import window left under a dialog.** It can be used again when its save ends. A refused save shows its error there, with
  Retry for a scan; what was saved is cleared, so a second tap can't write it again.
- **Partial import.** Only the songs that were not saved stay in the window, as JSON.
- **Song list.** A reload that overlaps a save, delete or import no longer loses the song or brings a deleted one back.

## Decisions
- `Repertoire` counts its own reads and reads again after a write that overlapped one. `state.isLoading` can't be used:
  assigning `state` clears it.
- `isRouteCurrent` also checks the routes that hold its navigator, up to the root.

## Deferred
- See `backlog.md` "From 031".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1705 passed, 9 skipped. The reviewer also ran saves, deletes, imports and reloads
in random order: the list matched the store unless the same song was written twice at once, which no screen offers. Not run
on a device.
