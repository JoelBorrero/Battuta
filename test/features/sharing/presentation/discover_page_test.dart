import 'dart:async';

import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/domain/entities/song_visibility.dart';
import 'package:battuta/features/sharing/domain/entities/song_sharing.dart';
import 'package:battuta/features/sharing/presentation/pages/discover_page.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

import '../../../support/fake_song_sharing.dart';
import 'sharing_harness.dart';

SongVersionListing pub(
  String id,
  String title, {
  String owner = 'u-x',
  String name = 'Grace',
}) => SongVersionListing(
  versionId: id,
  songWorkId: 'work-$id',
  title: title,
  artist: 'Artist',
  label: 'Original',
  key: 'D',
  visibility: SongVisibility.public,
  ownerId: owner,
  ownerDisplayName: name,
);

/// Holds back or refuses the pages after the first.
class _PagedSharing extends FakeSongSharingRepository {
  Completer<void>? nextPage;
  Failure? nextPageFailure;

  @override
  Future<Either<Failure, List<SongVersionListing>>> searchPublicVersions(
    String query, {
    int limit = 30,
    int offset = 0,
  }) async {
    final result = await super.searchPublicVersions(
      query,
      limit: limit,
      offset: offset,
    );
    if (offset == 0) return result;
    await nextPage?.future;
    final failure = nextPageFailure;
    return failure == null ? result : Left(failure);
  }
}

void main() {
  SharingHarness harness({
    bool signedIn = true,
    FakeSongSharingRepository? sharing,
  }) {
    final h = SharingHarness(signedIn: signedIn, sharing: sharing);
    h.sharing.publicVersions = [
      pub('p1', 'Amazing Grace'),
      pub('p2', 'Way Maker', name: 'Jane'),
      pub('p3', 'My Own Song', owner: 'u-me', name: 'Me'),
    ];
    return h;
  }

  Future<void> open(
    WidgetTester tester,
    SharingHarness h, {
    double width = 1024,
    int pageSize = 30,
  }) => h.pump(
    tester,
    DiscoverPage(debounce: Duration.zero, pageSize: pageSize),
    width: width,
  );

  testWidgets('lists public versions with their owner and label', (
    tester,
  ) async {
    final h = harness();
    await open(tester, h);

    expect(find.byKey(const ValueKey('discover_p1')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover_p2')), findsOneWidget);
    expect(find.textContaining('Owned by Grace'), findsOneWidget);
    expect(find.textContaining('Owned by Jane'), findsOneWidget);
    expect(find.textContaining('Yours'), findsOneWidget);
  });

  testWidgets('searches by title or artist', (tester) async {
    final h = harness();
    await open(tester, h);

    await tester.enterText(
      find.byKey(const ValueKey('discover_search_field')),
      'way',
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(h.sharing.calls, contains('public:way:0'));
    expect(find.byKey(const ValueKey('discover_p2')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover_p1')), findsNothing);
  });

  testWidgets('no matches', (tester) async {
    final h = harness();
    h.sharing.publicVersions = [];
    await open(tester, h);
    expect(find.byKey(const ValueKey('discover_empty')), findsOneWidget);
  });

  testWidgets('opening a version downloads it and shows the viewer', (
    tester,
  ) async {
    final h = harness();
    h.sharing.opened = versionOf('p1', owner: 'u-x');
    await open(tester, h);

    await tester.tap(find.text('Amazing Grace'));
    await tester.pumpAndSettle();

    expect(h.sharing.calls, contains('open:p1'));
    expect(h.location, 'viewer:p1');
  });

  testWidgets(
    'a version opened from Discover is pinned while the viewer is open',
    (tester) async {
      final h = harness();
      h.sharing.opened = versionOf('p1', owner: 'u-x');
      await open(tester, h);

      await tester.tap(find.text('Amazing Grace'));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold).last),
      );
      expect(container.read(pinnedVersionsProvider).isPinned('p1'), isTrue);

      h.router.pop();
      await tester.pumpAndSettle();
      expect(container.read(pinnedVersionsProvider).isPinned('p1'), isFalse);
    },
  );

  testWidgets('a version that cannot be opened says why', (tester) async {
    final h = harness();
    await open(tester, h);
    // `opened` is unset: the backend no longer has it.
    await tester.tap(find.text('Amazing Grace'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('discover_open_error')), findsOneWidget);
    expect(h.location, 'home');
  });

  testWidgets('forking from Discover opens the copy in the editor', (
    tester,
  ) async {
    final h = harness();
    h.sharing.forked = ForkedVersion(versionOf('v-new', forkedFrom: 'p1'));
    await open(tester, h);

    await tester.tap(find.byKey(const ValueKey('discover_fork_p1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fork_confirm_btn')));
    await tester.pumpAndSettle();

    expect(h.sharing.calls, contains('fork:p1:Original (copy)'));
    expect(h.location, 'editor:v-new');
  });

  testWidgets('offline it needs internet and can retry', (tester) async {
    final h = harness()..sharing.failure = offlineFailure();
    await open(tester, h);

    expect(find.byKey(const ValueKey('discover_error')), findsOneWidget);
    expect(find.text('Discover needs an internet connection.'), findsOneWidget);
    h.sharing.failure = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discover_p1')), findsOneWidget);
  });

  testWidgets('signed out it asks to sign in', (tester) async {
    final h = harness(signedIn: false);
    await open(tester, h);

    expect(find.byKey(const ValueKey('discover_sign_in')), findsOneWidget);
    expect(h.sharing.calls, isEmpty);
    expect(find.byKey(const ValueKey('discover_search_field')), findsNothing);
  });

  testWidgets('loads more pages without repeating versions', (tester) async {
    final h = harness();
    await open(tester, h, pageSize: 2);

    expect(find.byKey(const ValueKey('discover_p3')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('discover_load_more')));
    await tester.pumpAndSettle();

    expect(h.sharing.calls, contains('public::2'));
    expect(find.byKey(const ValueKey('discover_p3')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover_load_more')), findsNothing);
  });

  final loadMore = find.byKey(const ValueKey('discover_load_more'));
  final loadMoreError = find.byKey(const ValueKey('discover_load_more_error'));

  testWidgets('a failed load more says why and can be retried', (tester) async {
    final sharing = _PagedSharing()..nextPageFailure = offlineFailure();
    final h = harness(sharing: sharing);
    await open(tester, h, pageSize: 2, width: 320);

    await tester.tap(loadMore);
    await tester.pumpAndSettle();

    expect(loadMoreError, findsOneWidget);
    expect(find.text('Discover needs an internet connection.'), findsOneWidget);
    expect(find.byKey(const ValueKey('discover_p1')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // The message goes as soon as the retry starts.
    sharing
      ..nextPageFailure = null
      ..nextPage = Completer<void>();
    await tester.tap(loadMore);
    await tester.pump();
    expect(loadMoreError, findsNothing);
    sharing.nextPage!.complete();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('discover_p3')), findsOneWidget);
    expect(loadMoreError, findsNothing);
  });

  testWidgets('a new search during a load more frees the button', (
    tester,
  ) async {
    final sharing = _PagedSharing()..nextPage = Completer<void>();
    final h = harness(sharing: sharing);
    await open(tester, h, pageSize: 2);

    await tester.tap(loadMore);
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('discover_search_field')),
      'a',
    );
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    sharing.nextPage!.complete();
    await tester.pumpAndSettle();

    expect(tester.widget<OutlinedButton>(loadMore).onPressed, isNotNull);
    expect(find.byKey(const ValueKey('discover_p3')), findsNothing);
  });

  for (final width in [320.0, 375.0, 768.0, 1024.0, 1440.0]) {
    testWidgets('no overflow at ${width.toInt()} px', (tester) async {
      final h = harness();
      h.sharing.publicVersions = [
        pub(
          'p1',
          'A very long public song title that has to wrap around the card',
          name: 'Someone With A Quite Long Display Name',
        ),
      ];
      await open(tester, h, width: width);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, theme, brand) in [
    ('light', AppTheme.light, BattutaBrand.light),
    ('dark', AppTheme.dark, BattutaBrand.dark),
  ]) {
    testWidgets('the song titles use the primary text colour ($name)', (
      tester,
    ) async {
      final h = harness();
      await h.pump(
        tester,
        const DiscoverPage(debounce: Duration.zero),
        theme: theme,
      );

      expect(
        tester.widget<Text>(find.text('Amazing Grace')).style?.color,
        brand.ink,
      );
    });
  }
}
