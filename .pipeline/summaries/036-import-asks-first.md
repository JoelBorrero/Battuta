---
status: done
commit: (this commit)
base_sha: 833fece
rounds: 1 of 3
---
# 036: Importing a backup asks first

**Goal:** Importing a JSON backup never replaces a stored song without asking, and the question shows which copy is newer.

## What changed
- **One question per import**, only when songs of mine are already here. It lists each one with both dates and marks the newer.
  Cancel writes nothing; "Import only the new ones" leaves mine alone; Replace does both.
- **Songs that belong to someone else** are never replaced; the message says how many were skipped.
- If a listed song changes while the question is open, it is asked again with the new data.
- **Dates.** A pulled song keeps the time it was edited, not the server's. Backups are written in UTC; an older backup, without a
  time zone, is marked "Newer" only beyond 26 hours.
- **Copy JSON** gives the stored song, not the transposed preview.

## Decisions
- The owner chose to be asked (2026-12-22). Defaults of the plan, not confirmed yet: songs of others are skipped, not copied; the
  third button stays.
- Each row of the question takes extra lines, for the notes of 032 part 2.

## Deferred
- See `backlog.md` "From 036".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1790 passed, 9 skipped. The reviewer imported 781 random files against a real
database, with syncs and refused writes in between, and found no stored song replaced without its question, apart from the narrow
overlap in the backlog. The Supabase integration test was **not run** (local stack stopped). Not run on a device.
