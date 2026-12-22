---
status: done
commit: (this commit)
base_sha: e09fdeb
rounds: 1 of 3
---
# 026: Live session fixes

**Goal:** Hosting, joining and performing a Live session hold up at a real gig: nothing old reappears, nothing is left
running, and followers always have the current set.

## What changed
- **Edits reach followers with the page closed.** While a set is being performed, the controller watches the plan itself.
  Editing a song or the setlist sends one new session and keeps the place.
- **No leftover "Now performing" card.** Joining another session, or deleting the performed setlist or song, removes it.
  A failed read or failed delete does not.
- **Overlapping Host, Join and Leave.** The newest action wins, and no server, socket or advertisement is left running,
  even when a close is slow. Leaving forgets the old set at once, so hosting again never sends it to new followers.
- **Coming back to the app.** Resuming on any tab shows the current address and QR and restarts a dead server on the same
  port, even with no Wi-Fi address yet. It never revives a session that was ended, and never restarts a server that
  still answers.
- **Screen stays awake.** The wake lock counts its holders, so closing the performance or follow page over the Live tab no
  longer lets the screen sleep. Leaving Live releases it.
- **Steadier tests.** The real-socket Live tests wait for conditions instead of fixed delays.

## Already correct, now covered by tests
- Hosting again and starting the set after hosting ended begins at the first song and section.

## Decisions
- "Stop hosting" still acts on one tap; whether it should ask is an open owner question.

## Deferred
- See `backlog.md` "From 026". Keeping the place on rotation and a paused drag are task 030.

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1582 passed, 9 skipped. The real-socket files passed three times in a row, and
480 random Host / Join / Leave / resume sequences ended correctly. Not run on a device: real network discovery, iOS lock
and unlock, and the real wake lock still need a check.
