// Panel flats hold one short exposure and tune the panel brightness to the
// target; the exposure moves only when brightness alone cannot get there, and
// a panel that runs out of range at either end says so in plain words.

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/services.dart';
import '../harness/flat_exposure_steps.dart';

class _Backend extends Mock implements SkotiqBackend {}

/// A panel whose flat level is a pedestal plus a rate per unit of
/// brightness and second, clipped at full scale.
class _Panel extends FlatWizardService {
  _Panel({required this.aduPerBrightnessSecond})
    : super(_Backend(), exposureSteps: const PinnedFlatExposureSteps());

  final double aduPerBrightnessSecond;
  static const double pedestal = 500;
  int brightness = 0;
  final List<int> brightnessSet = [];
  final List<double> exposures = [];

  Future<void> setBrightness(int value) async {
    brightnessSet.add(value);
    brightness = value;
  }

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
    final adu = (pedestal + aduPerBrightnessSecond * brightness * exposureTime)
        .clamp(0.0, 65535.0);
    return (adu: adu, outcome: null);
  }
}

Future<FlatResult> _run(
  _Panel panel, {
  int? startBrightness,
  double minExposure = 0.01,
  double maxExposure = 10,
  int maxIterations = 20,
}) => panel.calibrateFilterWithPanel(
  deviceId: 'cam',
  filter: 'L',
  targetAdu: 32768,
  tolerance: 5,
  minExposure: minExposure,
  maxExposure: maxExposure,
  panelExposure: 1,
  maxBrightness: 255,
  startBrightness: startBrightness,
  setBrightness: panel.setBrightness,
  maxIterations: maxIterations,
);

void main() {
  test('tunes the brightness and keeps the panel exposure', () async {
    final panel = _Panel(aduPerBrightnessSecond: 180);
    final result = await _run(panel);

    expect(result.success, isTrue, reason: result.errorMessage);
    expect(panel.exposures.toSet(), {1.0});
    expect(result.exposure, 1.0);
    expect(result.panelBrightness, inInclusiveRange(170, 190));
    expect(result.note, contains('Brightness ${result.panelBrightness}'));
  });

  test('starts from the learned brightness', () async {
    final panel = _Panel(aduPerBrightnessSecond: 180);
    final result = await _run(panel, startBrightness: 180);

    expect(result.success, isTrue);
    expect(panel.brightnessSet, [180]);
  });

  test('a panel too dim at full brightness lengthens the exposure', () async {
    final panel = _Panel(aduPerBrightnessSecond: 40);
    final result = await _run(panel);

    expect(result.success, isTrue, reason: result.errorMessage);
    expect(result.panelBrightness, 255);
    expect(result.exposure, greaterThan(1.0));
    expect(result.note, contains('Full brightness (255) was too dim'));
  });

  test(
    'a panel too bright at the lowest brightness shortens the exposure',
    () async {
      final panel = _Panel(aduPerBrightnessSecond: 60000);
      final result = await _run(panel);

      expect(result.success, isTrue, reason: result.errorMessage);
      expect(result.panelBrightness, 1);
      expect(result.exposure, lessThan(1.0));
      expect(result.note, contains('lowest brightness (1) was too bright'));
    },
  );

  test('too dim at full brightness and the longest exposure says so', () async {
    final panel = _Panel(aduPerBrightnessSecond: 2);
    final result = await _run(panel, maxExposure: 5);

    expect(result.success, isFalse);
    expect(result.panelLimit, FlatPanelLimit.tooDim);
    expect(result.errorMessage, contains('The panel is too dim'));
    expect(result.errorMessage, contains('Raise the longest exposure'));
  });

  test(
    'too bright at the lowest brightness and the shortest exposure says so',
    () async {
      final panel = _Panel(aduPerBrightnessSecond: 6e6);
      final result = await _run(panel, minExposure: 0.01);

      expect(result.success, isFalse);
      expect(result.panelLimit, FlatPanelLimit.tooBright);
      expect(result.errorMessage, contains('The panel is too bright'));
      expect(result.errorMessage, contains('diffuser'));
    },
  );

  test(
    'settles the exposure when no whole brightness lands in the band',
    () async {
      // Brightness 3 reads 16% low and 4 reads 11% high: neither is in ±5%.
      final panel = _Panel(aduPerBrightnessSecond: 9000);
      final result = await _run(panel);

      expect(result.success, isTrue, reason: result.errorMessage);
      expect(result.exposure, isNot(1.0));
      expect(result.note, contains('No whole brightness step'));
    },
  );

  test(
    'a search out of attempts reports the last brightness it measured',
    () async {
      final panel = _Panel(aduPerBrightnessSecond: 180);
      final result = await _run(panel, startBrightness: 40, maxIterations: 1);

      expect(result.success, isFalse);
      expect(result.panelBrightness, 40);
      expect(result.adu, closeTo(500 + 180 * 40, 1));
    },
  );

  test('a panel that fails to light stops the run', () async {
    final panel = _Panel(aduPerBrightnessSecond: 180);
    final result = await panel.calibrateFilterWithPanel(
      deviceId: 'cam',
      filter: 'L',
      targetAdu: 32768,
      tolerance: 5,
      minExposure: 0.01,
      maxExposure: 10,
      panelExposure: 1,
      maxBrightness: 255,
      setBrightness: (_) async => throw const FlatPanelException('no answer'),
    );

    expect(result.haltRun, isTrue);
    expect(result.errorMessage, 'no answer');
  });
}
