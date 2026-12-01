import 'package:skotiq_remote_protocol/wire_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a plate-solve start names its job', () {
    expect(
      const PlateSolveStarted(
        jobId: 'j1',
        status: 'queued',
        operation: 'plate_solve',
      ).toJson(),
      {'jobId': 'j1', 'status': 'queued', 'operation': 'plate_solve'},
    );
  });

  test('fits dimensions read back what the host wrote', () {
    final json = const FitsDimensions(width: 6248, height: 4176).toJson();
    expect(json, {'width': 6248, 'height': 4176});
    final read = FitsDimensions.fromJson(json);
    expect((read.width, read.height), (6248, 4176));
    expect(
      () => FitsDimensions.fromJson({'width': 'wide', 'height': 1}),
      throwsFormatException,
    );
  });

  test('a solver version reads back what the host wrote', () {
    final json = const PlateSolverVersion(
      path: '/opt/astap/astap',
      flavour: 'ASTAP',
      versionLine: 'ASTAP 2024.05',
    ).toJson();
    expect(json, {
      'path': '/opt/astap/astap',
      'flavour': 'ASTAP',
      'versionLine': 'ASTAP 2024.05',
    });
    expect(PlateSolverVersion.fromJson(json).versionLine, 'ASTAP 2024.05');
  });

  test('a saved frame names where it went', () {
    expect(const FitsSaved().toJson(), {'status': 'saved'});
    final json = const FitsSaved(path: '/data/a.fits').toJson();
    expect(json, {'status': 'saved', 'path': '/data/a.fits'});
    expect(FitsSaved.fromJson(json).path, '/data/a.fits');
    expect(
      () => FitsSaved.fromJson({'status': 'saved', 'path': ''}),
      throwsFormatException,
    );
  });

  test('a cleared image and a calibrated file', () {
    expect(const DeviceImageCleared().toJson(), {'status': 'cleared'});
    expect(
      const CalibratedFile(outputPath: '/o.fits', darkUsed: '/d.fits').toJson(),
      {
        'outputPath': '/o.fits',
        'darkApplied': true,
        'flatApplied': false,
        'biasApplied': false,
        'darkUsed': '/d.fits',
        'flatUsed': null,
        'biasUsed': null,
      },
    );
  });
}
