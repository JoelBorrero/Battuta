---
status: done
commit: 985cfdd (part 1), (this commit) (part 2)
base_sha: dc45a79
rounds: 2 of 3, each part
---
# 034: Signing out when the account no longer exists

**Goal:** A sync never deletes songs because the account is gone, and the user is signed out and told why, only when it is certain.

## What changed
- **Sync (part 1).** It checks that the account exists and is active before it claims, sends or removes anything, before it writes
  downloaded rows and before each removal. An edit made meanwhile keeps its song.
- **Sign-out (part 2).** Only on proof: my profile has no row **and** the server answers `user_not_found` for my valid token. Offline,
  slow or odd answers keep the session. Songs, setlists and notes stay on the device.
- **Messages.** "This account no longer exists…" and "Your session ended. Sign in again." on the welcome and sign-in pages.
- After "Continue offline", the session-ended message never interrupts: it waits until the user is back on the starting screen with
  nothing open on top and no Live session.
- A server that never answers delays the coordinator and the first sync by 10 seconds at most.
- A rename being sent when the account is deactivated keeps the new title; a sharing change made after a refused share is kept.

## Decisions
- The owner chose to sign out, and to show the session-ended message (2026-12-22).
- Until a sync connects, songs made before signing in stay unclaimed: they can't be shared yet.

## Deferred
- See `backlog.md` "From 034".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1976 passed, 9 skipped. `test/integration/` on the local Supabase stack: 71 passed, with a
deleted user giving exactly `user_not_found`. Not run on a device.
