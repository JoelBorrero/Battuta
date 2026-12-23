/// Battuta — Live Stage Session & Real-Time Sync Page.
///
/// Provides stage synchronization controls for directors and band members:
/// - Start a session: perform a setlist on this device (see the performance page).
/// - Director Mode: host a LAN session and perform a set for the followers.
/// - Follower Mode: find and join a session; its performance opens by itself.
library;

import 'dart:async';

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/platform/screen_wake_lock.dart';
import 'package:battuta/features/live_session/presentation/widgets/director_host_card.dart';
import 'package:battuta/features/live_session/presentation/widgets/join_by_address_sheet.dart';
import 'package:battuta/features/live_session/presentation/widgets/live_connect_texts.dart';
import 'package:battuta/features/live_session/presentation/widgets/nearby_sessions_list.dart';
import 'package:battuta/features/live_session/presentation/widgets/performance_start_card.dart';
import 'package:battuta/features/organizations/presentation/widgets/inbox_button.dart';
import 'package:battuta/features/profile/presentation/widgets/profile_avatar_button.dart';
import 'package:battuta/features/settings/presentation/providers/stage_preferences_provider.dart';
import 'package:battuta/features/sync/domain/models/live_join_address.dart';
import 'package:battuta/features/sync/domain/services/live_sync_service.dart';
import 'package:battuta/features/sync/presentation/providers/live_follow_provider.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

class LiveSessionPage extends ConsumerStatefulWidget {
  const LiveSessionPage({super.key});

  @override
  ConsumerState<LiveSessionPage> createState() => _LiveSessionPageState();
}

class _LiveSessionPageState extends ConsumerState<LiveSessionPage> {
  /// End and Stop hosting end the band's session, so a stray tap mid-song must
  /// not do it.
  Future<void> _confirmEnd(
    BuildContext context,
    Future<void> Function() end,
  ) async {
    final state = ref.read(liveSyncControllerProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => _EndSessionDialog(session: _sessionOf(state)),
    );
    if (confirmed == true) await end();
  }

  /// Asks before a `battuta-live://` link replaces the running session.
  Future<void> _confirmSwitch() async {
    if (_switchPromptOpen || !mounted) return;
    final address = ref.read(liveSyncControllerProvider).pendingJoin;
    if (address == null) return;
    _switchPromptOpen = true;
    final l10n = AppLocalizations.of(context);
    final join = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.liveSwitchTitle ?? 'Leave the current session?'),
        content: Text(
          l10n?.liveSwitchBody(address.display) ??
              'Leave the current session and join ${address.display}?',
        ),
        actions: [
          TextButton(
            key: const ValueKey('live_switch_cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n?.cancel ?? 'Cancel'),
          ),
          TextButton(
            key: const ValueKey('live_switch_join'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n?.liveSwitchJoin ?? 'Join'),
          ),
        ],
      ),
    );
    _switchPromptOpen = false;
    if (!mounted) return;
    if (join == true) {
      await _syncNotifier.confirmPendingJoin();
    } else {
      _syncNotifier.cancelPendingJoin();
    }
  }

  bool _switchPromptOpen = false;

  final _nameController = TextEditingController();
  bool _nameInitialized = false;

  late final LiveSyncNotifier _syncNotifier;

  late final ScreenWakeLock _wakeLock;
  // Wake lock calls run one after the other so a late enable can never
  // outlive a later disable.
  Future<void> _wakeLockCalls = Future<void>.value();
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _syncNotifier = ref.read(liveSyncControllerProvider.notifier);
    _wakeLock = ref.read(screenWakeLockProvider);
    _setWakeLock(ref.read(stagePreferencesProvider).keepScreenAwake);
    // Browsing changes provider state, which must not happen mid-build.
    Future<void>.microtask(_syncBrowsing);
    // A link that opened this page may already be waiting for an answer.
    WidgetsBinding.instance.addPostFrameCallback((_) => _confirmSwitch());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_nameInitialized) {
      _nameInitialized = true;
      _nameController.text =
          AppLocalizations.of(context)?.liveDefaultSessionName ??
          'Live session';
    }
  }

  /// The song the director has on stage; "Song unavailable" for one without a
  /// title (a setlist item whose song the director does not have).
  String _stageSong(LiveFollowState follow) {
    final songs = follow.session?.songs ?? const [];
    final index = follow.position?.songIndex ?? 0;
    if (songs.isEmpty) return '';
    final title = songs[index.clamp(0, songs.length - 1)].title;
    if (title.isNotEmpty) return title;
    return AppLocalizations.of(context)?.livePerfSongUnavailable ??
        'Song unavailable';
  }

  void _openFollow() {
    if (!mounted) return;
    // Never over something else: another performance page, a dialog. The
    // "Open" card on this page is there for that case.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    // In the app this page sits in the tab shell's navigator, so it stays
    // "current" under full-screen pages and dialogs: ask the shell's route too.
    if (ModalRoute.of(Navigator.of(context).context)?.isCurrent == false) {
      return;
    }
    GoRouter.maybeOf(context)?.push(AppRoutes.liveFollow);
  }

  /// Followers that are not in a session list the sessions nearby.
  void _syncBrowsing() {
    if (!mounted) return;
    final s = ref.read(liveSyncControllerProvider);
    final browse =
        !s.isDirector &&
        (s.status == LiveSyncStatus.disconnected ||
            s.status == LiveSyncStatus.error);
    if (browse) {
      _syncNotifier.startBrowsing();
    } else {
      _syncNotifier.stopBrowsing();
    }
  }

  Future<void> _joinByAddress() async {
    final address = await showJoinByAddressSheet(context);
    if (address != null) await _syncNotifier.joinAddress(address);
  }

  void _setWakeLock(bool on) {
    _wakeLockCalls = _wakeLockCalls.then((_) async {
      try {
        // Disposed meanwhile: never take the lock, always release it.
        if (on && !_disposed) {
          await _wakeLock.enable(this);
        } else {
          await _wakeLock.disable(this);
        }
      } catch (_) {
        // A missing plugin must not break the Live page.
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _setWakeLock(false);
    // Deferred: provider state must not change while the tree is torn down.
    Future<void>.microtask(_syncNotifier.stopBrowsing);
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      stagePreferencesProvider.select((p) => p.keepScreenAwake),
      (_, on) => _setWakeLock(on),
    );
    ref.listen(
      liveSyncControllerProvider.select((s) => (s.isDirector, s.status)),
      (_, _) => _syncBrowsing(),
    );
    // The director's performance opens by itself when it first arrives.
    ref.listen(liveFollowProvider.select((s) => s.session != null), (was, has) {
      if (has && was != true) _openFollow();
    });
    ref.listen(liveSyncControllerProvider.select((s) => s.pendingJoin), (
      _,
      pending,
    ) {
      if (pending != null) _confirmSwitch();
    });
    final l10n = AppLocalizations.of(context);
    final brand = BattutaBrand.of(context);
    final deviceName = ref.watch(liveDeviceNameProvider);
    final syncState = ref.watch(liveSyncControllerProvider);
    final syncNotifier = ref.read(liveSyncControllerProvider.notifier);
    final follow = ref.watch(liveFollowProvider);

    final connectionLabel = switch (syncState.status) {
      LiveSyncStatus.connected =>
        syncState.isDirector
            ? (l10n?.hostingStatus ?? 'HOSTING')
            : (l10n?.syncedStatus ?? 'SYNCED'),
      LiveSyncStatus.connecting => l10n?.liveConnectingStatus ?? 'CONNECTING',
      LiveSyncStatus.reconnecting =>
        l10n?.liveReconnectingStatus ?? 'RECONNECTING',
      _ => l10n?.standaloneStatus ?? 'STANDALONE',
    };
    // Leave must stay available while the follower is trying to come back.
    final inSession = syncState.isConnected || syncState.isReconnecting;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n?.liveStageSync ?? 'Live Stage Sync'),
        actions: const [InboxButton(), ProfileAvatarButton()],
      ),
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── Session header: LIVE badge, connection, End ──
                  Row(
                    key: const ValueKey('live_session_header'),
                    children: [
                      StageStatusPill(
                        label: l10n?.liveBadge ?? 'LIVE',
                        active: syncState.isConnected,
                        tone: brand.accent,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          connectionLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.6,
                            color: syncState.isConnected
                                ? brand.success
                                : (syncState.isReconnecting
                                      ? brand.accentInk
                                      : brand.inkMuted),
                          ),
                        ),
                      ),
                      if (inSession) ...[
                        const SizedBox(width: 8),
                        BattutaPressable(
                          key: const ValueKey('live_end_button'),
                          onTap: () =>
                              _confirmEnd(context, syncNotifier.disconnect),
                          child: Container(
                            constraints: const BoxConstraints(
                              minWidth: 64,
                              minHeight: 44,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: brand.border),
                            ),
                            child: Text(
                              l10n?.endSessionAction ?? 'End',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: brand.ink,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),

                  const SizedBox(height: 12),

                  // ── Start a performance on this device ──
                  const PerformanceStartCard(),

                  const SizedBox(height: 14),

                  // ── Mode Switcher (Director vs Follower) ──
                  StageSegmentedControl<LiveSyncMode>(
                    selected: syncState.mode,
                    // A running session is ended first, so the card below
                    // never disagrees with what the device is doing.
                    onChanged: (mode) {
                      if (!inSession) syncNotifier.setSyncMode(mode);
                    },
                    segments: [
                      StageSegment(
                        value: LiveSyncMode.director,
                        label: l10n?.directorHost ?? 'Director (Host)',
                        icon: Icons.cell_tower,
                      ),
                      StageSegment(
                        value: LiveSyncMode.follower,
                        label: l10n?.musicianFollower ?? 'Musician (Follower)',
                        icon: Icons.group,
                      ),
                    ],
                  ),

                  const SizedBox(height: 14),

                  // ── Director: the set being performed ──
                  if (syncState.isHosting && syncState.performing != null) ...[
                    _NowCard(
                      key: const ValueKey('live_now_performing'),
                      caption: l10n?.onStageNow ?? 'ON STAGE NOW',
                      title:
                          l10n?.liveNowPerforming(
                            syncState.performing!.title,
                          ) ??
                          'Now performing: ${syncState.performing!.title}',
                      buttonKey: const ValueKey('live_now_performing_open'),
                      buttonLabel:
                          l10n?.liveNowPerformingOpen ?? 'Open performance',
                      onOpen: () =>
                          GoRouter.maybeOf(context)
                              ?.push(syncState.performing!.route),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // ── Follower: what the director has on stage ──
                  if (inSession &&
                      !syncState.isDirector &&
                      follow.session != null) ...[
                    _NowCard(
                      key: const ValueKey('live_now_following'),
                      caption: l10n?.onStageNow ?? 'ON STAGE NOW',
                      title: _stageSong(follow),
                      subtitle: follow.cueLabel.isEmpty
                          ? null
                          : (l10n?.livePerfNextCue(follow.cueLabel) ??
                                'Next: ${follow.cueLabel}'),
                      buttonKey: const ValueKey('live_now_following_open'),
                      buttonLabel: l10n?.liveNowFollowingOpen ?? 'Open',
                      onOpen: _openFollow,
                    ),
                    const SizedBox(height: 14),
                  ],

                  // ── The director speaks another protocol version ──
                  if (inSession &&
                      !syncState.isDirector &&
                      follow.updateRequired &&
                      follow.session == null) ...[
                    StageCard(
                      key: const ValueKey('live_update_required'),
                      selected: true,
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n?.liveUpdateRequired ?? 'Update Battuta',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            l10n?.liveUpdateRequiredBody ??
                                'This session was started with a different '
                                    'version of Battuta. Update Battuta on both '
                                    'devices to follow it.',
                            style: TextStyle(
                              fontSize: 13,
                              color: brand.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // ── Host (director) or find a session (follower) ──
                  if (syncState.isDirector)
                    DirectorHostCard(
                      nameController: _nameController,
                      hosting: syncState.isConnected,
                      deviceName: deviceName,
                      joinAddress: syncState.joinAddress,
                      followers: syncState.followers,
                      issue: syncState.issue,
                      onHost: () => syncNotifier.startHosting(
                        sessionName: _nameController.text.trim().isEmpty
                            ? (l10n?.liveDefaultSessionName ?? 'Live session')
                            : _nameController.text.trim(),
                      ),
                      onStop: () =>
                          _confirmEnd(context, syncNotifier.disconnect),
                    )
                  else ...[
                    if (!inSession &&
                        syncState.status != LiveSyncStatus.connecting)
                      NearbySessionsList(
                        sessions: syncState.sessions,
                        searching: syncState.searching,
                        timedOut: syncState.searchTimedOut,
                        onJoin: syncNotifier.joinSession,
                        onJoinByAddress: _joinByAddress,
                      ),
                    if (syncState.issue != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        liveIssueText(l10n, syncState.issue!),
                        key: const ValueKey('live_issue'),
                        style: TextStyle(fontSize: 13, color: brand.danger),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What tells one session apart from another one.
typedef _Session = ({bool isDirector, LiveJoinAddress? followingAddress});

_Session _sessionOf(LiveSyncUiState state) =>
    (isDirector: state.isDirector, followingAddress: state.followingAddress);

/// "End the live session?" It answers only for [session]: when that one ends
/// while it is open, it closes without an answer.
class _EndSessionDialog extends ConsumerStatefulWidget {
  const _EndSessionDialog({required this.session});

  final _Session session;

  @override
  ConsumerState<_EndSessionDialog> createState() => _EndSessionDialogState();
}

class _EndSessionDialogState extends ConsumerState<_EndSessionDialog> {
  @override
  void initState() {
    super.initState();
    // A session that ended just before gives the listener nothing to hear.
    WidgetsBinding.instance.addPostFrameCallback((_) => _closeIfOver());
  }

  void _closeIfOver() {
    if (!mounted) return;
    final state = ref.read(liveSyncControllerProvider);
    final over =
        _sessionOf(state) != widget.session ||
        state.status == LiveSyncStatus.disconnected ||
        state.status == LiveSyncStatus.error;
    if (!over) return;
    // Removed, not popped: another dialog may be on top. An End that already
    // closed it is still animating out.
    final route = ModalRoute.of(context)!;
    if (route.isActive) Navigator.of(context).removeRoute(route);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      liveSyncControllerProvider.select((s) => (_sessionOf(s), s.status)),
      // Looked at once the step that changed it is over: a server restart
      // passes through "disconnected" on its way to "connecting".
      (_, _) => Timer.run(_closeIfOver),
    );
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(l10n?.endSessionConfirmTitle ?? 'End the live session?'),
      content: Text(
        l10n?.endSessionConfirmBody ??
            'Everyone following this session will be disconnected.',
      ),
      actions: [
        TextButton(
          key: const ValueKey('live_end_cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n?.cancel ?? 'Cancel'),
        ),
        TextButton(
          key: const ValueKey('live_end_confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n?.endSessionAction ?? 'End'),
        ),
      ],
    );
  }
}

/// A card that names what is on stage and has a button into it.
class _NowCard extends StatelessWidget {
  const _NowCard({
    required this.caption,
    required this.title,
    required this.buttonKey,
    required this.buttonLabel,
    required this.onOpen,
    this.subtitle,
    super.key,
  });

  final String caption;
  final String title;
  final String? subtitle;
  final Key buttonKey;
  final String buttonLabel;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final brand = BattutaBrand.of(context);
    return StageCard(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  caption,
                  style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w700,
                    color: brand.inkMuted,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: brand.accentInk,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: brand.inkMuted),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            key: buttonKey,
            style: FilledButton.styleFrom(
              backgroundColor: brand.accent,
              foregroundColor: brand.onAccent,
              minimumSize: const Size(44, 44),
            ),
            onPressed: onOpen,
            child: Text(buttonLabel),
          ),
        ],
      ),
    );
  }
}
