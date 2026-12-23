/// Doubles and an app shell for the tests of how songs are saved.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_import_modal.dart';
import 'package:battuta/features/scanner/data/services/image_capture_service.dart';
import 'package:battuta/features/scanner/domain/entities/pitch_only_result.dart';
import 'package:battuta/features/scanner/domain/repositories/omr_repository.dart';
import 'package:battuta/features/scanner/presentation/providers/omr_provider.dart';
import 'package:battuta/features/scanner/presentation/providers/scan_controller.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/entities/time_signature.dart';
import 'package:battuta/features/sharing/domain/entities/song_suggestion.dart';
import 'package:battuta/features/sharing/presentation/providers/sharing_providers.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:go_router/go_router.dart';

import 'fake_song_sharing.dart';

final onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

/// Songs in memory that count writes and can refuse them.
class RecordingSongs extends InMemorySongRepository {
  RecordingSongs({super.initialSongs});

  final saves = <Song>[];

  /// Which songs the next saves refuse.
  bool Function(Song song) refuse = (_) => false;

  /// Makes `getSongById` fail for another reason than "not there".
  bool lookupFails = false;

  /// When set, saves wait for it.
  Completer<void>? gate;

  @override
  Future<Either<Failure, Song>> saveSong(Song song) async {
    saves.add(song);
    await gate?.future;
    if (refuse(song)) return Left(BackendErrorCode.notOwner.failure());
    return super.saveSong(song);
  }

  @override
  Future<Either<Failure, Song>> getSongById(String id) async {
    if (lookupFails) return const Left(CacheFailure(message: 'disk gone'));
    return super.getSongById(id);
  }

  Future<List<Song>> get stored async =>
      (await getAllSongs()).getOrElse((_) => const []);
}

/// A search that answers when [answer] is called.
class SlowSearch extends FakeSongSharingRepository {
  Completer<Either<Failure, List<SongSuggestion>>>? _pending;

  bool get isWaiting => _pending != null;

  @override
  Future<Either<Failure, List<SongSuggestion>>> searchSongs(
    String query, {
    int limit = 8,
  }) => (_pending = Completer()).future;

  void answer() {
    _pending!.complete(const Right([]));
    _pending = null;
  }
}

class FakeCapture implements ImageCaptureService {
  @override
  Future<Uint8List?> captureFromCamera() async => onePixelPng;

  @override
  Future<Uint8List?> pickFromGallery() async => onePixelPng;

  @override
  Future<Uint8List?> cropStaffSnippet(
    Uint8List sourceBytes, {
    BuildContext? context,
  }) async => sourceBytes;
}

class FakeOmr implements OmrRepository {
  Score score = const Score(id: 'scan-1', title: 'Way Maker');
  PitchOnlyResult? snippet;

  /// When set, a full sheet analysis waits for it.
  Completer<void>? gate;

  @override
  Future<Either<Failure, Score>> extractFullLeadSheet({
    required Uint8List imageBytes,
    required String mimeType,
    String? modelName,
  }) async {
    await gate?.future;
    return Right(score);
  }

  @override
  Future<Either<Failure, PitchOnlyResult>> extractPitchOnlySection({
    required Uint8List imageBytes,
    required String mimeType,
    TimeSignature timeSignature = TimeSignature.fourFour,
    String? modelName,
  }) async => Right(snippet!);
}

/// The app around the screens that save songs. Pages sit in a shell, so a
/// dialog on the root navigator outlives the page that opened it.
class SaveApp {
  SaveApp({RecordingSongs? songs, this.search})
    : songs = songs ?? RecordingSongs(initialSongs: []);

  final RecordingSongs songs;
  final SlowSearch? search;
  final omr = FakeOmr();
  late GoRouter router;
  late ProviderContainer container;

  Future<void> pump(
    WidgetTester tester, {
    Widget? home,
    Locale locale = const Locale('en'),
    Size size = const Size(1024, 1600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    router = GoRouter(
      routes: [
        ShellRoute(
          builder: (_, _, child) => Scaffold(body: child),
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) =>
                  home ??
                  Scaffold(
                    body: Builder(
                      builder: (context) => TextButton(
                        onPressed: () => SongImportModal.show(context),
                        child: const Text('open import'),
                      ),
                    ),
                  ),
            ),
            GoRoute(
              path: '/other',
              builder: (_, _) => const Scaffold(body: Text('other page')),
            ),
            GoRoute(
              path: '/repertoire/:songId',
              builder: (_, s) =>
                  Scaffold(body: Text('detail ${s.pathParameters['songId']}')),
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          songRepositoryProvider.overrideWithValue(songs),
          imageCaptureServiceProvider.overrideWithValue(FakeCapture()),
          omrRepositoryProvider.overrideWithValue(omr),
          currentAccountIdProvider.overrideWithValue(
            search == null ? null : 'u-me',
          ),
          if (search != null)
            songSharingRepositoryProvider.overrideWithValue(search!),
        ],
        child: MaterialApp.router(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
  }
}

/// Analyzes the picture in the open scan sheet.
Future<void> analyzeScan(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('scan_analyze_btn')));
  await tester.pumpAndSettle();
}

/// Taps "Open in Repertoire" in the scan sheet.
Future<void> tapOpenInRepertoire(WidgetTester tester) async {
  final button = find.byKey(const ValueKey('open_in_repertoire_btn'));
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pump();
}

/// Serves [body] to every request made with `dart:io`.
class PageHttp extends HttpOverrides {
  PageHttp(this.body);
  final String body;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(body);
}

class _Client implements HttpClient {
  _Client(this.body);
  final String body;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _Request(body);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.body);
  final String body;

  @override
  HttpHeaders get headers => _Headers();

  @override
  Future<HttpClientResponse> close() async => _Response(body);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Headers implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.body);
  final String body;

  @override
  int get statusCode => 200;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(body)).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
