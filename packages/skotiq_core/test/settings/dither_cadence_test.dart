// How many frames apart a step dithers, as the run executes it.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/settings.dart';

const _appEvery3 = AppSettingsState(ditherEnabled: true, ditherEveryFrames: 3);
const _appOff = AppSettingsState(ditherEnabled: false, ditherEveryFrames: 3);

SmartExposureNode _lrgb() => SmartExposureNode(
  id: 'lrgb',
  plans: const [
    FilterPlan(filterName: 'L', count: 40, ditherEvery: 0),
    FilterPlan(filterName: 'R', count: 15, ditherEvery: 4),
    FilterPlan(filterName: 'G', count: 15),
  ],
);

void main() {
  group('an Exposure step', () {
    test('its own cadence wins over the app\'s', () {
      expect(ditherCadenceFor(ExposureNode(ditherEvery: 5), _appEvery3), 5);
    });

    test('without one it dithers on the app\'s while dithering is on', () {
      expect(ditherCadenceFor(ExposureNode(ditherEvery: null), _appEvery3), 3);
      expect(
        ditherCadenceFor(ExposureNode(ditherEvery: null), _appOff),
        isNull,
      );
    });

    test('a cadence of 0 is no dither', () {
      expect(
        ditherCadenceFor(ExposureNode(ditherEvery: 0), _appEvery3),
        isNull,
      );
    });

    test('calibration frames never dither', () {
      expect(
        ditherCadenceFor(
          ExposureNode(frameType: FrameType.dark, ditherEvery: 2),
          _appEvery3,
        ),
        isNull,
      );
    });
  });

  group('a Smart Exposure', () {
    test('dithers on the cadence of the filter it is exposing', () {
      expect(ditherCadenceFor(_lrgb(), _appEvery3, filter: 'R'), 4);
      expect(ditherCadenceFor(_lrgb(), _appEvery3, filter: 'L'), isNull);
      expect(
        ditherCadenceFor(_lrgb(), _appEvery3, filter: 'G'),
        isNull,
        reason: 'a plan takes no app fallback',
      );
    });

    test('names its first plan cadence when no filter of it is exposing', () {
      expect(ditherCadenceFor(_lrgb(), _appEvery3), 4);
      expect(ditherCadenceFor(_lrgb(), _appEvery3, filter: 'Ha'), 4);
    });

    test('with no plan cadence it never dithers, whatever the app says', () {
      final node = SmartExposureNode(
        id: 'lr',
        plans: const [
          FilterPlan(filterName: 'L', count: 10),
          FilterPlan(filterName: 'R', count: 10),
        ],
      );
      expect(ditherCadenceFor(node, _appEvery3), isNull);
    });
  });

  test('the cadence an Exposure step sends keeps 0 and calibration frames', () {
    expect(exposureDitherEvery(ExposureNode(ditherEvery: 0), _appEvery3), 0);
    expect(
      exposureDitherEvery(
        ExposureNode(frameType: FrameType.flat, ditherEvery: null),
        _appEvery3,
      ),
      3,
    );
  });
}
