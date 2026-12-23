import 'package:battuta/app/routes/app_redirect.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/auth/presentation/providers/app_entry_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String? redirect(
    AppEntry? entry,
    String location, {
    AccountNotice? notice,
    String? pending,
    bool interruptible = true,
  }) => resolveAppRedirect(
    entry: entry,
    notice: notice,
    interruptible: interruptible,
    location: location,
    pendingInviteToken: pending,
  );

  group('first launch', () {
    test('sends the app to the welcome screen', () {
      expect(
        redirect(AppEntry.firstLaunch, AppRoutes.repertoire),
        AppRoutes.welcome,
      );
      expect(redirect(AppEntry.firstLaunch, AppRoutes.team), AppRoutes.welcome);
      expect(
        redirect(AppEntry.firstLaunch, AppRoutes.settings),
        AppRoutes.welcome,
      );
    });

    test('lets the account pages open', () {
      expect(redirect(AppEntry.firstLaunch, AppRoutes.welcome), isNull);
      expect(redirect(AppEntry.firstLaunch, AppRoutes.signIn), isNull);
      expect(redirect(AppEntry.firstLaunch, AppRoutes.createAccount), isNull);
    });
  });

  group('continue offline (remembered)', () {
    test('opens the app and skips the welcome screen', () {
      expect(redirect(AppEntry.offline, AppRoutes.repertoire), isNull);
      expect(redirect(AppEntry.offline, AppRoutes.welcome), AppRoutes.initial);
    });

    test('still lets the user open sign in later', () {
      expect(redirect(AppEntry.offline, AppRoutes.signIn), isNull);
      expect(redirect(AppEntry.offline, AppRoutes.createAccount), isNull);
    });

    test('returns to the welcome screen when there is a notice', () {
      expect(
        redirect(
          AppEntry.offline,
          AppRoutes.repertoire,
          notice: AccountNotice.deactivated,
        ),
        AppRoutes.welcome,
      );
      expect(
        redirect(
          AppEntry.offline,
          AppRoutes.welcome,
          notice: AccountNotice.deactivated,
        ),
        isNull,
      );
    });

    test('keeps sign in and create account reachable with a notice', () {
      expect(
        redirect(
          AppEntry.offline,
          AppRoutes.signIn,
          notice: AccountNotice.deactivated,
        ),
        isNull,
      );
      expect(
        redirect(
          AppEntry.offline,
          AppRoutes.createAccount,
          notice: AccountNotice.deactivated,
        ),
        isNull,
      );
    });
  });

  group('profile page', () {
    test('needs an account', () {
      expect(redirect(AppEntry.offline, AppRoutes.profile), AppRoutes.signIn);
      expect(
        redirect(AppEntry.firstLaunch, AppRoutes.profile),
        AppRoutes.welcome,
      );
      expect(redirect(AppEntry.signedIn, AppRoutes.profile), isNull);
    });
  });

  group('signed in', () {
    test('goes straight to the app', () {
      expect(redirect(AppEntry.signedIn, AppRoutes.team), isNull);
      expect(redirect(AppEntry.signedIn, AppRoutes.settings), isNull);
    });

    test('leaves every account page', () {
      expect(redirect(AppEntry.signedIn, AppRoutes.welcome), AppRoutes.initial);
      expect(redirect(AppEntry.signedIn, AppRoutes.signIn), AppRoutes.initial);
      expect(
        redirect(AppEntry.signedIn, AppRoutes.createAccount),
        AppRoutes.initial,
      );
    });
  });

  test('does not redirect while the stored choice is loading', () {
    expect(redirect(null, AppRoutes.repertoire), isNull);
    expect(redirect(null, AppRoutes.welcome), isNull);
  });

  group('invite links', () {
    final join = AppRoutes.join('tok123');

    test('signed out users go through the account pages first', () {
      expect(redirect(AppEntry.firstLaunch, join), AppRoutes.welcome);
      expect(redirect(AppEntry.offline, join), AppRoutes.signIn);
      expect(
        redirect(AppEntry.offline, join, notice: AccountNotice.deactivated),
        AppRoutes.welcome,
      );
    });

    test('signed in users open the join page', () {
      expect(redirect(AppEntry.signedIn, join), isNull);
    });

    test('a pending token leads to its join page after sign in', () {
      expect(
        redirect(AppEntry.signedIn, AppRoutes.signIn, pending: 'tok123'),
        join,
      );
      expect(
        redirect(AppEntry.signedIn, AppRoutes.repertoire, pending: 'tok123'),
        join,
      );
      expect(redirect(AppEntry.signedIn, join, pending: 'tok123'), isNull);
    });

    test('a pending token waits while signed out', () {
      expect(
        redirect(AppEntry.firstLaunch, AppRoutes.signIn, pending: 'tok123'),
        isNull,
      );
    });
  });

  test('joinTokenOf reads the token of a join location only', () {
    expect(AppRoutes.joinTokenOf('/join/abc'), 'abc');
    expect(AppRoutes.joinTokenOf('/join/'), isNull);
    expect(AppRoutes.joinTokenOf('/team'), isNull);
  });

  group('an ended session, after "Continue offline"', () {
    String? ended(String location, {bool interruptible = true}) => redirect(
      AppEntry.offline,
      location,
      notice: AccountNotice.sessionEnded,
      interruptible: interruptible,
    );

    test('leads to the welcome screen from the starting location only', () {
      expect(ended(AppRoutes.initial), AppRoutes.welcome);
      for (final location in [
        AppRoutes.team,
        AppRoutes.live,
        AppRoutes.settings,
        AppRoutes.songDetail('a'),
        AppRoutes.songEditor('a'),
        '/repertoire/new',
        AppRoutes.livePerform,
        AppRoutes.liveFollow,
        AppRoutes.signIn,
        AppRoutes.welcome,
      ]) {
        expect(ended(location), isNull, reason: location);
      }
    });

    test('waits there while something is on top or a session goes on', () {
      expect(ended(AppRoutes.initial, interruptible: false), isNull);
    });

    test('the other reasons still lead there from anywhere', () {
      for (final notice in [AccountNotice.deactivated, AccountNotice.gone]) {
        expect(
          redirect(
            AppEntry.offline,
            AppRoutes.settings,
            notice: notice,
            interruptible: false,
          ),
          AppRoutes.welcome,
        );
      }
    });
  });
}
