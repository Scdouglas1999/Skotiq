import '../database.dart'
    show
        AstrometryResidualVectorRow,
        FramePhotometricCalibrationRow,
        LineRatioProductRow,
        MovingObjectCandidateRow,
        PhotometryMeasurementRow,
        PsfFieldTileRow,
        ScienceFrameQualityMetricsRow,
        ScienceTileMetricRow,
        TransparencySampleRow;

/// Every science table the host holds for one session (or for none), read
/// in one request: the body of `ScienceApi.getSessionBundle`,
/// `postSessionBundle` and `getSessionlessBundle`. Each row crosses in its
/// table's drift JSON.
class RemoteScienceBundle {
  final List<PhotometryMeasurementRow> photometry;
  final List<FramePhotometricCalibrationRow> calibrations;
  final List<TransparencySampleRow> transparency;
  final List<PsfFieldTileRow> psfTiles;
  final List<ScienceFrameQualityMetricsRow> frameQuality;
  final List<ScienceTileMetricRow> tileMetrics;
  final List<AstrometryResidualVectorRow> residuals;
  final List<MovingObjectCandidateRow> movingObjects;
  final List<LineRatioProductRow> lineRatios;

  const RemoteScienceBundle({
    required this.photometry,
    required this.calibrations,
    required this.transparency,
    required this.psfTiles,
    required this.frameQuality,
    required this.tileMetrics,
    required this.residuals,
    required this.movingObjects,
    required this.lineRatios,
  });

  /// The products a session bundle sends only for the frames whose map
  /// changed since the versions the client names (`spatialVersions`).
  static const spatialProducts = ['psfTiles', 'tileMetrics', 'residuals'];

  Map<String, Object?> toWireJson() => {
    'photometry': [for (final row in photometry) row.toJson()],
    'calibrations': [for (final row in calibrations) row.toJson()],
    'transparency': [for (final row in transparency) row.toJson()],
    'psfTiles': [for (final row in psfTiles) row.toJson()],
    'frameQuality': [for (final row in frameQuality) row.toJson()],
    'tileMetrics': [for (final row in tileMetrics) row.toJson()],
    'residuals': [for (final row in residuals) row.toJson()],
    'movingObjects': [for (final row in movingObjects) row.toJson()],
    'lineRatios': [for (final row in lineRatios) row.toJson()],
  };

  /// Reads a [toWireJson] body; throws [FormatException] for a product that
  /// is not a list of objects.
  factory RemoteScienceBundle.fromWire(Map<String, dynamic> json) {
    List<T> rows<T>(String product, T Function(Map<String, dynamic>) decode) {
      final source = json[product];
      if (source is! List) {
        throw FormatException('science bundle `$product` is not a list');
      }
      return [
        for (var index = 0; index < source.length; index++)
          switch (source[index]) {
            final Map<dynamic, dynamic> row => decode(
              row.cast<String, dynamic>(),
            ),
            _ => throw FormatException(
              'science bundle `$product` row $index is not an object',
            ),
          },
      ];
    }

    return RemoteScienceBundle(
      photometry: rows('photometry', PhotometryMeasurementRow.fromJson),
      calibrations: rows(
        'calibrations',
        FramePhotometricCalibrationRow.fromJson,
      ),
      transparency: rows('transparency', TransparencySampleRow.fromJson),
      psfTiles: rows('psfTiles', PsfFieldTileRow.fromJson),
      frameQuality: rows(
        'frameQuality',
        ScienceFrameQualityMetricsRow.fromJson,
      ),
      tileMetrics: rows('tileMetrics', ScienceTileMetricRow.fromJson),
      residuals: rows('residuals', AstrometryResidualVectorRow.fromJson),
      movingObjects: rows('movingObjects', MovingObjectCandidateRow.fromJson),
      lineRatios: rows('lineRatios', LineRatioProductRow.fromJson),
    );
  }
}
