---
status: done
commit: dd04086 (part 1), (this commit) (part 2)
base_sha: 22507df
rounds: part 1, 2 of 3; part 2, 1 of 3
---
# 039: The app notices quickly that it is offline

**Goal:** Without a connection, a sync or a refresh says "offline" in about a second, a slow connection that works keeps working, and nothing is lost or
sent twice.

## What changed
- **Limits (part 1).** Every request goes through `BackendHttpClient`: 8 s to connect, 15 s for a read or a sign-in renewal without a first byte, 30 s for
  other sign-in requests, 60 s for files. Only reads and renewals are repeated, once. Database writes are never repeated or cut.
- **Stopping (part 1).** A sync, a refresh and the account check stop at the first lost connection.
- **Coming back (part 1).** The app tries again quietly after 1, 2 and 4 s, once after 30 s when the server was silent, and when the connection returns.
  Nothing is tried in the background or after a sign-out.
- **Photos and logos (part 2).** A new file is deleted only when the server certainly refused the update.
- **Texts (part 2).** The offline text of the sync sheet is translated, and the snackbar fits at 320 pt with large text.

| Measured by the reviewers | Before | Now |
|---|---|---|
| A sync without a connection | about 7 s | 0.5 s |
| App start without a connection, two organizations | 43 s | 1 to 2 s |

## Decisions
- A sign-in renewal the server answers after more than 15 s fails; the app says offline and the session stays safe.
- With a server that stays silent, the app start still takes about 24 to 40 s until "offline".
- An unknown answer keeps the new photo: at worst an unused file.
- No migration, cloud change or new dependency.

## Deferred
- See `backlog.md` "From 039", with one question for the owner about database writes.

## Verification
`flutter analyze`: 0 issues. `flutter test`: 2501 passed, 9 skipped. `test/integration/` on the local Supabase stack: 82 passed. Not run on a device.
