// A host answer's time without an offset is UTC; a stored focus model's and a
// catalog's install time without one is the local wall clock that wrote it.
// The checks compare instants, so they hold in any zone; only a run in a zone
// other than UTC (TZ=Asia/Tokyo) tells the two readings apart.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show MosaicStartCorner;
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

final DateTime _instant = DateTime.utc(2026, 11, 12, 1, 9, 15);
const String _offsetless = '2026-11-12T01:09:15.000';

void _isInstant(DateTime? read) =>
    expect(read!.isAtSameMomentAs(_instant), isTrue, reason: '$read');

void main() {
  final local = _instant.toLocal();

  test('run vitals', () {
    final body = SequencerRunVitals(
      startTime: local,
      endTime: local,
      framesCaptured: 0,
      framesRejected: 0,
      integrationSecs: 0,
      triggerFires: 0,
      autofocusRuns: 0,
      meridianFlips: 0,
      ditherCount: 0,
    ).toJson();
    final read = SequencerRunVitals.fromJson({
      ...body,
      'startTime': _offsetless,
      'endTime': _offsetless,
    });
    _isInstant(read.startTime);
    _isInstant(read.endTime);
  });

  test('a checkpoint', () {
    final body = CheckpointInfo(
      sequenceName: 'M31',
      timestamp: local,
      completedExposures: 0,
      completedIntegrationSecs: 0,
      canResume: true,
      ageSeconds: 0,
    ).toJson();
    _isInstant(
      CheckpointInfo.fromJson({...body, 'timestamp': _offsetless}).timestamp,
    );
  });

  test('an end-of-night cap deadline', () {
    _isInstant(
      EonStatus.fromHostJson({
        ...EonStatus(phase: EonPhase.values.last, capDeadline: local).toJson(),
        'capDeadline': _offsetless,
      })!.capDeadline,
    );
  });

  test('a weather verdict', () {
    final state = WeatherSafetyState.initial();
    final read = WeatherSafetyState.fromJson({
      ...state.toJson(),
      'lastEvaluation': _offsetless,
    });
    _isInstant(read.lastEvaluation);
  });

  test('a host dark-library row', () {
    _isInstant(
      darkLibraryEntryFromHostRow({
        'id': 1,
        'filePath': '/d/a.fits',
        'exposureTime': 60,
        'binX': 1,
        'binY': 1,
        'frameType': 'dark',
        'createdAt': _offsetless,
      }).createdAt,
    );
  });

  test('a shared calibration master', () {
    _isInstant(
      SharedCalibrationMaster.fromJson({'createdAt': _offsetless}).createdAt,
    );
  });

  test('a session row', () {
    final row = imagingSessionToWire(
      ImagingSession(
        id: 7,
        name: 'M42',
        startTime: local,
        endTime: local,
        totalExposures: 0,
        successfulExposures: 0,
        failedExposures: 0,
        totalIntegrationSecs: 0,
        autofocusCount: 0,
        status: 'completed',
      ),
    );
    final read = imagingSessionFromWire({
      ...row,
      'startTime': _offsetless,
      'endTime': _offsetless,
    });
    _isInstant(read.startTime);
    _isInstant(read.endTime);
  });

  test('a mosaic project', () {
    final body = MosaicProjectWire.project(
      MosaicProject(
        id: 7,
        targetId: 3,
        name: 'Veil',
        rows: 1,
        cols: 2,
        overlapPct: 15,
        positionAngleDeg: 0,
        startCorner: MosaicStartCorner.bottomRight,
        serpentine: false,
        status: MosaicProjectStatus.values.first,
        createdAt: local,
        updatedAt: local,
      ),
    );
    final read = MosaicProjectWire.projectFrom({
      ...body,
      'createdAt': _offsetless,
      'updatedAt': _offsetless,
    });
    _isInstant(read.createdAt);
    _isInstant(read.updatedAt);
  });

  group('stored and catalog times without an offset stay local', () {
    final wallClock = DateTime(2026, 11, 12, 1, 9, 15);

    test('a stored focus model', () {
      final model = FocusModel.fromJson({
        'slope': 1.0,
        'intercept': 0.0,
        'rSquared': 0.9,
        'dataPointCount': 5,
        'lastUpdated': _offsetless,
      });
      expect(model.lastUpdated, wallClock);
      final point = FocusHistoryPoint.fromJson({
        'timestamp': _offsetless,
        'temperature': 4.0,
        'position': 1000,
        'hfr': 2.0,
      });
      expect(point.timestamp, wallClock);
    });

    test('a catalog install time', () {
      final status = RemoteCatalogStatus.fromJson({
        'name': 'gaia',
        'installedAt': _offsetless,
        'lastVerified': _offsetless,
      });
      expect(status.installedAt, wallClock);
      expect(status.lastVerified, wallClock);
    });
  });
}
