import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';

void main() {
  // Drift reads an epoch-milliseconds instant back as local time.
  final at = DateTime.utc(2026, 10, 27, 1).toLocal();
  final bundle = RemoteScienceBundle(
    photometry: const [],
    calibrations: const [],
    transparency: [
      TransparencySampleRow(
        id: 3,
        capturedImageId: 9,
        sessionId: 1,
        transparencyPercent: 81.5,
        extinctionCoefficient: 0.2,
        qualityBucket: 'good',
        confidence: 0.8,
        extinctionMeasured: false,
        timestamp: at,
      ),
    ],
    psfTiles: [
      PsfFieldTileRow(
        id: 1,
        capturedImageId: 9,
        sessionId: 1,
        tileRow: 1,
        tileCol: 2,
        starCount: 7,
        medianFwhm: 3.25,
        medianHfr: 1.5,
        medianEccentricity: 0.2,
        roundness: 0.9,
        timestamp: at,
      ),
    ],
    frameQuality: const [],
    tileMetrics: const [],
    residuals: [
      AstrometryResidualVectorRow(
        id: 2,
        capturedImageId: 9,
        sessionId: 1,
        x: 10.5,
        y: 20,
        dxArcsec: 0.25,
        dyArcsec: -0.5,
        magnitudeArcsec: 0.56,
        recommendationCode: 'tilt',
        timestamp: at,
      ),
    ],
    movingObjects: const [],
    lineRatios: const [],
  );

  test('a science bundle reads back what the host wrote', () {
    final wire =
        jsonDecode(jsonEncode(bundle.toWireJson())) as Map<String, dynamic>;
    expect(wire.keys, [
      'photometry',
      'calibrations',
      'transparency',
      'psfTiles',
      'frameQuality',
      'tileMetrics',
      'residuals',
      'movingObjects',
      'lineRatios',
    ]);
    final read = RemoteScienceBundle.fromWire(wire);
    expect(read.psfTiles, bundle.psfTiles);
    expect(read.residuals, bundle.residuals);
    expect(read.transparency, bundle.transparency);
    expect(read.photometry, isEmpty);
  });

  test('a science bundle missing a product or holding a non-object row is '
      'refused', () {
    final wire =
        jsonDecode(jsonEncode(bundle.toWireJson())) as Map<String, dynamic>;
    expect(
      () => RemoteScienceBundle.fromWire({...wire}..remove('lineRatios')),
      throwsFormatException,
    );
    expect(
      () => RemoteScienceBundle.fromWire({
        ...wire,
        'psfTiles': [1],
      }),
      throwsFormatException,
    );
  });
}
