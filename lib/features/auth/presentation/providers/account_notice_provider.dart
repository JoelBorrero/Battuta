/// Why the welcome screen is shown again after the session ended.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

enum AccountNotice { deactivated, gone, sessionEnded }

class AccountNoticeNotifier extends Notifier<AccountNotice?> {
  @override
  AccountNotice? build() => null;

  void show(AccountNotice notice) {
    // "Your session ended" never replaces a more precise reason.
    if (notice == AccountNotice.sessionEnded && state != null) return;
    state = notice;
  }

  void clear() => state = null;
}

final accountNoticeProvider =
    NotifierProvider<AccountNoticeNotifier, AccountNotice?>(
      AccountNoticeNotifier.new,
    );
