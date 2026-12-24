/// Battuta App — Root [MaterialApp.router] widget.
///
/// Configures theming, routing (via GoRouter), and any top-level
/// app observers. This widget sits directly below [ProviderScope]
/// in the widget tree.
library;

import 'package:battuta/app/account_lifecycle.dart';
import 'package:battuta/app/config/app_constants.dart';
import 'package:battuta/app/design_system/brand/brand_intro.dart';
import 'package:battuta/app/localization/locale_provider.dart';
import 'package:battuta/app/routes/app_router.dart';
import 'package:battuta/app/routes/deep_links.dart';
import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/app/theme/theme_provider.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:battuta/features/sync/presentation/providers/live_sync_provider.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The root widget of the Battuta application.
///
/// Sets up [MaterialApp.router] with:
/// - GoRouter for declarative navigation
/// - Light and dark [ThemeData] from [AppTheme]
/// - System-default theme mode (respects OS setting)
/// - Internationalization (English & Spanish, default system language)
/// - A one-shot brand intro (the "downbeat") over the first frame
/// - Supabase connection on launch; the data layer starts on sign-in
///   (see `accountLifecycleProvider`)
class BattutaApp extends ConsumerStatefulWidget {
  const BattutaApp({super.key});

  @override
  ConsumerState<BattutaApp> createState() => _BattutaAppState();
}

class _BattutaAppState extends ConsumerState<BattutaApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _connect();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // iOS may have closed the host's server while the app was suspended, and
    // the network may have changed. A session can be running on any tab.
    if (state == AppLifecycleState.resumed &&
        ref.exists(liveSyncControllerProvider)) {
      ref.read(liveSyncControllerProvider.notifier).ensureHosting();
    }
    // Quiet retries wait while the app is in the background.
    if (state == AppLifecycleState.paused) {
      if (ref.exists(cloudSyncProvider)) {
        ref.read(cloudSyncProvider.notifier).hold();
      }
      if (ref.exists(organizationsSyncCoordinatorProvider)) {
        ref.read(organizationsSyncCoordinatorProvider).hold();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (ref.exists(cloudSyncProvider)) {
        ref.read(cloudSyncProvider.notifier).release();
      }
      if (ref.exists(organizationsSyncCoordinatorProvider)) {
        ref.read(organizationsSyncCoordinatorProvider).release();
      }
    }
  }

  Future<void> _connect() async {
    try {
      final clientManager = ref.read(supabaseClientManagerProvider);
      if (!clientManager.isInitialized) {
        await clientManager.initialize();
      }
    } catch (_) {
      // Invariant: Offline-first resilience; network/credential issues never crash startup
    }
  }

  @override
  Widget build(BuildContext context) {
    ref
      ..watch(accountLifecycleProvider)
      ..watch(deepLinkHandlerProvider);
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final locale = ref.watch(appLocaleProvider);

    return MaterialApp.router(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,

      // Theming
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,

      // Localization
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,

      // Routing
      routerConfig: router,

      // Brand intro plays once over the first route.
      builder: (context, child) => BrandIntro(child: child ?? const SizedBox()),
    );
  }
}
