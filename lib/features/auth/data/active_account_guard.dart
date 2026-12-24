/// Signs out an account that is deactivated or no longer exists, as soon as it
/// is detected.
///
/// GoTrue still hands a session to a deactivated account (RLS blocks all of
/// its data), and a session outlives the account it was made for, so the app
/// must end those sessions itself.
library;

import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/features/auth/domain/entities/user_profile.dart';
import 'package:battuta/features/organizations/data/backend_gateway.dart';

class ActiveAccountGuard {
  ActiveAccountGuard({
    required this.currentUserId,
    required this.fetchProfile,
    required this.isUserGone,
    required this.signOut,
    this.onDeactivated,
    this.onGone,
    this.timeout = const Duration(seconds: 10),
  });

  final String? Function() currentUserId;

  /// My profile; `null` only when the server answered that there is no row.
  final Future<UserProfile?> Function() fetchProfile;

  /// Whether the server says that the signed-in user does not exist. Only
  /// asked when there is no profile; `true` is the second half of the proof.
  final Future<bool> Function() isUserGone;

  final Future<void> Function() signOut;

  /// Called before [signOut], to say why.
  final void Function()? onDeactivated;
  final void Function()? onGone;

  /// How long a check may take before it counts as "can't tell".
  final Duration timeout;

  (String, Future<bool>)? _running;

  /// The account whose last check got no answer: none in time, or no
  /// connection.
  String? _unanswered;

  /// Returns `false` (after signing out) when the profile is deactivated, or
  /// the account is gone.
  ///
  /// In every other case the session is kept: offline, an error, an odd or a
  /// slow answer. Calls for the same user share one check. With [waitAgain]
  /// false, a check that already got no answer is not waited for a second time.
  Future<bool> enforce({bool waitAgain = true}) {
    final userId = currentUserId();
    if (userId == null) return Future.value(true);
    if (_running case (final id, final check) when id == userId) return check;
    if (!waitAgain && _unanswered == userId) return Future.value(true);
    _unanswered = null;
    final check = _checkInTime(userId);
    _running = (userId, check);
    return check.whenComplete(() {
      if (identical(_running?.$2, check)) _running = null;
    });
  }

  Future<bool> _checkInTime(String userId) {
    var keep = true;
    var expired = false;
    // A late answer, or one about an account that left meanwhile, is ignored.
    bool stale() => expired || currentUserId() != userId;

    Future<bool> check() async {
      try {
        final profile = await fetchProfile();
        if (stale()) return true;
        final void Function()? tell;
        if (profile == null) {
          if (!await isUserGone() || stale()) return true;
          tell = onGone;
        } else if (profile.isDeactivated) {
          tell = onDeactivated;
        } else {
          return true;
        }
        keep = false;
        tell?.call();
        await signOut();
      } catch (e) {
        // Can't tell. After a failed sign-out the caller still treats the
        // account as signed out.
        if (keep &&
            !stale() &&
            mapBackendError(e).errorCode == BackendErrorCode.offline) {
          _unanswered = userId;
        }
      }
      return keep;
    }

    return check().timeout(
      timeout,
      onTimeout: () {
        expired = true;
        if (keep) _unanswered = userId;
        return keep;
      },
    );
  }
}
