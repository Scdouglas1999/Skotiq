// Each atlas row the host writes reads back on a linked client as the row the
// host holds, through JSON text as it crosses the link.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/services.dart';

Map<String, dynamic> _overTheLink(Map<String, dynamic> body) =>
    jsonDecode(jsonEncode(body)) as Map<String, dynamic>;

void main() {
  test('a region', () {
    final region = SkyAtlasRegionRow(
      id: 7,
      name: 'Orion',
      kind: 'target',
      centerRaDeg: 83.82,
      centerDecDeg: -5.39,
      radiusDeg: 2.5,
      targetId: 99,
      tileCount: 12,
      integrationSeconds: 3600,
      createdAt: DateTime.utc(2026, 11, 30, 22, 30),
    );
    final read = skyAtlasRegionFromWireJson(
      _overTheLink(skyAtlasRegionToWire(region)),
    );
    expect(read.copyWith(createdAt: region.createdAt), region);
    expect(read.createdAt.isAtSameMomentAs(region.createdAt), isTrue);
  });

  test('a region tile, without the host-only sidecar and creation time', () {
    final tile = SkyTileRow(
      id: 3,
      tileId: 42,
      healpixOrder: 9,
      channels: 3,
      centerRaDeg: 83.6,
      centerDecDeg: -5.4,
      coverageMean: 0.8,
      totalFrames: 40,
      integrationSeconds: 7200,
      swarmOverlayFrames: 5,
      swarmOverlayIntegrationSeconds: 900,
      sidecarPath: '/atlas/42.json',
      regionId: 7,
      createdAt: DateTime.utc(2026, 11, 30),
    );
    expect(
      skyTileRowFromWireJson(_overTheLink(skyTileRowToWire(tile))),
      tile.copyWith(
        sidecarPath: '',
        createdAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      ),
    );
  });

  test('a fold', () {
    final fold = SkyAtlasFoldRow(
      id: 5,
      tileId: 42,
      healpixOrder: 9,
      sessionId: 7,
      foldedAt: DateTime.utc(2026, 11, 30, 23, 5),
      framesAdded: 4,
      weightAdded: 4,
      integrationSecondsAdded: 1200,
      rejected: 1,
      contributor: 'self',
      label: '2026-11-30',
    );
    final read = skyAtlasFoldRowFromWireJson(
      _overTheLink(skyAtlasFoldRowToWire(fold)),
    );
    expect(read.copyWith(foldedAt: fold.foldedAt), fold);
    expect(read.foldedAt.isAtSameMomentAs(fold.foldedAt), isTrue);
  });

  test('a coverage row', () {
    const tile = AtlasTileCoverage(
      tileId: 42,
      centerRaDeg: 83.6,
      centerDecDeg: -5.4,
      coverageMean: 0.8,
      totalFrames: 40,
      integrationSeconds: 7200,
      lastFoldIso: '2026-11-30T23:05:00.000Z',
      channels: 3,
    );
    final read = AtlasTileCoverage.fromJson(
      _overTheLink(atlasTileCoverageToWire(tile)),
    );
    expect(read.toJson(), tile.toJson());
  });
}
