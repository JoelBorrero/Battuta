---
status: done
commit: (this commit)
base_sha: 0dd5b9a
rounds: 1 of 3
---
# 028: Small screen fixes

**Goal:** Fix clear visual and usability defects that need no new screens, backend work or design decision.

## What changed
- **Readable titles.** Card titles in Discover, Recurring schedules, sharing and the player use the main text colour.
- **Organizations without a logo show their initials** instead of a music note.
- **Profile.** Instrument chips fit their text; the hint about deactivating the account points at the right menu.
- **Spanish menus.** The Repertoire and Song detail menus and their messages are translated.
- **Narrow screens and large text.** The Add chord dialog, the import window's text tab, the rhythm toolbar and the Settings
  sync card fit at 320 pt. The sync button goes below the text when there is no room beside it.
- **Notation editor on a short screen.** The instructions strip is hidden to give the staff more room; the "Preview only"
  notice always stays.
- **Song editor.** Delete targets on tags and chords are at least 44 pt, Duplicate and Copy from have different icons, and the
  tap-tempo dots go out when idle.
- **Setlist dates** show the year when it isn't the current one.

## Decisions
- The shared `titleSmall` style is unchanged, so small headings stay grey (owner question in the backlog).
- Instructions and the selected note's pitch are hidden only on short screens (owner question in the backlog).

## Deferred
- See `backlog.md` "From 028".

## Verification
`flutter analyze`: 0 issues. `flutter test`: 1681 passed, 9 skipped. Screens were rendered in light and dark, English and
Spanish, at 320, 390 and 1180 pt and checked by eye. Not run on a device.
