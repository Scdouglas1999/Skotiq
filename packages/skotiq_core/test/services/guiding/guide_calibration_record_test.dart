import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/guiding/guide_calibration_record.dart';

void main() {
  // The field test of 2026-12-16: PHD2 held a calibration made on
  // 2026-10-20 at 1.414 arcsec per guide pixel, and nothing said how old it
  // was.
  final madeAt = DateTime.utc(2026, 10, 21, 1, 50, 55);
  final record = GuideCalibrationRecord(
    at: madeAt,
    raRate: 0.00209,
    decRate: 0.00205,
    rotationAngle: -141.6,
    pixelScale: 1.414,
    guideCamera: 'ZWO ASI120MM Mini',
    latitude: 40.0,
    longitude: -75.0,
  );
  final night = DateTime.utc(2026, 12, 17, 2, 47);

  GuideCalibrationStanding? standing({
    double raRate = 0.00209,
    double decRate = 0.00205,
    double rotationAngle = -141.6,
    GuideCalibrationRecord? recorded,
    double? pixelScale = 1.414,
    String? guideCamera = 'ZWO ASI120MM Mini',
    double latitude = 40.0,
    double longitude = -75.0,
    DateTime? siteMarkedNewAt,
  }) => guideCalibrationStanding(
    calibrated: true,
    raRate: raRate,
    decRate: decRate,
    rotationAngle: rotationAngle,
    record: recorded ?? record,
    now: night,
    pixelScale: pixelScale,
    guideCamera: guideCamera,
    latitude: latitude,
    longitude: longitude,
    siteMarkedNewAt: siteMarkedNewAt,
  );

  test('a calibration Skotiq saw made has its age, and nothing changed', () {
    final result = standing()!;
    expect(result.recorded, isTrue);
    expect(result.age!.inDays, 57);
    expect(result.differences, isEmpty);
  });

  test('a new calibration of the same setup is not taken for the recorded '
      'one', () {
    // Rates 1% apart, or the axis 3 degrees round, are another calibration.
    expect(standing(raRate: 0.00211)!.recorded, isFalse);
    expect(standing(rotationAngle: -138.6)!.recorded, isFalse);
    // An angle written the other way round the circle is the same angle.
    expect(standing(rotationAngle: 218.4)!.recorded, isTrue);
  });

  test('a calibration made in PHD2 alone has no age', () {
    final result = standing(raRate: 0.0031)!;
    expect(result.recorded, isFalse);
    expect(result.age, isNull);
  });

  test('says what changed: the camera, the scale, the site', () {
    final result = standing(
      pixelScale: 2.1,
      guideCamera: 'ZWO ASI290MM Mini',
      latitude: 40.8,
    )!;
    expect(result.differences, hasLength(3));
    expect(result.differences[0], contains('guide camera'));
    expect(result.differences[1], contains('1.41″ then, 2.10″ now'));
    expect(result.differences[2], contains('89 km away'));
  });

  test('a site marked new after the calibration makes it stale', () {
    final result = standing(siteMarkedNewAt: DateTime.utc(2026, 12, 16))!;
    expect(result.differences, ['the site was marked as new']);
  });

  test('no calibration, no standing', () {
    expect(
      guideCalibrationStanding(
        calibrated: false,
        raRate: null,
        decRate: null,
        record: record,
        now: night,
      ),
      isNull,
    );
  });

  test('a record reads back as written', () {
    final back = GuideCalibrationRecord.fromJson(record.toJson());
    expect(back.at, madeAt);
    expect(back.pixelScale, 1.414);
    expect(back.guideCamera, 'ZWO ASI120MM Mini');
  });
}
