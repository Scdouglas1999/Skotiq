/// Rows of the `AtlasApi` routes: the host writes them with the `*ToWire`
/// functions, a linked client reads them with the matching `*FromWireJson`
/// function. Times travel as UTC ISO-8601 strings, not the Drift epoch-millis.
library;

import '../../database/database.dart';
import '../../database/tables/sky_atlas_tables.dart' show skyAtlasHealpixOrder;
import 'sky_atlas_models.dart';

/// `GET /api/atlas/regions` rows and the `region` of `GET /api/atlas/region/<id>`.
Map<String, dynamic> skyAtlasRegionToWire(SkyAtlasRegionRow region) => {
  'id': region.id,
  'name': region.name,
  'kind': region.kind,
  'centerRaDeg': region.centerRaDeg,
  'centerDecDeg': region.centerDecDeg,
  'radiusDeg': region.radiusDeg,
  'targetId': region.targetId,
  'tileCount': region.tileCount,
  'integrationSeconds': region.integrationSeconds,
  'createdAt': region.createdAt.toUtc().toIso8601String(),
};

SkyAtlasRegionRow skyAtlasRegionFromWireJson(Map<String, dynamic> json) {
  return SkyAtlasRegionRow(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String,
    kind: json['kind'] as String,
    centerRaDeg: (json['centerRaDeg'] as num).toDouble(),
    centerDecDeg: (json['centerDecDeg'] as num).toDouble(),
    radiusDeg: (json['radiusDeg'] as num).toDouble(),
    targetId: (json['targetId'] as num?)?.toInt(),
    tileCount: (json['tileCount'] as num?)?.toInt() ?? 0,
    integrationSeconds: (json['integrationSeconds'] as num?)?.toDouble() ?? 0.0,
    createdAt:
        DateTime.tryParse(json['createdAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );
}

/// `GET /api/atlas/coverage` rows, in the bridge's key names
/// (`centerRa` / `centerDec`) that [AtlasTileCoverage.fromJson] reads.
Map<String, dynamic> atlasTileCoverageToWire(AtlasTileCoverage tile) => {
  'tileId': tile.tileId,
  'centerRa': tile.centerRaDeg,
  'centerDec': tile.centerDecDeg,
  'coverageMean': tile.coverageMean,
  'totalFrames': tile.totalFrames,
  'integrationSeconds': tile.integrationSeconds,
  'lastFoldIso': tile.lastFoldIso,
  'channels': tile.channels,
};

/// The `tiles` of `GET /api/atlas/region/<id>`: the tile identity, center,
/// own-light totals and the blended swarm-overlay depth.
Map<String, dynamic> skyTileRowToWire(SkyTileRow tile) => {
  'id': tile.id,
  'tileId': tile.tileId,
  'healpixOrder': tile.healpixOrder,
  'channels': tile.channels,
  'centerRaDeg': tile.centerRaDeg,
  'centerDecDeg': tile.centerDecDeg,
  'coverageMean': tile.coverageMean,
  'totalFrames': tile.totalFrames,
  'integrationSeconds': tile.integrationSeconds,
  'swarmOverlayFrames': tile.swarmOverlayFrames,
  'swarmOverlayIntegrationSeconds': tile.swarmOverlayIntegrationSeconds,
  'regionId': tile.regionId,
};

/// Reads the fields the region detail shows; the sidecar path and creation
/// time stay on the host.
SkyTileRow skyTileRowFromWireJson(Map<String, dynamic> json) {
  return SkyTileRow(
    id: (json['id'] as num?)?.toInt() ?? 0,
    tileId: (json['tileId'] as num).toInt(),
    healpixOrder:
        (json['healpixOrder'] as num?)?.toInt() ?? skyAtlasHealpixOrder,
    channels: (json['channels'] as num?)?.toInt() ?? 1,
    centerRaDeg: (json['centerRaDeg'] as num?)?.toDouble() ?? 0.0,
    centerDecDeg: (json['centerDecDeg'] as num?)?.toDouble() ?? 0.0,
    coverageMean: (json['coverageMean'] as num?)?.toDouble() ?? 0.0,
    totalFrames: (json['totalFrames'] as num?)?.toInt() ?? 0,
    integrationSeconds: (json['integrationSeconds'] as num?)?.toDouble() ?? 0.0,
    swarmOverlayFrames: (json['swarmOverlayFrames'] as num?)?.toInt() ?? 0,
    swarmOverlayIntegrationSeconds:
        (json['swarmOverlayIntegrationSeconds'] as num?)?.toDouble() ?? 0.0,
    sidecarPath: '',
    regionId: (json['regionId'] as num?)?.toInt(),
    createdAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );
}

/// The `folds` of `GET /api/atlas/region/<id>/timeline`.
Map<String, dynamic> skyAtlasFoldRowToWire(SkyAtlasFoldRow fold) => {
  'id': fold.id,
  'tileId': fold.tileId,
  'healpixOrder': fold.healpixOrder,
  'sessionId': fold.sessionId,
  'foldedAt': fold.foldedAt.toUtc().toIso8601String(),
  'framesAdded': fold.framesAdded,
  'weightAdded': fold.weightAdded,
  'integrationSecondsAdded': fold.integrationSecondsAdded,
  'rejected': fold.rejected,
  'contributor': fold.contributor,
  'label': fold.label,
};

SkyAtlasFoldRow skyAtlasFoldRowFromWireJson(Map<String, dynamic> json) {
  return SkyAtlasFoldRow(
    id: (json['id'] as num?)?.toInt() ?? 0,
    tileId: (json['tileId'] as num).toInt(),
    healpixOrder:
        (json['healpixOrder'] as num?)?.toInt() ?? skyAtlasHealpixOrder,
    sessionId: (json['sessionId'] as num?)?.toInt(),
    foldedAt:
        DateTime.tryParse(json['foldedAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    framesAdded: (json['framesAdded'] as num?)?.toInt() ?? 0,
    weightAdded: (json['weightAdded'] as num?)?.toDouble() ?? 0.0,
    integrationSecondsAdded:
        (json['integrationSecondsAdded'] as num?)?.toDouble() ?? 0.0,
    rejected: (json['rejected'] as num?)?.toInt() ?? 0,
    contributor: json['contributor'] as String? ?? '',
    label: json['label'] as String? ?? '',
  );
}
