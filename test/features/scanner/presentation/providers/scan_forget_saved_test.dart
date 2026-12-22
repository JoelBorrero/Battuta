import 'dart:async';

import 'package:battuta/features/scanner/data/services/image_capture_service.dart';
import 'package:battuta/features/scanner/domain/entities/pitch_only_result.dart';
import 'package:battuta/features/scanner/presentation/providers/scan_controller.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/save_harness.dart';

void main() {
  const saved = Score(id: 'a', title: 'A');
  late FakeOmr omr;
  late ProviderContainer container;
  late ScanController controller;
  ScanState state() => container.read(scanControllerProvider);

  setUp(() async {
    omr = FakeOmr()..score = saved;
    final scanner = ScanController(
      captureService: FakeCapture(),
      omrRepository: omr,
    );
    container = ProviderContainer(
      overrides: [scanControllerProvider.overrideWith(() => scanner)],
    );
    addTearDown(container.dispose);
    controller = container.read(scanControllerProvider.notifier);
    await controller.captureFromCamera();
    await controller.analyze();
  });

  test('clears everything once the shown result is saved', () {
    controller.forgetSaved(saved);
    expect(state().extractedScore, isNull);
    expect(state().hasImage, isFalse);
  });

  test('keeps a newer picture', () async {
    await controller.captureFromCamera();
    controller.forgetSaved(saved);
    expect(state().extractedScore, isNull);
    expect(state().hasImage, isTrue);
    expect(state().status, ScanStatus.idle);
  });

  test('keeps a newer picture that is being analyzed', () async {
    await controller.captureFromCamera();
    omr
      ..score = const Score(id: 'b', title: 'B')
      ..gate = Completer<void>();
    final analysis = controller.analyze();
    controller.forgetSaved(saved);
    expect(state().extractedScore, isNull);
    expect(state().hasImage, isTrue);
    expect(state().status, ScanStatus.analyzing);

    omr.gate!.complete();
    await analysis;
    expect(state().extractedScore?.id, 'b');
  });

  test('leaves a newer result alone', () async {
    omr.score = const Score(id: 'b', title: 'B');
    await controller.captureFromCamera();
    await controller.analyze();
    controller.forgetSaved(saved);
    expect(state().extractedScore?.id, 'b');
    expect(state().hasImage, isTrue);
  });

  test('keeps a newer snippet result', () async {
    omr.snippet = const PitchOnlyResult(
      sectionName: 'Coro',
      assumedClef: 'treble',
      measures: [],
    );
    controller.setScanMode(ScanMode.pitchOnlySnippet);
    await controller.captureFromCamera();
    await controller.analyze();
    controller.forgetSaved(saved);
    expect(state().extractedScore, isNull);
    expect(state().extractedPitchResult, isNotNull);
    expect(state().hasImage, isTrue);
  });
}
