---
status: done
commit: (this commit)
base_sha: 25049fd
rounds: 1 of 3
---
# 029: Smaller silent failures

**Goal:** A tap either does what it says or tells the user why it could not.

## What changed
- **The scanner crop runs.** The cropper gets a real temporary file, and its result replaces the picture. Cancelling keeps the
  whole picture, a real error is shown, and the temporary source file is always removed.
- **"Available after the next sync" explains itself.** Tapping it opens the song once a sync has stored it, even if another
  song failed to sync. Otherwise it says why: signed out, offline, failed, or no longer available.
- **Discover shows a failed load more** beside a working button, and a new search always frees the button.
- **A duplicate assignment says "That already exists."** in English and Spanish instead of a generic error.
- **Find cover leaves out the member who declined.**
- **Invite, Manage, See all and Next up say when they switch the active organization.** Leaving the page before the switch
  cancels it.

## Decisions
- The four organization buttons still switch the active organization, but now say so.
- On a desktop without a native cropper the whole picture is kept.

## Deferred
- See `backlog.md` "From 029".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1638 passed, 9 skipped. Not run on a device: the native crop screen and the
real secure storage still need a check.
