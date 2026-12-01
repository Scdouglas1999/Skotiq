import '../../database/database.dart' show PsfFieldTileRow;
import '../../utils/sample_stats.dart';

/// A frame's FWHM and eccentricity from its PSF field tiles.
typedef PsfFrameMetric = ({double? fwhm, double? eccentricity});

/// Each frame's [PsfFrameMetric]: the median over its tiles that found stars,
/// skipping values that are not positive and finite. Tiles without a frame
/// id, and frames outside [frameIds] when given, are left out, as are frames
/// with neither value.
Map<int, PsfFrameMetric> psfMetricsByFrame(
  Iterable<PsfFieldTileRow> tiles, {
  Set<int>? frameIds,
}) {
  final fwhms = <int, List<double>>{};
  final eccentricities = <int, List<double>>{};
  for (final tile in tiles) {
    final id = tile.capturedImageId;
    if (id == null || tile.starCount <= 0) continue;
    if (frameIds != null && !frameIds.contains(id)) continue;
    if (_usable(tile.medianFwhm)) {
      (fwhms[id] ??= []).add(tile.medianFwhm);
    }
    if (_usable(tile.medianEccentricity)) {
      (eccentricities[id] ??= []).add(tile.medianEccentricity);
    }
  }
  return {
    for (final id in {...fwhms.keys, ...eccentricities.keys})
      id: (
        fwhm: SampleStats.median(fwhms[id] ?? const []),
        eccentricity: SampleStats.median(eccentricities[id] ?? const []),
      ),
  };
}

bool _usable(double value) => value.isFinite && value > 0;
