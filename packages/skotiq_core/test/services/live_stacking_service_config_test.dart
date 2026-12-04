// Tests for the OSC / color-aware value types on LiveStackingService.
//
// Covers:
//   * LiveStackingConfig defaults match the historic mono behavior.
//   * LiveStackingConfig round-trips the color fields through copyWith.
//   * LiveStackingConfig value equality / hashCode account for color fields.
//   * LiveStackingResult defaults to a single channel (monochrome).

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire_models.dart';
// Import the implementation path directly rather than the package barrel: the
// barrel transitively pulls in the OSC seam/orchestrator wiring (sibling
// components), so importing it here would couple this value-type test to
// unrelated source. Same direct-path convention as the other service tests.
import 'package:skotiq_core/src/models/imaging/live_stacking_models.dart';

void main() {
  test('Temporal Flats default on and survive preset and wire round trips', () {
    const config = LiveStackingConfig();
    expect(config.temporalFlatsEnabled, isTrue);
    final off = config.copyWith(temporalFlatsEnabled: false);
    expect(off, isNot(config));
    final old = Map<String, dynamic>.from(config.toWireJson())
      ..remove('temporalFlatsEnabled');
    expect(
      LiveStackingConfig.fromWire(
        LiveStackConfigWire.fromJson(old),
      ).temporalFlatsEnabled,
      isTrue,
    );
    expect(
      LiveStackingConfig.fromWire(
        LiveStackConfigWire.fromJson(off.toWireJson()),
      ).temporalFlatsEnabled,
      isFalse,
    );
    expect(
      LiveStackingPreset.balanced.applyTo(off).temporalFlatsEnabled,
      isFalse,
    );
  });

  group('LiveStackingConfig color fields', () {
    test('defaults preserve historic mono behavior', () {
      const config = LiveStackingConfig();

      expect(config.sensorMode, SensorMode.mono);
      expect(config.bayerPattern, isNull);
      expect(config.demosaicQuality, DebayerAlgorithm.bilinear);
    });

    test('copyWith round-trips the color fields', () {
      const base = LiveStackingConfig();

      final osc = base.copyWith(
        sensorMode: SensorMode.osc,
        bayerPattern: 'RGGB',
        demosaicQuality: DebayerAlgorithm.vng,
      );

      expect(osc.sensorMode, SensorMode.osc);
      expect(osc.bayerPattern, 'RGGB');
      expect(osc.demosaicQuality, DebayerAlgorithm.vng);

      // Non-color fields are untouched.
      expect(osc.sigmaClipEnabled, base.sigmaClipEnabled);
      expect(osc.sigmaClipThreshold, base.sigmaClipThreshold);
      expect(osc.maxMatchStars, base.maxMatchStars);
      expect(osc.matchRadiusPx, base.matchRadiusPx);
      expect(osc.matchFluxTolerance, base.matchFluxTolerance);
      expect(osc.minMatchedPairs, base.minMatchedPairs);
    });

    test('copyWith with no color args keeps existing color values', () {
      const color = LiveStackingConfig(
        sensorMode: SensorMode.osc,
        bayerPattern: 'BGGR',
        demosaicQuality: DebayerAlgorithm.superPixel,
      );

      final tweaked = color.copyWith(maxMatchStars: 250);

      expect(tweaked.maxMatchStars, 250);
      expect(tweaked.sensorMode, SensorMode.osc);
      expect(tweaked.bayerPattern, 'BGGR');
      expect(tweaked.demosaicQuality, DebayerAlgorithm.superPixel);
    });

    test('copyWith can explicitly clear a Bayer-pattern override', () {
      const color = LiveStackingConfig(
        sensorMode: SensorMode.auto,
        bayerPattern: 'BGGR',
      );

      final automatic = color.copyWith(clearBayerPattern: true);

      expect(automatic.sensorMode, SensorMode.auto);
      expect(automatic.bayerPattern, isNull);
    });

    test('value equality and hashCode account for color fields', () {
      const a = LiveStackingConfig(
        sensorMode: SensorMode.osc,
        bayerPattern: 'GRBG',
        demosaicQuality: DebayerAlgorithm.vng,
      );
      const b = LiveStackingConfig(
        sensorMode: SensorMode.osc,
        bayerPattern: 'GRBG',
        demosaicQuality: DebayerAlgorithm.vng,
      );
      const differentPattern = LiveStackingConfig(
        sensorMode: SensorMode.osc,
        bayerPattern: 'GBRG',
        demosaicQuality: DebayerAlgorithm.vng,
      );
      const differentMode = LiveStackingConfig(
        sensorMode: SensorMode.mono,
        bayerPattern: 'GRBG',
        demosaicQuality: DebayerAlgorithm.vng,
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));

      expect(a, isNot(equals(differentPattern)));
      expect(a, isNot(equals(differentMode)));
    });

    test('default config equals an explicitly mono config', () {
      const defaulted = LiveStackingConfig();
      const explicitMono = LiveStackingConfig(
        sensorMode: SensorMode.mono,
        demosaicQuality: DebayerAlgorithm.bilinear,
      );

      expect(defaulted, equals(explicitMono));
      expect(defaulted.hashCode, equals(explicitMono.hashCode));
    });
  });

  group('LiveStackingResult channels', () {
    test('defaults to a single (monochrome) channel', () {
      const result = LiveStackingResult(
        width: 64,
        height: 48,
        data: <int>[],
        stats: LiveStackingStats(),
      );

      expect(result.channels, 1);
    });

    test('accepts an explicit three-channel (OSC) result', () {
      const result = LiveStackingResult(
        width: 64,
        height: 48,
        channels: 3,
        data: <int>[],
        stats: LiveStackingStats(),
      );

      expect(result.channels, 3);
    });
  });
}
