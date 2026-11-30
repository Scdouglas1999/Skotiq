// The flat-wizard screen's exposure search, held to
// test_fixtures/flat_exposure_search.json. The sequencer's Flat Wizard node
// (sequencer/src/flat_wizard/search.rs) is tested against the same file.

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/services.dart';

import '../harness/fixture.dart';

class _Backend extends Mock implements SkotiqBackend {}

/// A panel whose mean ADU is a rate times the exposure, clipped at full scale
/// and read as a whole ADU.
class _LinearPanel extends FlatWizardService {
  _LinearPanel(this.aduPerSecond) : super(_Backend());

  final double aduPerSecond;
  final List<double> exposures = [];

  @override
  Future<({double? adu, FlatFrameCapture? outcome})> captureTestFrame({
    required String deviceId,
    required double exposureTime,
    int? gain,
    int? offset,
    String? filterName,
    int? filterPosition,
    String? filterWheelDeviceId,
    int binX = 1,
    int binY = 1,
    FlatCancelToken? cancelToken,
    Duration abortSettleTimeout = const Duration(seconds: 10),
    Duration? overallTimeout,
  }) async {
    exposures.add(exposureTime);
    final adu = (aduPerSecond * exposureTime).clamp(0.0, 65535.0).floor();
    return (adu: adu.toDouble(), outcome: null);
  }
}

void main() {
  final pinned = fixture('flat_exposure_search.json') as Map<String, dynamic>;
  double n(Map<String, dynamic> c, String key) => (c[key] as num).toDouble();

  test('each step is the pinned step', () {
    final service = FlatWizardService(_Backend());
    final steps = (pinned['steps'] as List).cast<Map<String, dynamic>>();
    expect(steps, isNotEmpty);
    for (final c in steps) {
      expect(
        service.calculateNextExposure(
          currentExposure: n(c, 'current'),
          currentAdu: n(c, 'adu'),
          targetAdu: n(c, 'target'),
          minExposure: n(c, 'min'),
          maxExposure: n(c, 'max'),
        ),
        closeTo(n(c, 'next'), 1e-12),
        reason: '$c',
      );
    }
  });

  test('a search takes the pinned exposures and ends the pinned way', () async {
    final searches = (pinned['searches'] as List).cast<Map<String, dynamic>>();
    expect(searches, isNotEmpty);
    for (final s in searches) {
      final panel = _LinearPanel(n(s, 'adu_per_second'));
      final result = await panel.calibrateFilter(
        deviceId: 'cam',
        filter: 'L',
        targetAdu: n(s, 'target'),
        tolerance: n(s, 'tolerance_percent'),
        minExposure: n(s, 'min'),
        maxExposure: n(s, 'max'),
        maxIterations: s['attempts'] as int,
      );
      final expected = (s['exposures'] as List)
          .map((e) => (e as num).toDouble())
          .toList();
      expect(panel.exposures.length, expected.length, reason: '$s');
      for (var i = 0; i < expected.length; i++) {
        expect(panel.exposures[i], closeTo(expected[i], 1e-9), reason: '$s');
      }
      switch (s['ends']) {
        case 'converged':
          expect(result.success, isTrue, reason: '$s');
        case 'not_converged':
          expect(result.success, isFalse);
          expect(
            result.errorMessage,
            FlatWizardService.notConvergedMessage(s['attempts'] as int),
          );
        default:
          expect(result.success, isFalse);
          expect(
            result.errorMessage,
            'Exposure limit reached outside the requested ADU tolerance',
          );
      }
    }
  });

  test('the first exposure is the pinned start', () async {
    for (final c in (pinned['start'] as List).cast<Map<String, dynamic>>()) {
      final panel = _LinearPanel(0);
      await panel.calibrateFilter(
        deviceId: 'cam',
        filter: 'L',
        targetAdu: 30000,
        tolerance: 5,
        minExposure: n(c, 'min'),
        maxExposure: n(c, 'max'),
        maxIterations: 1,
      );
      expect(panel.exposures.first, n(c, 'start'), reason: '$c');
    }
  });
}
