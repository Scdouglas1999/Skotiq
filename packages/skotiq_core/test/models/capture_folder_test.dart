import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  test('a blank or absent path is no capture folder', () {
    for (final folder in [null, '', '   ']) {
      expect(captureFolderIsSet(folder), isFalse, reason: '"$folder"');
      expect(CaptureFolderReadiness.of(folder), CaptureFolderReadiness.notSet);
      expect(
        CaptureFolderReadiness.of(folder, missingOnHost: true),
        CaptureFolderReadiness.notSet,
      );
    }
  });

  test('a chosen folder is ready unless the imaging computer lacks it', () {
    expect(captureFolderIsSet(' /mnt/captures '), isTrue);
    expect(
      CaptureFolderReadiness.of('/mnt/captures'),
      CaptureFolderReadiness.ready,
    );
    expect(
      CaptureFolderReadiness.of('/mnt/captures', missingOnHost: true),
      CaptureFolderReadiness.notOnHost,
    );
  });
}
