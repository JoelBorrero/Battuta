import 'dart:io';

import 'package:battuta/features/scanner/data/services/image_capture_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_cropper/image_cropper.dart';

/// A cropper that answers with [answer] and remembers what it was given.
class _FakeCropper extends Fake implements ImageCropper {
  _FakeCropper(this.answer);

  final Future<CroppedFile?> Function(String sourcePath) answer;
  String? sourcePath;

  @override
  Future<CroppedFile?> cropImage({
    required String sourcePath,
    int? maxWidth,
    int? maxHeight,
    CropAspectRatio? aspectRatio,
    ImageCompressFormat compressFormat = ImageCompressFormat.jpg,
    int compressQuality = 90,
    List<PlatformUiSettings>? uiSettings,
  }) {
    this.sourcePath = sourcePath;
    return answer(sourcePath);
  }
}

void main() {
  final source = Uint8List.fromList([1, 2, 3, 4]);

  test(
    'the cropper gets a real file and its result replaces the image',
    () async {
      final output = await Directory.systemTemp.createTemp('cropper_out');
      addTearDown(() => output.delete(recursive: true));
      Uint8List? seen;
      final cropper = _FakeCropper((path) async {
        final file = File(path);
        if (file.existsSync()) seen = file.readAsBytesSync();
        final cropped = File('${output.path}/cropped.jpg')
          ..writeAsBytesSync([9, 8]);
        return CroppedFile(cropped.path);
      });

      final result = await DefaultImageCaptureService(cropper: cropper)
          .cropStaffSnippet(source);

      expect(seen, source);
      expect(result, [9, 8]);
      expect(File(cropper.sourcePath!).existsSync(), isFalse);
      expect(File(cropper.sourcePath!).parent.existsSync(), isFalse);
    },
  );

  test('a cancelled crop returns nothing and leaves no file', () async {
    final cropper = _FakeCropper((_) async => null);

    final result = await DefaultImageCaptureService(cropper: cropper)
        .cropStaffSnippet(source);

    expect(result, isNull);
    expect(cropper.sourcePath, isNotEmpty);
    expect(File(cropper.sourcePath!).existsSync(), isFalse);
  });

  test('a cropper failure is reported, not swallowed', () async {
    final cropper = _FakeCropper(
      (_) async => throw PlatformException(code: 'crop_failed'),
    );

    await expectLater(
      DefaultImageCaptureService(cropper: cropper).cropStaffSnippet(source),
      throwsA(isA<PlatformException>()),
    );
    expect(File(cropper.sourcePath!).existsSync(), isFalse);
  });

  for (final error in <Object>[
    MissingPluginException(),
    UnimplementedError(),
  ]) {
    test(
      'without a native cropper (${error.runtimeType}) the image is kept',
      () async {
        final cropper = _FakeCropper((_) async => throw error);

        final result = await DefaultImageCaptureService(cropper: cropper)
            .cropStaffSnippet(source);

        expect(result, source);
        expect(File(cropper.sourcePath!).existsSync(), isFalse);
      },
    );
  }
}
