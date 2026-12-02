// The flat-wizard screen's exposure search is the sequencer's
// (sequencer/src/flat_wizard/search.rs, held to
// test_fixtures/flat_exposure_search.json). The stand-in these tests run it
// with is held to the same file.

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/backend/flat_exposure_steps.dart';

import 'package:skotiq_bridge/skotiq_bridge.dart' show RustLib, RustLibApi;

import '../harness/fixture.dart';
import '../harness/flat_exposure_steps.dart';

class _Backend extends Mock implements SkotiqBackend {}

/// A panel whose mean ADU is a rate times the exposure, clipped at full scale
/// and read as a whole ADU.
class _LinearPanel extends FlatWizardService {
  _LinearPanel(this.aduPerSecond, {FlatExposureSteps? search})
    : super(
        _Backend(),
        exposureSteps: search ?? const PinnedFlatExposureSteps(),
      );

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

/// The native flat search's three entries, answering fixed steps: start at
/// 0.5 s, then 1.5 s, which it then says cannot change.
class _NativeSearch extends Mock implements RustLibApi {
  final List<(double, double)> steps = [];

  @override
  double crateApiImagingFlatSearchApiFlatFirstExposure({
    required double minSecs,
    required double maxSecs,
  }) => 0.5;

  @override
  double crateApiImagingFlatSearchApiFlatNextExposure({
    required double currentSecs,
    required double adu,
    required double targetAdu,
    required double minSecs,
    required double maxSecs,
  }) {
    steps.add((currentSecs, adu));
    return 1.5;
  }

  @override
  bool crateApiImagingFlatSearchApiFlatExposureCannotChange({
    required double currentSecs,
    required double nextSecs,
  }) => currentSecs == 1.5;
}

void main() {
  final pinned = fixture('flat_exposure_search.json') as Map<String, dynamic>;
  double n(Map<String, dynamic> c, String key) => (c[key] as num).toDouble();

  test('the stand-in takes each pinned step', () {
    const search = PinnedFlatExposureSteps();
    final steps = (pinned['steps'] as List).cast<Map<String, dynamic>>();
    expect(steps, isNotEmpty);
    for (final c in steps) {
      expect(
        search.nextExposure(
          currentSecs: n(c, 'current'),
          adu: n(c, 'adu'),
          targetAdu: n(c, 'target'),
          minSecs: n(c, 'min'),
          maxSecs: n(c, 'max'),
        ),
        closeTo(n(c, 'next'), 1e-12),
        reason: '$c',
      );
    }
    for (final c in (pinned['start'] as List).cast<Map<String, dynamic>>()) {
      expect(
        search.firstExposure(minSecs: n(c, 'min'), maxSecs: n(c, 'max')),
        n(c, 'start'),
        reason: '$c',
      );
    }
  });

  test('the service searches with the native flat search', () async {
    final native = _NativeSearch();
    RustLib.initMock(api: native);
    final panel = _LinearPanel(10000, search: const NativeFlatExposureSteps());
    final result = await panel.calibrateFilter(
      deviceId: 'cam',
      filter: 'L',
      targetAdu: 30000,
      tolerance: 5,
      minExposure: 0.01,
      maxExposure: 10,
      maxIterations: 3,
    );

    expect(panel.exposures, [0.5, 1.5]);
    expect(native.steps, [(0.5, 5000.0), (1.5, 15000.0)]);
    expect(result.success, isFalse);
    expect(
      result.errorMessage,
      'Exposure limit reached outside the requested ADU tolerance',
    );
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
