// One dark-exposure rule on both sides: the native light calibration reads
// `test_fixtures/dark_exposure_match_cases.json` too.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/calibration/calibration_library_models.dart';
import 'package:skotiq_core/src/services/calibration/calibration_selection.dart';

import '../../harness/fixture.dart';

void main() {
  final rule = fixture('dark_exposure_match_cases.json')! as Map;

  test('the fraction is the native side\'s', () {
    expect(darkExposureFraction, rule['fraction']);
  });

  test('a dark within the fraction is subtracted as it is; any other needs '
      'a bias', () {
    for (final raw in rule['cases'] as List) {
      final c = raw as Map;
      final lightS = (c['light_s'] as num).toDouble();
      final darkS = (c['dark_s'] as num).toDouble();
      final label = 'light $lightS s, dark $darkS s';
      final dark = CalibrationMasterRecord(
        type: CalibrationMasterType.dark,
        id: 1,
        filePath: '/darks/dark.fits',
        isMaster: true,
        exposureSeconds: darkS,
        createdAt: DateTime.utc(2026),
      );
      final picked = lightDarkAndBias(
        dark: dark,
        biasPath: null,
        exposureSeconds: lightS,
      );
      if (c['same'] == true) {
        expect(picked.darkPath, dark.filePath, reason: label);
        expect(picked.scaleDark, isFalse, reason: label);
        expect(picked.warning, isNull, reason: label);
      } else {
        expect(picked.darkPath, isNull, reason: label);
        expect(picked.warning, isNotNull, reason: label);
      }
    }
  });
}
