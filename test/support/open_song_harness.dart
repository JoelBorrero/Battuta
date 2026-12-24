/// A song page that is open while a sync writes newer content: the real pages
/// over the real Drift repository.
library;

import 'dart:async';
import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/song_row_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_detail_page.dart';
import 'package:battuta/features/repertoire/presentation/pages/song_editor_page.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/sharing/presentation/providers/sharing_providers.dart';
import 'package:battuta/features/sync/data/sync_mappers.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:go_router/go_router.dart';

import 'app_harness.dart';
import 'fake_account_session.dart';
import 'fake_organization_repertoire_repository.dart';
import 'fake_organization_repository.dart';
import 'fake_song_sharing.dart';
import 'team_fixtures.dart';

const songChangedQuestion = 'This song changed since you opened it';
const sectionGoneText = 'This section no longer exists';
const replaceWithMine = 'Replace with mine';

const verse = SongSection(
  id: 'sec-a',
  name: 'Verse',
  orderIndex: 0,
  chords: [
    ChordCell(root: 'C'),
    ChordCell(root: 'G'),
  ],
  lyrics: 'old words',
);

Song openSong({
  String title = 'Hotel California',
  List<SongSection> sections = const [verse],
  String? songWorkId,
}) => Song(
  id: 's1',
  title: title,
  artist: 'Eagles',
  key: 'G',
  tempo: 90,
  tags: const ['rock'],
  sections: sections,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  songWorkId: songWorkId,
);

/// The other device's chords and lyrics.
Song newerChart(Song song) => song.copyWith(
  sections: [
    for (final s in song.sections)
      if (s.id == verse.id)
        s.copyWith(
          chords: const [ChordCell(root: 'F')],
          lyrics: 'NEW words',
        )
      else
        s,
  ],
);

/// Pumps until [finder] shows: a spinner behind a question never settles.
Future<void> until(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsWidgets);
}

/// Pumps until [finder] is gone.
Future<void> untilGone(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100 && finder.evaluate().isNotEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsNothing);
}

/// Answers the question with Replace and waits for the next one: it can open
/// before the first has finished closing.
Future<void> replaceAndBeAskedAgain(WidgetTester tester) async {
  final first = tester.element(find.byType(AlertDialog));
  await tester.tap(find.text(replaceWithMine));
  for (var i = 0; i < 100 && first.mounted; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(first.mounted, isFalse);
  await until(tester, find.text(songChangedQuestion));
}

/// Real songs whose next reads by id can be held, so that a change lands
/// between a tap and the read a save makes, or made to fail.
class GatedSongs extends DriftSongRepository {
  GatedSongs(super.db, {super.session});

  Completer<void>? gate;
  Failure? readFailure;

  /// Holds the answer of a save that has already been written.
  Completer<void>? savedGate;

  /// Done once, between what a save read and its write.
  Future<void> Function()? beforeSave;

  /// While set, open pages get no row; the last one arrives at [releaseRows].
  bool holdRows = false;
  final _releases = <void Function()>[];

  void releaseRows() {
    holdRows = false;
    for (final release in _releases) {
      release();
    }
  }

  @override
  Stream<Song?> watchSong(String id) {
    late final StreamController<Song?> rows;
    late final StreamSubscription<Song?> sub;
    Song? held;
    var waiting = false;
    void release() {
      if (waiting) rows.add(held);
      waiting = false;
    }

    rows = StreamController<Song?>(
      onListen: () {
        _releases.add(release);
        sub = super.watchSong(id).listen((song) {
          held = song;
          waiting = holdRows;
          if (!holdRows) rows.add(song);
        }, onError: rows.addError);
      },
      onCancel: () {
        _releases.remove(release);
        return sub.cancel();
      },
    );
    return rows.stream;
  }

  @override
  Future<Either<Failure, Song>> saveSongIfUnchanged(
    Song song, {
    required Song opened,
  }) async {
    final first = beforeSave;
    beforeSave = null;
    await first?.call();
    final saved = await super.saveSongIfUnchanged(song, opened: opened);
    await savedGate?.future;
    return saved;
  }

  @override
  Future<Either<Failure, Song>> getSongById(String id) async {
    await gate?.future;
    final failure = readFailure;
    return failure != null ? Left(failure) : super.getSongById(id);
  }
}

class OpenSongHarness {
  final db = AppDatabase(
    // A page watching the notes must not leave a stream closing behind it.
    DatabaseConnection(
      NativeDatabase.memory(),
      closeStreamsSynchronously: true,
    ),
  );
  final session = FakeAccountSession('u-me');
  final sharing = FakeSongSharingRepository();
  late final songs = GatedSongs(db, session: session);
  late final GoRouter router;

  /// Stores [song] as an already synced version of mine.
  Future<void> store(Song song, {String creator = 'u-me'}) async {
    addTearDown(db.close);
    final saved = (await songs.saveSong(song))
        .getOrElse((f) => throw StateError(f.message));
    await sync(saved.copyWith(songCreatorId: creator));
  }

  Future<SongEntry> row([String id = 's1']) =>
      (db.select(db.songs)..where((t) => t.id.equals(id))).getSingle();

  Future<Song> stored([String id = 's1']) async => songFromRow(await row(id));

  /// Writes [song] as a pull writes the backend's row.
  Future<void> sync(Song song) async {
    final at = DateTime.now().toUtc().toIso8601String();
    await db
        .into(db.songs)
        .insertOnConflictUpdate(
          songCompanionFromRemote({
            'id': song.id,
            'songs': {
              'title': song.title,
              'artist': song.artist,
              'created_by': song.songCreatorId,
            },
            'owner_id': song.ownerId,
            'key': song.key,
            'tempo': song.tempo,
            'time_signature_beats': song.timeSignature.$1,
            'time_signature_beat_value': song.timeSignature.$2,
            'sections_json': jsonEncode([
              for (final s in song.sections) s.toJson(),
            ]),
            'tags_json': jsonEncode(song.tags),
            'cover_image_path': song.coverImagePath,
            'notes': song.notes,
            'created_at': song.createdAt.toIso8601String(),
            'updated_at': at,
            'edited_at': at,
            'song_id': song.songWorkId,
            'label': song.label,
            'visibility': song.visibility.name,
            'forked_from_version_id': song.forkedFromVersionId,
          }, accountId: 'u-me'),
        );
  }

  /// A change made elsewhere arrives. The open page is not told.
  Future<void> arrive(Song Function(Song) change) async =>
      sync(change(await stored()));

  /// Does [tap], lets [change] reach the open page, and only then answers the
  /// reads the tap led to.
  Future<void> changeDuring(
    WidgetTester tester,
    Future<void> Function() tap,
    Future<void> Function() change,
  ) async {
    final gate = songs.gate = Completer<void>();
    await tap();
    await change();
    // A spinner may be up, so this does not wait to settle.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    songs.gate = null;
    gate.complete();
  }

  /// Opens [location] on top of a home screen.
  Future<void> open(
    WidgetTester tester,
    String location, {
    double width = 1024,
    double height = 2048,
    double textScale = 1,
    Locale locale = const Locale('en'),
    ThemeData? theme,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('home')),
        ),
        GoRoute(
          path: '/repertoire/:songId',
          builder: (_, s) =>
              SongDetailPage(songId: s.pathParameters['songId']!),
          routes: [
            GoRoute(
              path: 'edit',
              builder: (_, s) =>
                  SongEditorPage(songId: s.pathParameters['songId']),
            ),
          ],
        ),
      ],
    );
    final orgs = FakeOrganizationRepository(
      organizations: [org('org-1', 'Grace')],
      members: [member('m1', 'u-me', 'Me', orgId: 'org-1')],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...signedInOverrides(
            orgs,
            repertoire: FakeOrganizationRepertoireRepository(),
          ),
          appDatabaseProvider.overrideWithValue(db),
          songRepositoryProvider.overrideWithValue(songs),
          songSharingRepositoryProvider.overrideWithValue(sharing),
          cloudSyncServiceProvider.overrideWithValue(FakeCloudSyncService()),
          ...overrides,
        ],
        child: MaterialApp.router(
          theme: theme,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
      ),
    );
    router.push(location);
    await tester.pumpAndSettle();
  }
}
