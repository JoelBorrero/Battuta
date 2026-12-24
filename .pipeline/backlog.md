# Pipeline backlog

Deferred findings that must not be forgotten. When a task closes, add anything it deferred here; when an
item is fixed, delete it (the fixing task's summary records it).

## From 001: harden transposer
- Sharp/flat spelling on free-form keys: `b minor` +2 → `Db minor` instead of `C# minor`.
- Hand-built custom labels that only look root-prefixed (`Cat` with root `C` → `Dat`).
- Chords with two slashes (`C7sus4/Bb/D`).

## From 002: Supabase schema
Planned into a later slice:
- Deactivated users' email stays in `auth.users` (needs a server-side scrub job).
- Removed members can rejoin with a still-valid invite link (the username search now shows "previously declined"; re-inviting declined users is still allowed).

Small fixes, no slice yet:
- Old notifications stay after you're removed from an organization or demoted.
- Deactivated users can still read their own old notifications.
- The internal `battuta.silent` setting can be changed by a client through raw SQL.
- An assignment can be inserted with `responded_at` / `decline_reason` already set.
- Fork notification: `forked_by` may not resolve to a visible profile for the owner.
- A version switched organizations → public → organizations loses its repertoire rows until re-added.

Product / ops:
- Free plan quota values are placeholders.
- Signed-out viewers cannot see the author of a public song (profiles have no anon access).
- `auth.users` deletion was tested inside Postgres, not through the GoTrue admin API.

## From 003: org data layer
- Realtime arrays (e.g. `instruments`) have no integration test.
- A full A→B→A account round trip within one refresh can store B-token data under A.
- A row touched during a fetch and then deleted on the server with a missed delete event stays cached until
  the next refresh; the touched map grows if fetches always overlap.
- The realtime deactivation path in the coordinator does not check which account the error belongs to
  (the repository path does).
- One extra profile request per sign-in/session restore.

## From 004: song sync
- Sharing changes (label, visibility, shares) have no edit time: the device that syncs last wins.
- A refused share after a successful visibility update leaves the version `organizations` with only the
  accepted shares (no rollback).
- Organization setlists: an admin can set a far-future `edited_at` and always win over other admins (clamp on
  the server).
- A client can record fork lineage from any visible version without the `song_version_forked` notification
  (only `fork_song_version` notifies).
- Integration test "making a version private removes it from the member" failed once (not reproduced in 8
  runs): possible flake.

## From 005: auth gate and roster
- **Offline detection is slow:** postgrest retries every failed read 3 times (1 s + 2 s + 4 s), and
  supabase 2.16.5's `client.from()` ignores `PostgrestClientOptions.retryEnabled`/`retryCount` (only
  `client.rest.from()` honours them). An offline sync or refresh needs ~7 s per request to report `offline`, and
  macOS App Nap can stretch that a lot. Fix: route queries through `client.rest.from()` with a short retry
  policy, or upgrade supabase once `from()` honours the options. `cloud_sync_offline_test` has a 3-minute
  timeout because of this.
- `saveMember` is several writes, not a transaction: partial saves are explained to the user and retries re-read
  the roster, but a retry tapped before realtime delivers the earlier writes may be refused (nothing corrupts).
- Formatting-only churn remains in `song_editor_page.dart`, `supabase_auth_repository.dart`,
  `practice_player_bar.dart`, `supabase_cloud_sync_service.dart` (005 reformat slip).
- Spanish strings added in 005+ are not reviewed by a native speaker.
- The deferred deactivation-notice clear could, in theory, clear a brand-new notice with a synchronous guard
  (no realistic ordering found).

## From 006: calendar
- DST tests depend on the host time zone (a UTC CI would not catch a regression): run the team tests with
  `TZ=America/New_York` and `TZ=Europe/Madrid` in CI.
- Bi-weekly and monthly cadences need an anchor date on `recurring_schedules`.
- A schedule with `pattern = 'none'` would project a daily phantom occurrence.
- Alert dismissal ids repeat if the same member declines the same assignment again.

## From 007: invites and inbox
- Join confirmation says "Join this organization?" without the name: needs an RPC that returns the organization
  name (and maybe member count) for a token before joining.
- A cold-start link may arrive twice (engine route + `app_links`); joining is idempotent, but verify on a device.
- Notification taps go to the tab, not the item (calendar event not highlighted; merge → repertoire,
  archive → Roster until 008/009 add the screens).
- Revoke/expiry: no universal https links (no web domain yet).
- A token captured in offline mode stays in memory until dismissed, "Continue offline", sign-out or account
  switch (the join still asks for confirmation).

## From 008: org repertoire and admin tools
- **Product decision:** the Gemini API key (and so scanning) is admin-only via `isCurrentUserAdminProvider`; a
  plain member cannot scan into their own library.
- No realtime for `organization_repertoire` (not in the realtime publication; needs a migration). The cache
  refreshes on first watch, sign-in/resync and after the admin's own add/remove.
- The repertoire scope (My library / organization) is not persisted across restarts.
- Candidate search uses `id.in.(...)` with every version shared to the org (~200 shares approach URL limits;
  `version_shares` select capped at 1000 rows) and reads all pages eagerly: move to an RPC or view.

## From 009: song sharing
- Hard-coded English "(copy)" fallback label in `song_sharing_repository_impl.dart:146` (UI never reaches it).
- The "Owned by" banner says "another user" for versions opened from Discover (no owner name cached).
- A public version opened from Discover is removed by the next sync unless it is in reach (repertoire/setlists).

## From 010: song linking
- Attaching a version to a song id reveals that song's title/artist/creator (relaxed `song_versions` insert
  policy), and `move_version_to_song` tells whether a song id exists. Safe only while song ids stay unguessable
  and reach only people who can already see the song; revisit if ids are ever exposed more widely.
- Songs created by `find_or_create_song` whose first version push then fails stay as empty songs (reused on
  retry by the same key; no cleanup job).
- Version pushes through `find_or_create_song`, move and rename collision are covered only by the integration
  suite.

## Ops
- After a Docker Desktop restart the local stack can come back without `supabase_auth_Battuta`; `supabase status` then has no keys and every integration test is skipped. Fix: `supabase stop && supabase start`.

## From 011: profile view
- Admins cannot leave an organization from the app (they must give up admin rights first); the old roster
  self-card Leave item is gone. Revisit if admins should leave while another admin remains.
- Formatting churn: `test/features/auth/supabase_auth_repository_test.dart` was reflowed by `dart format`
  together with the new tests.

## From 012: profile photos
- Not tried on a device: "Take photo" (camera) and iOS. Choose → crop → save / replace / remove and the logo
  were verified on Android.
- A deactivated user's old photo object stays in Storage (unlinked, unguessable path); needs a server-side
  cleanup job (with the email scrub from 002).
- The logo folder check accepts any uuid text form (uppercase, braced), only under the admin's own
  organization.

## From 013: repertoire redesign
- Wide windows lost the one-tap import / scan icons (now in the ⋮ menu); show them in the search row at
  ≥ 480 pt if users miss them.

## From 015: setlist detail redesign
- `eventDate` is shown with `toLocal()`. If a date picker is added that stores a calendar day as UTC
  midnight, store it as local noon or a date-only value, or users west of UTC see the previous day.

## From 016: settings redesign
- Settings → Server shows "Configure Project URL & Anon Key" instead of the active server. The host is
  available through `SupabaseConfigService.getActiveUrl()` (`supabaseConfigServiceProvider`); add a small
  `FutureProvider` and show the host (or "Battuta cloud" for the default).
- No widget test covers the sync status card states (ready, syncing, last synced at, offline, error).
- The footer's "♪" (U+266A) relies on the platform font; consider an inline icon.

## From 017: stage preferences
- Stage preference reads run one after another; `Future.wait` would load them together.

## From 018: team and calendar redesign

## From 019: live redesign
- End duplicates "Stop Host Server" / "Disconnect"; keep one when the performance view lands.

## From 020: editor and scanner layout
- Tap tempo calls `DateTime.now()` directly; add a clock seam so the test can assert the exact BPM.

## From 021: audit of screens built on main against Battuta Screens
Effort: S small, M medium, L needs data / backend. Shared fixes first, they recur across screens.
- **Shared:** a banner + hanging-logo header and labelled 52 pt input fields recur across screens: build them once as
  shared widgets (M).
- **Welcome — needs redesign** (`welcome_page.dart`): 300 pt hero card with amber bars, mark tile and
  "BATTUTA" missing; left-aligned 32/800 title; 52 pt buttons pinned to the bottom (M).
- **Sign in — needs redesign** (`sign_in_page.dart`, `account_form.dart`): back-only header with a 30/800
  title and subtitle in the body; labels above 52 pt inputs; "Username or email" (needs username sign-in) and
  the "Server / Change" card (L); footer "New to Battuta? Create account" (S).
- **Create account — needs redesign** (same files): "Add a photo" step (M); labelled inputs; "Available" in
  green; password rule says 8 characters in the mockup, the code accepts 6 (decide); labels "Name" / "Email" (S).
- **Join — needs redesign** (`join_page.dart`): invite preview (organization banner and logo, inviter,
  counts, "Joining as", note) needs an invite-preview API (L); close (×) header, "Back to Battuta",
  full-width Join (S).
- **Inbox — minor** (`inbox_page.dart`, `invitation_card.dart`): updates as one bordered list with the
  organization in the meta line; invitation card with organization tile, inviter subtitle, equal-width
  buttons and "Join"; amber "Mark all as read"; uppercase section headers; "You are all caught up" footer (S–M).
- **Discover — minor** (`discover_page.dart`): filter pills (needs query
  support, M); "N PUBLIC SONGS" count; versions count and "Shared by" row; bordered "+" add tile (S).
- **Profile — minor** (`profile_page.dart`, `my_organizations_section.dart`): instrument chips
  lack icons (S); "ACTIVE" tag with the role in the subtitle; `InkWell` → `BattutaPressable`; `StageStatTile` /
  `StageGroup` (S).
- **Organization profile — needs redesign** (`organization_profile_page.dart`): banner with centred hanging
  logo and name and one "Manage" button; separate stat tiles ordered Members / Songs / Bands; Members section
  first with an "N more members" avatar stack; Next-up date tile with month on amber wash (M).
- **Organization settings — needs redesign** (`organization_settings_page.dart`): section headers; Invite
  People block with copy link / new link (repository already supports it, M); usage bars and renewal date
  (need backend data, L); Membership as a grouped list with "Members and roles" and a red "Leave" row;
  archive approvals with avatars, green "Approved", outlined "Approve archive" (S–M).
- **Recurring schedules — needs redesign** (`recurring_schedules_sheet.dart`): a full page with back instead
  of a bottom sheet (M); four short actions on one row; dashed hint
  footer and "· next N services" summary (S).
- **Repeating service form — needs redesign** (`service_form_dialog.dart`): full-screen form with Cancel /
  Create in the header and service type as pills instead of an `AlertDialog` (M); the Repeats card (Once /
  Weekly / Monthly, interval, weekday chips, monthly by weekday or date, lookahead, next-dates summary) needs
  data-model and backend work: schedules store only fixed patterns today (L); sentence-case copy and the
  footnote (S).

## From 022: find and join Live sessions
- (Fix only together with the Android ghost session in "From 026".) The device name can arrive after Host is
  tapped (profile loading); `ref.listen` updates the service but
  doesn't re-advertise, so the mDNS name / TXT `director` stay stale until the next host start. Re-call
  `advertise` while hosting (`live_sync_provider.dart`).
- Widget tests use real loopback sockets (need `runAsync` + pumps to drain close timers); a fake transport
  would make them faster.
- Automatic discovery fails on Wi-Fi that blocks multicast; Join by address is the fallback until 025.

## From 023: perform a whole setlist
- Widget tests can't catch device pace bugs (the Ahem font changes heights); re-time on a device after pace changes.

## From 024: followers perform with the director
- **Device check pending** (director + second device): the follower view opening on join, landing on the same line
  across screen sizes and fonts, "Director left" and reconnect catch-up, iOS host restart after suspension, wake lock on
  both devices.
- No size cap on the session frame; cap or chunk it if sets grow.
- A follow page left open after Leave would show a stale "Following" pill (unreachable today).
- `device_preferences_test` "a late load never overwrites a choice made while loading" and `team_page_test` (roster)
  each failed once in a full run and passed alone: timing flakes.

## From 027: silent failures and wrong saves
- Saving a second scan clears an earlier failed scan's Retry (`save_linked_song.dart:125`), so that scan must be
  photographed again. Close only the progress message, or keep failed scans until saved or dismissed.
- The provider listener in `saveLinkedSong` is not pinned by a test.
- Song editor saves without `coverImagePath`; pass `_originalSong?.coverImagePath` before covers get a screen.
- Scans keep only chords; their melody and lyrics are dropped (`Score.toSong()`).

## From 026: Live session fixes
- **Device check pending:** real Bonjour / Android NSD; on iOS, start from Setlist detail, lock for a minute, unlock, and
  see a follower reconnect; the wake lock when opening and closing the performance and follow pages.
- On Android, `bonsoir` ignores a stop that arrives before the system confirms the registration, so ending right after
  Host can leave a ghost session until the app closes. Wait for the "started" event before stopping.
- `beginPerforming` is accepted while a Leave is still closing (`live_sync_provider.dart:583`, unreachable today); return
  when `_teardowns > 0`, also in the `publish*` methods.
- A resume during a still-pending host start skips the server check (`live_sync_provider.dart:461`).
- `BonsoirSessionDiscovery.advertise` has no test on the real class; fake `BonsoirPlatformInterface.instance` (needs
  `bonsoir_platform_interface` as a dev dependency).
- The cancellation checks at `lan_websocket_sync_service.dart:200` and `live_sync_provider.dart:437` have no failing test.
- `live_session_page_test.dart:199`: restore `findsOneWidget` for STANDALONE after the wait.

## From 030: Live chart position
- **Device check pending:** rotate an iPad mid-song (playing, paused, mid-fling); narrow a macOS window mid-song; a follower
  watching a director who scrolls with a wheel.
- Clicking the scrollbar track is not tracked, so a later resize jumps back to the previous place
  (`performance_chart.dart:238-258, 360-383`). Track it, or keep nothing after such a move.
- A resize while a finger holds a caught fling drops that touch (`performance_chart.dart:241`); skip the restore while a
  pointer is down.
- A resize during a decelerating fling keeps the pixels, not the place (about one line); followers stay consistent.
- No test covers keeping the place after Next or after a drift correction, followed by a resize.

## From 029: smaller silent failures
- **Device check pending:** Scan → Staff Snippet → crop on iOS and Android (opens, cancel keeps the picture, the result
  replaces the preview); the organization buttons with the real Keychain / Keystore.
- Tapping a missing repertoire entry twice opens it twice (`org_repertoire_view.dart:79-93`). Ignore taps while a pull is
  running, and push only if the page is still on top.
- If the saved organization choice is slow or never loads, Invite / Manage / See all / Next up do nothing, and then can
  stack two sheets (`organization_profile_page.dart:47`). Add a 2 s timeout and ignore a second tap.
- The cropper's own output copy of the photo stays in the app's temporary folder (`image_capture_service.dart:100`); delete
  it after reading.
- A crop error is titled "Recognition Error"; the Android crop screen has an English title and an off-brand toolbar.
- "Crop System" does nothing on desktop; hide it there or add a cropper.
- The "my absences" header overflows by 7.5 px at 320 px in Spanish (`my_calendar_sections.dart:197`, older).

## From 028: small screen fixes
- **Owner question:** should small headings (Pending, Bands, My services) turn dark like the card titles?
- **Owner question:** on a phone held sideways the notation editor hides the instructions and the selected note's pitch and
  rhythm, and the staff lines still show only after scrolling. Is sideways use worth its own layout?
- The import window with large text: at 375x667 (es, 160%), 320x700 (en, 160%) and 320x568 (from 130%) the Import button is
  cut off at the bottom by about 20 pt, more at 320x568 with 160%. Its tab labels break inside words at 320 pt (older).
- Still English in Spanish: "(Notation)" title, "Measure #", the import badge and preview card, and the
  PDF share subject.

## From 031: late saves and stale lists
- On the Repertoire and scanner pages a failed scan's Retry can expire while a dialog covers the page; the scan is then only
  offered until another picture is taken. Needs a place to keep failed scans.
- The scanner page's success message has an action, so it never leaves (`scanner_page.dart:51`); nothing links to that page
  today.
- A write that ends with no listener, just after the list was rebuilt, can be missed until the next reload.

## From 033: Stop hosting, Undo in setlists, profile counts
- A follower who taps End reads "Everyone following this session will be disconnected", which is only true for the host.
- Removing a song from a setlist, or a failed setlist edit, clears queued messages, a failed scan's Retry among them (see "From 031").
- "Upcoming" on My profile keeps counting the old day if the page stays open across midnight.
- After a failed edit the message reads "Something went wrong" with Undo, without saying that Undo restores the song removed before.
- Undo tapped after signing out answers "This setlist no longer exists"; nothing is written.
- No test pins that a refused edit in one setlist keeps the Undo of another (`setlist_detail_page.dart:108,110`).
- **Owner, defaults to confirm:** 10 seconds for Undo; songs with unsent changes count in Versions; declined services count in Upcoming.

## From 036: importing a backup asks first
- A backup made before the first sign-in imports as duplicates: its songs still have the old ids.
- A song deleted by a sync while the question is open comes back, even after "Import only the new ones": leave out the listed songs
  for that answer (`song_import_modal.dart:542`).
- A sync that writes a song between the last check and the import is overwritten without a question. Do the last read and the writes
  in one transaction.
- The import window overflows at 320 pt with 160% text on screens 568 to 640 pt high (older).
- Tests: the "only the chords changed" test changes only the notes; nothing pins the comparison of view-only copies or the message for
  songs hidden on this device.
- Run `test/integration/song_sync_test.dart` on the local stack: the edit time of a pulled song is not proven end to end.
- **Owner, defaults to confirm:** songs of others in a backup are skipped, not offered as my own copies; "Import only the new ones" stays.

## From 035: open song pages
- After the alignment sheet's question or "section no longer exists", the song list is not reloaded, so reopening the song shows the
  older lyrics until the next sync (`song_detail_page.dart:177-186`). Nothing is lost.
- Swiping the alignment sheet away during a save that then fails loses what was typed in it.
- At 320 pt with 160% text the section card header (`chord_lyrics_view.dart:195`) and the alignment sheet's Cancel/Save row overflow
  (older).
- Tests: nothing pins the artist comparison, the `canEditTitleBy` guard (`song_repository.dart:49-51`), the names copied after "Move to
  another song" (`song_editor_page.dart:365`) or the double-tap guard of Transpose & save (`song_detail_page.dart:83`).
- **Owner, default to confirm:** the question offers Replace and Cancel only, without "Open the newer one".

## From 034: signing out when the account no longer exists
- **Owner question:** songs of a gone account can't be recovered in the app, and a backup of them pasted under a new account on the same
  device is refused. Offer to move them to the device's own songs? Default: no.
- **Owner question:** after any sign-out the old account's setlist titles can stay visible until a restart. Hide them at once?
  Recommended: yes.
- A user who never chose "Continue offline" is sent to the welcome page from any screen when the session ends, and so is anyone whose
  account is deactivated or gone: a typed song or a performance is lost.
- A half-typed search on the starting screen is lost when the session-ended message shows.
- A song editor open since before the first sync renamed its song saves a separate copy if the user signed out meanwhile.
- No test pins that a follower whose connection failed is not interrupted (`app_router.dart:93`).
- The integration tests leave test accounts, songs and organizations in the local database: delete what they create.

## From 037: setlist entries that lose their song
- A setlist can end up with the same song on two entries when a link one device kept goes up after another device added the song again. Nothing is lost.
  Leaving that link out avoids it, but then the entry just added is the one without a song.
- **Owner questions** (defaults applied): somebody else's song in a personal setlist loses its link when its owner makes it private and that entry
  changes or moves (default: accept it, no cloud change); a song put back in the band returns to its old entries (default: yes); no "Choose the
  song again" on entries whose song nobody knows any more.
- A song renamed to exactly "Untitled" and then deleted gets its earlier title back in setlists.
- After renaming and deleting a song, the device that did it shows the older title until it downloads the setlist again.
- If sending a setlist fails halfway, its songs can show in the wrong order until the next sync.
- Two devices repairing at the same moment can put one song on two entries, when each knows a different empty entry. Needs a server rule.
- After a repair whose connection drops, or that misses twice, an app from before 037 can keep an empty entry until the setlist changes again.
- A member's device asks again on every sync while an entry has no link in the cloud, until an administrator's device repairs it.
- A sync by hand says "1 pushed" after a repair, though the user changed nothing.
- No test notices if a repair also hid sign-in errors or a refused stamp (`setlist_links_test.dart:1197`); the code is right.

## From 032: storing notes for real
- **Device check pending:** two devices, one offline: edit the same notes on both, sync, choose. Also swipe back on iOS and predictive back on Android
  with unsaved notes.
- Offline fork: if copying the notes fails, the copy is made without them and says nothing
  (`song_sharing_repository_impl.dart:174-178`).
- Needs a server change: notes written between the sync's check and a song's delete, or a delete from an older app, still remove them.
- From part 1b: with two copies of the notes undecided, the cloud's copy goes away if another device deletes the song and this one brings
  it back.
- From part 1b: a song whose creation in the cloud was interrupted can stay on one device for good if another device edits and then
  deletes it (`versions_sync.dart:110`); new notes on it are not sent until the song is edited.
- From part 1a: a song deleted at the very moment the first sync renames it can stay listed until the next reload.
- From part 1a: a stored notes row that can't be decoded blocks every later save of those notes.
- From part 1a: sharing and "Move to another song" answer "not found" on a page still holding an id the first sync renamed.
- From part 2: until the song list reloads after a change, the staff and the export use the list's song (`song_detail_page.dart:405,937`): the
  staff can show the old chords' notes with no banner, and a song whose chord lengths didn't change can export new notes under the old key.
- From part 2: Transpose & save asks nothing about notes that can't be read when the chord lengths stay the same (`song_detail_page.dart:148`).
- From part 2: "Save the chords" is offered on a song with no chords (`notes_warnings.dart:61`); the buttons for two copies of the notes
  ("delete this device's copy on all devices", `app_en.arb:4544`) read awkwardly and take four lines each at 320 pt with large text.
- From part 3: pressing Back twice during a slow save pops twice and go_router throws "Future already completed"; the notes are saved.
- From part 3: a save that takes over 5 seconds and lands after "Discard" keeps the notes and says nothing.
- From part 3: an invite that becomes usable while there are unsaved notes opens its page only at the next tab or link.
- From part 3: on a 667x375 phone held sideways the staff shows no notes until scrolled.
- From part 3: at 320 pt with large text the last lines of two notes questions need a scroll inside the dialog.
- Older, from 034: after "Continue offline", if the session ends on a song opened from the scanner or the inbox, Back returns to the same song and
  the message never shows; the tabs still work.

## From 039: noticing quickly that there is no internet
- From part 1: rules no test protects: `onConnected` called by the real sync service, a limited write really aborted, the 8 s connect limit and
  keepalive in `backendIoHttpClient`, `cancel` passed on, the coordinator's `hold`, its cancel on `stop`, `_stopped` and the old-series check, and
  `ref.mounted` after waiting for another account's run.
- From part 1: a sign-in renewal the server answers after more than 15 s never succeeds; the app stays offline, the session stays safe.
- Older: `device_preferences_test.dart` waits a fixed 300 ms for reads that need at least 250 ms, so it can fail on a busy computer.
