---
status: done
commit: (this commit)
base_sha: a5298f1
rounds: 1 of 3
---
# 030: Keep the Live chart in place

**Goal:** The chart stays where the musician was when the screen changes shape, and followers see where a paused director
moves it.

## What changed
- **Rotating or resizing keeps the place.** The chart returns to the same section and the same point inside it, on a
  height or width change and across the 840 pt layout with the setlist outline. Playback goes on without a jump.
- **A paused director's drag reaches followers.** When the chart comes to rest after a drag or fling, its place is sent
  once. A follower's own drag, or a device that isn't hosting, sends nothing.
- **A resize never interrupts a drag in progress.** If the kept section no longer exists, the chart goes to the current one.
- **Eleven unused strings** from the old Live screen are gone.

## Decisions
- While a chart is being dragged or flung, the motion wins over keeping the place.
- Next turning primary a few seconds early, and the reading line near the top, stay as they are: the timing is right.

## Deferred
- See `backlog.md` "From 030".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1604 passed, 9 skipped. Not run on a device.
