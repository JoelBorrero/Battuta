/// GoRouter configuration for the Battuta app.
///
/// Defines the full navigation graph including a [ShellRoute] for the
/// bottom-navigation scaffold and nested song / live-session routes.
/// Exposed as a Riverpod provider via `@riverpod`.
library;

import 'package:battuta/app/design_system/motion/page_transitions.dart';
import 'package:battuta/app/routes/app_redirect.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/app/routes/song_edit_guard.dart';
import 'package:battuta/app/shell/scaffold_with_nav_bar.dart';
import 'package:battuta/features/auth/presentation/pages/create_account_page.dart';
import 'package:battuta/features/auth/presentation/pages/sign_in_page.dart';
import 'package:battuta/features/auth/presentation/pages/welcome_page.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/auth/presentation/providers/app_entry_provider.dart';
import 'package:battuta/features/live_session/presentation/pages/live_performance_page.dart';
import 'package:battuta/features/live_session/presentation/pages/live_session_page.dart';
import 'package:battuta/features/organizations/domain/services/invite_link_parser.dart';
import 'package:battuta/features/organizations/presentation/pages/inbox_page.dart';
import 'package:battuta/features/organizations/presentation/pages/join_page.dart';
import 'package:battuta/features/organizations/presentation/pages/organization_profile_page.dart';
import 'package:battuta/features/organizations/presentation/pages/organization_settings_page.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/organizations/presentation/providers/pending_invite_provider.dart';
import 'package:battuta/features/profile/presentation/pages/profile_page.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/presentation/pages/repertoire_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/setlist_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_editor_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/scanner/presentation/pages/scanner_page.dart';
import 'package:battuta/features/score/presentation/pages/score_editor_page.dart';
import 'package:battuta/features/settings/presentation/pages/settings_page.dart';
import 'package:battuta/features/sharing/presentation/pages/discover_page.dart';
import 'package:battuta/features/sharing/presentation/pages/song_work_page.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:battuta/features/team/presentation/pages/team_page.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'app_router.g.dart';

// ── Router provider ─────────────────────────────────────────────────────────

/// Provides the singleton [GoRouter] instance to the widget tree.
///
/// Inject via `ref.watch(appRouterProvider)` in your top-level
/// [MaterialApp.router].
@riverpod
GoRouter appRouter(Ref ref) {
  // Re-evaluates the redirect whenever the entry state or notice changes.
  final refresh = ValueNotifier<int>(0);
  ref.onDispose(refresh.dispose);

  // The entry seen by the previous redirect. When a session ends while the
  // join page is open, the redirect re-runs on that same `/join/<token>`
  // location: the token belonged to the account that just left and must not
  // be kept for whoever signs in next.
  AppEntry? previousEntry;

  // Only the owner edits a version: anybody else gets the viewer.
  Future<String?> guardSongEditing(
    BuildContext context,
    GoRouterState state,
  ) async {
    final songId = state.pathParameters['songId'];
    if (songId == null) return null;
    final result = await ref.read(songRepositoryProvider).getSongById(songId);
    return songEditRedirect(
      song: result.fold((_) => null, (song) => song),
      accountId: ref.read(currentAccountIdProvider),
    );
  }

  late final GoRouter router;

  // Whether the app may leave for the welcome screen by itself: no page, sheet
  // or dialog on top of the current location, and no Live session going on.
  bool interruptible() {
    if (router.canPop()) return false;
    if (!ref.exists(liveSyncControllerProvider)) return true;
    final live = ref.read(liveSyncControllerProvider);
    return live.followingAddress == null &&
        (live.status == LiveSyncStatus.disconnected ||
            live.status == LiveSyncStatus.error);
  }

  // go_router takes a pushed page it reads again for a new one, so a refresh
  // over a notation editor with unsaved notes asks to discard them. It is
  // skipped unless it would take the user somewhere else.
  void reevaluate() {
    final matches = router.routerDelegate.currentConfiguration;
    if (matches.isNotEmpty &&
        matches.last.route.name == 'scoreNotation' &&
        ref.read(notationLeaveProvider).holdsEdits) {
      final entry = ref.read(appEntryProvider);
      final target = resolveAppRedirect(
        entry: entry,
        notice: ref.read(accountNoticeProvider),
        location: matches.last.matchedLocation,
        interruptible: interruptible(),
      );
      if (target == null) {
        previousEntry = entry;
        return;
      }
    }
    refresh.value++;
  }

  ref
    ..listen(appEntryProvider, (_, _) => reevaluate())
    ..listen(accountNoticeProvider, (_, _) => reevaluate())
    ..listen(pendingInviteTokenProvider, (_, _) => reevaluate());

  router = GoRouter(
    initialLocation: AppRoutes.initial,
    debugLogDiagnostics: false,
    refreshListenable: refresh,
    redirect: (context, state) {
      // A `battuta://join/<token>` link arrives with the token as its path.
      final linkToken = inviteTokenFromUri(state.uri);
      final location = linkToken != null
          ? AppRoutes.join(linkToken)
          : state.uri.path;
      final entry = ref.read(appEntryProvider);
      final sessionJustEnded =
          previousEntry == AppEntry.signedIn && entry != AppEntry.signedIn;
      previousEntry = entry;
      final joinToken = AppRoutes.joinTokenOf(location);
      // Signed out: keep the token until an account exists.
      if (joinToken != null &&
          entry != null &&
          entry != AppEntry.signedIn &&
          !sessionJustEnded) {
        Future(
          () => ref.read(pendingInviteTokenProvider.notifier).set(joinToken),
        );
      }
      final target = resolveAppRedirect(
        entry: entry,
        notice: ref.read(accountNoticeProvider),
        location: location,
        pendingInviteToken: ref.read(pendingInviteTokenProvider),
        interruptible: interruptible(),
      );
      return target ?? (location != state.uri.path ? location : null);
    },
    routes: [
      GoRoute(
        path: AppRoutes.welcome,
        name: 'welcome',
        builder: (context, state) => const WelcomePage(),
      ),
      GoRoute(
        path: AppRoutes.signIn,
        name: 'signIn',
        builder: (context, state) => SignInPage(
          prefill: state.extra is SignInPrefill
              ? state.extra! as SignInPrefill
              : null,
        ),
      ),
      GoRoute(
        path: AppRoutes.createAccount,
        name: 'createAccount',
        builder: (context, state) => const CreateAccountPage(),
      ),

      GoRoute(
        path: AppRoutes.joinPath,
        name: 'join',
        builder: (context, state) =>
            JoinPage(token: state.pathParameters['token']!),
      ),
      GoRoute(
        path: AppRoutes.organizationPath,
        name: 'organizationProfile',
        builder: (context, state) => OrganizationProfilePage(
          organizationId: state.pathParameters['organizationId']!,
        ),
      ),
      GoRoute(
        path: AppRoutes.organizationSettingsPath,
        name: 'organizationSettings',
        builder: (context, state) => OrganizationSettingsPage(
          organizationId: state.pathParameters['organizationId']!,
        ),
      ),
      GoRoute(
        path: AppRoutes.profile,
        name: 'profile',
        builder: (context, state) => const ProfilePage(),
      ),
      GoRoute(
        path: AppRoutes.inbox,
        name: 'inbox',
        builder: (context, state) => const InboxPage(),
      ),
      GoRoute(
        path: AppRoutes.songPagePath,
        name: 'songPage',
        builder: (context, state) =>
            SongWorkPage(songWorkId: state.pathParameters['songWorkId']!),
      ),
      GoRoute(
        path: AppRoutes.discover,
        name: 'discover',
        builder: (context, state) => const DiscoverPage(),
      ),

      // Performing a setlist or a song: full screen, no tab bar.
      GoRoute(
        path: AppRoutes.livePerform,
        name: 'livePerform',
        builder: (context, state) => LivePerformancePage(
          setlistId: state.uri.queryParameters['setlist'],
          songId: state.uri.queryParameters['song'],
        ),
      ),

      // A follower mirroring the director's performance: full screen too.
      GoRoute(
        path: AppRoutes.liveFollow,
        name: 'liveFollow',
        builder: (context, state) => const LivePerformancePage(follow: true),
      ),

      // ── Shell for bottom navigation ────────────────────────────────
      ShellRoute(
        builder: (context, state, child) => ScaffoldWithNavBar(child: child),
        routes: [
          // Tab 1 — Repertoire
          GoRoute(
            path: AppRoutes.repertoire,
            name: 'repertoire',
            pageBuilder: (context, state) => battutaTabPage(
              key: state.pageKey,
              child: const RepertoirePage(),
            ),
            routes: [
              // New song creation
              GoRoute(
                path: 'new',
                name: 'newSong',
                builder: (context, state) => SongEditorPage(
                  initialSong: state.extra is Song ? state.extra as Song : null,
                ),
              ),
              // Setlist detail & song editor
              GoRoute(
                path: 'setlists/:setlistId',
                name: 'setlistDetail',
                builder: (context, state) {
                  final setlistId = state.pathParameters['setlistId']!;
                  return SetlistDetailPage(setlistId: setlistId);
                },
              ),
              // Song detail
              GoRoute(
                path: ':songId',
                name: 'songDetail',
                builder: (context, state) {
                  final songId = state.pathParameters['songId']!;
                  return SongDetailPage(songId: songId);
                },
                routes: [
                  // Song editor
                  GoRoute(
                    path: 'edit',
                    name: 'songEditor',
                    redirect: guardSongEditing,
                    builder: (context, state) {
                      final songId = state.pathParameters['songId']!;
                      return SongEditorPage(songId: songId);
                    },
                  ),
                  // Score / Staff notation editor
                  GoRoute(
                    path: 'notation',
                    name: 'scoreNotation',
                    redirect: guardSongEditing,
                    // A tab or a link leaves without passing through the
                    // page's PopScope: unsaved notes are asked about here.
                    onExit: (context, state) =>
                        ref.read(notationLeaveProvider).canLeave(),
                    builder: (context, state) {
                      final songId = state.pathParameters['songId']!;
                      // Another song is another editor.
                      return ScoreEditorPage(
                        key: ValueKey(songId),
                        songId: songId,
                      );
                    },
                  ),
                ],
              ),
            ],
          ),

          // Tab 2 — Team
          GoRoute(
            path: AppRoutes.team,
            name: 'team',
            pageBuilder: (context, state) =>
                battutaTabPage(key: state.pageKey, child: const TeamPage()),
          ),

          // Tab 3 — Live session
          GoRoute(
            path: AppRoutes.live,
            name: 'live',
            pageBuilder: (context, state) => battutaTabPage(
              key: state.pageKey,
              child: const LiveSessionPage(),
            ),
            routes: [
              GoRoute(
                path: ':sessionId',
                name: 'liveSession',
                builder: (context, state) => const LiveSessionPage(),
              ),
            ],
          ),

          // Tab 4 — Settings
          GoRoute(
            path: AppRoutes.settings,
            name: 'settings',
            pageBuilder: (context, state) =>
                battutaTabPage(key: state.pageKey, child: const SettingsPage()),
          ),
        ],
      ),

      // Standalone Scanner Route (Accessible directly or via deep link)
      GoRoute(
        path: AppRoutes.scanner,
        name: 'scanner',
        builder: (context, state) => const ScannerPage(),
      ),
    ],
  );

  // Coming back to the starting location by a pop runs no redirect, so a
  // waiting "session ended" message is looked at again after each move.
  // The notation editor can also refuse to be taken elsewhere while it has
  // unsaved notes (the welcome page, an invite): once it is left, any redirect
  // still due is run.
  var onNotation = false;
  void showWaitingNotice() {
    final wasOnNotation = onNotation;
    final matches = router.routerDelegate.currentConfiguration;
    onNotation =
        matches.isNotEmpty && matches.last.route.name == 'scoreNotation';
    final leftNotation = wasOnNotation && !onNotation;
    if (!leftNotation &&
        ref.read(accountNoticeProvider) != AccountNotice.sessionEnded) {
      return;
    }
    // Once the frame has built the new pages.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!ref.mounted) return;
      final entry = ref.read(appEntryProvider);
      final target = resolveAppRedirect(
        entry: entry,
        notice: ref.read(accountNoticeProvider),
        location: router.routerDelegate.currentConfiguration.uri.path,
        pendingInviteToken: ref.read(pendingInviteTokenProvider),
        interruptible: interruptible(),
      );
      if (target == null ||
          !leftNotation &&
              (target != AppRoutes.welcome || entry != AppEntry.offline)) {
        return;
      }
      // Gone to, not read again: after a system Back the address the router
      // holds is still the one of the page just left.
      router.go(target);
    });
  }

  router.routerDelegate.addListener(showWaitingNotice);
  ref.onDispose(() => router.routerDelegate.removeListener(showWaitingNotice));
  return router;
}
