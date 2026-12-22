---
status: done
commit: (this commit)
base_sha: 20d77e8
rounds: 3 of 3
---
# 024: Followers perform in step with the director

**Goal:** When a director performs a set while hosting, every connected follower sees the same song and section and
scrolls with it.

## What changed
- **Protocol v2.** `live_frames.dart` defines `session` (setlist title, director name, song snapshots), `position`
  (song, cue, scrolling, speed, progress, finished, `seq`) and `cue` (the director's next label). The demo frames and
  `SyncCuePayload` are gone. A device on another version is listed but not joinable, and the Live tab shows "Update
  Battuta" when it receives other frames.
- **Song snapshots.** A follower sees charts it doesn't have, with its own text size and sharps/flats choice. Nothing is
  saved to its library. A malformed section is skipped; a missing song without a title shows "Song unavailable".
- **Follower view.** `/live/follow` opens by itself only when the Live tab is on top, never over the follower's own
  performance, a dialog or a sheet; the "On stage now" card is the other way in. It shows "Following <director>" and
  "Look around" / "Back to live". The follower has its own controller, so following never touches a local performance.
- **Keeping in step.** Progress is a fraction of the section, not pixels. The follower scrolls at the song's tempo and
  corrects itself only when it drifts by more than half a line. The director repeats its position every 2 s while
  scrolling.
- **Director.** Hosting and starting a set publishes every move, play/pause and speed change. The Live tab shows "Now
  performing: <setlist>" with "Open performance", which returns to the current place.
- **Starting a set.** Every Start button (Start card, Setlist detail, Song detail, service card) goes through
  `startPerformance` and begins at the first song and section, even after a set was ended early.
- **Late joiners and reconnects.** The last session, position and cue are sent on connect. When the director drops, the
  follower keeps the last state and shows "Director left".

## Decisions
- Starting a set always begins from the beginning; "Open performance" keeps the place (user decision).
- An edit during a set resends the whole session frame rather than one song.
- Followers can't ask the director to move; the demo request UI was removed.

## Deferred
- Device check with a real director and a second device; see `backlog.md` "From 024" for this and the known gaps.

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1512 passed, 9 skipped. The final version has not been run on devices. An
earlier version was checked with the Samsung as director and a Mac as a WebSocket client: frames arrived and progress
matched the tempo.
