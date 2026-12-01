import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

Map<String, dynamic> _overTheWire(Map<String, Object?> body) =>
    jsonDecode(jsonEncode(body)) as Map<String, dynamic>;

void main() {
  test('a star image crosses the link whole', () {
    final image = Phd2StarImage(
      frame: 41,
      width: 2,
      height: 1,
      starX: 0.5,
      starY: 0.25,
      pixels: Uint8List.fromList([1, 2, 3, 4]),
    );
    final read = phd2StarImageFromWire(_overTheWire(image.toWireJson()));
    expect(read.frame, 41);
    expect((read.width, read.height), (2, 1));
    expect((read.starX, read.starY), (0.5, 0.25));
    expect(read.pixels, [1, 2, 3, 4]);
  });

  test('an uncalibrated guider has no angle or rates', () {
    final read = phd2CalibrationFromWire(
      _overTheWire(const Phd2CalibrationData().toWireJson()),
    );
    expect(read.isCalibrated, isFalse);
    expect(read.rotationAngle, isNull);
    expect(read.raRate, isNull);
  });

  test('a calibration keeps its angle and rates', () {
    final read = phd2CalibrationFromWire(
      _overTheWire(
        const Phd2CalibrationData(
          isCalibrated: true,
          rotationAngle: 92.5,
          raRate: 0.012,
          decRate: 0.011,
        ).toWireJson(),
      ),
    );
    expect(read.rotationAngle, 92.5);
    expect((read.raRate, read.decRate), (0.012, 0.011));
  });

  test('a calibration body without its flag is refused', () {
    expect(() => phd2CalibrationFromWire({}), throwsFormatException);
  });
}
