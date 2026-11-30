// The stacking routes carry the sensor mode and demosaic as the words they
// carried as strings; each word reads back as its value and nothing else.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  test('every sensor mode and demosaic has its route word', () {
    expect(
      {for (final m in SensorMode.values) m: m.wireName},
      {SensorMode.mono: 'mono', SensorMode.osc: 'osc', SensorMode.auto: 'auto'},
    );
    expect(
      {for (final a in DebayerAlgorithm.values) a: a.wireName},
      {
        DebayerAlgorithm.bilinear: 'bilinear',
        DebayerAlgorithm.vng: 'vng',
        DebayerAlgorithm.superPixel: 'superpixel',
      },
    );
  });

  test('a route word reads back exactly', () {
    for (final mode in SensorMode.values) {
      expect(sensorModeFromWire(mode.wireName), mode);
    }
    for (final algorithm in DebayerAlgorithm.values) {
      expect(debayerAlgorithmFromWire(algorithm.wireName), algorithm);
    }
    expect(sensorModeFromWire('OSC'), isNull);
    expect(sensorModeFromWire('rgbw'), isNull);
    expect(debayerAlgorithmFromWire('superPixel'), isNull);
    expect(debayerAlgorithmFromWire('lanczos'), isNull);
  });

  test('the route body carries the words', () {
    const config = LiveStackingConfig(
      sensorMode: SensorMode.osc,
      demosaicQuality: DebayerAlgorithm.superPixel,
    );
    final body = config.toWireJson();
    expect(body['sensorMode'], 'osc');
    expect(body['demosaicQuality'], 'superpixel');
  });
}
