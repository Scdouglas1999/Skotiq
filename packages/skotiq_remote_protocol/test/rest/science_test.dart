import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire_models.dart';

void main() {
  test('line ratios name their frames, or say the session lacks one', () {
    const made = LineRatiosGenerated(['ha.fits', 'oiii.fits', 'sii.fits']);
    expect(made.toJson(), {
      'status': 'generated',
      'files': ['ha.fits', 'oiii.fits', 'sii.fits'],
    });
    expect(LineRatiosGenerated.fromJson(made.toJson()).files, made.files);
    const missing = LineRatiosGenerated(null);
    expect(missing.toJson(), {'status': 'missingFrames'});
    expect(LineRatiosGenerated.fromJson(missing.toJson()).files, isNull);
    expect(
      () => LineRatiosGenerated.fromJson({'status': 'generated'}),
      throwsFormatException,
    );
    expect(
      () => LineRatiosGenerated.fromJson({'status': 'later'}),
      throwsFormatException,
    );
  });

  test('a science report and the default session read back', () {
    expect(
      ScienceReportText.fromJson(
        const ScienceReportText('# M31').toJson(),
      ).markdown,
      '# M31',
    );
    expect(() => ScienceReportText.fromJson({}), throwsFormatException);
    expect(const ScienceDefaultSession(null).toJson(), {'sessionId': null});
    expect(
      ScienceDefaultSession.fromJson(
        const ScienceDefaultSession(7).toJson(),
      ).sessionId,
      7,
    );
    expect(
      () => ScienceDefaultSession.fromJson({'sessionId': 'seven'}),
      throwsFormatException,
    );
  });
}
