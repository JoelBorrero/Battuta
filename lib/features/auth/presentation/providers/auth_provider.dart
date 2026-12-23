/// Battuta — Authentication State & Providers.
///
/// Exposes Riverpod providers for managing cloud authentication state,
/// session persistence, and login flows.
library;

import 'dart:typed_data';

import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/core/services/supabase_config_service.dart';
import 'package:battuta/features/auth/data/repositories/supabase_auth_repository.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/domain/entities/user_profile.dart';
import 'package:battuta/features/auth/domain/repositories/auth_repository.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fpdart/fpdart.dart';

final supabaseConfigServiceProvider = Provider<SupabaseConfigService>((ref) {
  return SupabaseConfigService();
});

final supabaseClientManagerProvider = Provider<SupabaseClientManager>((ref) {
  final configService = ref.watch(supabaseConfigServiceProvider);
  return SupabaseClientManager(configService: configService);
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  final clientManager = ref.watch(supabaseClientManagerProvider);
  void show(AccountNotice notice) =>
      ref.read(accountNoticeProvider.notifier).show(notice);
  return SupabaseAuthRepository(
    clientManager: clientManager,
    onDeactivated: () => show(AccountNotice.deactivated),
    onAccountGone: () => show(AccountNotice.gone),
    onSessionEnded: () => show(AccountNotice.sessionEnded),
  );
});

final authStateChangesProvider = StreamProvider<AuthUser?>((ref) {
  final repository = ref.watch(authRepositoryProvider);
  return repository.authStateChanges;
});

final currentUserProvider = Provider<AuthUser?>((ref) {
  final streamUser = ref.watch(authStateChangesProvider).value;
  if (streamUser != null) return streamUser;
  final repo = ref.watch(authRepositoryProvider);
  return repo.currentUser;
});

final isAuthenticatedProvider = Provider<bool>((ref) {
  return ref.watch(currentUserProvider) != null;
});

/// The signed-in account's public profile (`null` offline or signed out).
final myProfileProvider = FutureProvider.autoDispose<UserProfile?>((ref) async {
  if (ref.watch(currentUserProvider.select((u) => u?.id)) == null) return null;
  try {
    return await ref.watch(authRepositoryProvider).fetchMyProfile();
  } catch (_) {
    return null;
  }
});

class AuthControllerNotifier extends Notifier<AsyncValue<void>> {
  @override
  AsyncValue<void> build() => const AsyncData(null);

  Future<bool> signInWithEmailPassword({
    required String email,
    required String password,
  }) async {
    state = const AsyncLoading();
    final repo = ref.read(authRepositoryProvider);
    try {
      await repo.signInWithEmailPassword(email: email, password: password);
      state = const AsyncData(null);
      return true;
    } catch (e, st) {
      state = AsyncError(e, st);
      return false;
    }
  }

  Future<bool> signUpWithEmailPassword({
    required String email,
    required String password,
    required String username,
    String? displayName,
  }) async {
    state = const AsyncLoading();
    final repo = ref.read(authRepositoryProvider);
    try {
      await repo.signUpWithEmailPassword(
        email: email,
        password: password,
        username: username,
        displayName: displayName,
      );
      state = const AsyncData(null);
      return true;
    } catch (e, st) {
      state = AsyncError(e, st);
      return false;
    }
  }

  /// Sign-up pre-check. Returns `null` when it cannot be checked (offline).
  Future<bool?> isUsernameAvailable(String username) async {
    try {
      return await ref
          .read(authRepositoryProvider)
          .isUsernameAvailable(username);
    } catch (_) {
      return null;
    }
  }

  /// Saves my display name and username; refreshes [myProfileProvider] on
  /// success so Settings, the roster and Profile show the new values.
  Future<Either<Failure, Unit>> updateMyProfile({
    required String displayName,
    required String username,
  }) async {
    try {
      await ref
          .read(authRepositoryProvider)
          .updateMyProfile(displayName: displayName, username: username);
      ref.invalidate(myProfileProvider);
      return right(unit);
    } on Failure catch (failure) {
      return left(failure);
    } catch (e, st) {
      return left(UnexpectedFailure(message: '$e', stackTrace: st));
    }
  }

  /// Saves [jpeg] as my profile photo (`null` removes it) and refreshes
  /// [myProfileProvider] so every avatar shows the change.
  Future<Either<Failure, Unit>> setMyAvatar(Uint8List? jpeg) async {
    try {
      final repository = ref.read(authRepositoryProvider);
      if (jpeg == null) {
        await repository.removeMyAvatar();
      } else {
        await repository.setMyAvatar(jpeg);
      }
      ref.invalidate(myProfileProvider);
      return right(unit);
    } on Failure catch (failure) {
      return left(failure);
    } catch (e, st) {
      return left(UnexpectedFailure(message: '$e', stackTrace: st));
    }
  }

  Future<bool> sendMagicLink({required String email}) async {
    state = const AsyncLoading();
    final repo = ref.read(authRepositoryProvider);
    try {
      await repo.sendMagicLink(email: email);
      state = const AsyncData(null);
      return true;
    } catch (e, st) {
      state = AsyncError(e, st);
      return false;
    }
  }

  Future<bool> sendPasswordReset({required String email}) async {
    state = const AsyncLoading();
    final repo = ref.read(authRepositoryProvider);
    try {
      await repo.resetPassword(email: email);
      state = const AsyncData(null);
      return true;
    } catch (e, st) {
      state = AsyncError(e, st);
      return false;
    }
  }

  Future<void> signOut() async {
    state = const AsyncLoading();
    final repo = ref.read(authRepositoryProvider);
    try {
      await repo.signOut();
      state = const AsyncData(null);
    } catch (e, st) {
      state = AsyncError(e, st);
    }
  }
}

final authControllerProvider =
    NotifierProvider<AuthControllerNotifier, AsyncValue<void>>(
      AuthControllerNotifier.new,
    );
