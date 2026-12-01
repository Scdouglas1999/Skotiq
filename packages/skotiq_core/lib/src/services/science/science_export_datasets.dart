import 'package:skotiq_astro/skotiq_astro.dart' show AstronomyCalculations;

import '../../database/database.dart';

/// One science dataset's CSV file format: the file name stem, the header and
/// how one stored row becomes one line.
///
/// These are a published format: other people's pipelines parse the header
/// and the columns.
class ScienceCsvFormat<T> {
  const ScienceCsvFormat({
    required this.fileStem,
    required this.header,
    required this.timestampOf,
    required this.toCsvRow,
  });

  /// The start of the exported file's name, before the UTC stamp.
  final String fileStem;

  /// Column names, in output order.
  final List<String> header;
  final DateTime Function(T row) timestampOf;

  /// The row's cells in [header] order; an absent value is an empty cell.
  final List<Object> Function(T row) toCsvRow;
}

/// A timestamp as UTC ISO-8601, always ending in `Z`, so a parser places the
/// measurement at the instant it was taken whatever the observer's time zone.
String scienceCsvUtcStamp(DateTime dt) => dt.toUtc().toIso8601String();

/// The CSV formats of the seven science datasets.
abstract final class ScienceCsvFormats {
  static final photometry = ScienceCsvFormat<PhotometryMeasurementRow>(
    fileStem: 'photometry',
    header: const [
      'Session ID',
      'Image ID',
      'Object ID',
      'Role',
      'X',
      'Y',
      'Flux',
      'Differential Magnitude',
      'SNR',
      'Uncertainty',
      'Is Outlier',
      'Timestamp (UTC)',
      'JD',
    ],
    timestampOf: (m) => m.timestamp,
    toCsvRow: (m) => [
      m.sessionId ?? '',
      m.capturedImageId ?? '',
      m.objectId,
      m.role,
      m.x,
      m.y,
      m.flux,
      m.differentialMagnitude ?? '',
      m.snr ?? '',
      m.uncertainty ?? '',
      m.isOutlier,
      scienceCsvUtcStamp(m.timestamp),
      AstronomyCalculations.julianDate(m.timestamp),
    ],
  );

  static final frameQuality = ScienceCsvFormat<ScienceFrameQualityMetricsRow>(
    fileStem: 'frame_quality',
    header: const [
      'Session ID',
      'Image ID',
      'Timestamp (UTC)',
      'Median',
      'Mean',
      'StdDev',
      'MAD',
      'Background',
      'Noise',
      'SNR',
      'Dynamic Range (P1-P99)',
      'Low Clip %',
      'High Clip %',
      'Uniformity CV',
      'Gradient X',
      'Gradient Y',
      'Processing Tier',
      'Processing Ms',
    ],
    timestampOf: (m) => m.timestamp,
    toCsvRow: (m) => [
      m.sessionId ?? '',
      m.capturedImageId ?? '',
      scienceCsvUtcStamp(m.timestamp),
      m.median,
      m.mean,
      m.stdDev,
      m.mad,
      m.background,
      m.noise,
      m.snr,
      m.dynamicRangeP1P99,
      m.lowClipPercent,
      m.highClipPercent,
      m.uniformityCv,
      m.gradientX,
      m.gradientY,
      m.processingTier,
      m.processingMs,
    ],
  );

  static final transparency = ScienceCsvFormat<TransparencySampleRow>(
    fileStem: 'transparency',
    header: const [
      'Session ID',
      'Image ID',
      'Transparency %',
      'Extinction Coefficient',
      'Quality Bucket',
      'Confidence',
      'Timestamp (UTC)',
    ],
    timestampOf: (s) => s.timestamp,
    toCsvRow: (s) => [
      s.sessionId ?? '',
      s.capturedImageId ?? '',
      s.transparencyPercent,
      s.extinctionCoefficient,
      s.qualityBucket,
      s.confidence,
      scienceCsvUtcStamp(s.timestamp),
    ],
  );

  static final psfTiles = ScienceCsvFormat<PsfFieldTileRow>(
    fileStem: 'psf_tiles',
    header: const [
      'Session ID',
      'Image ID',
      'Tile Row',
      'Tile Col',
      'Star Count',
      'Median FWHM',
      'Median HFR',
      'Median Eccentricity',
      'Roundness',
      'Timestamp (UTC)',
    ],
    timestampOf: (t) => t.timestamp,
    toCsvRow: (t) => [
      t.sessionId ?? '',
      t.capturedImageId ?? '',
      t.tileRow,
      t.tileCol,
      t.starCount,
      t.medianFwhm,
      t.medianHfr,
      t.medianEccentricity,
      t.roundness,
      scienceCsvUtcStamp(t.timestamp),
    ],
  );

  static final residuals = ScienceCsvFormat<AstrometryResidualVectorRow>(
    fileStem: 'astrometric_residuals',
    header: const [
      'Session ID',
      'Image ID',
      'X',
      'Y',
      'dX (arcsec)',
      'dY (arcsec)',
      'Magnitude (arcsec)',
      'Recommendation',
      'Timestamp (UTC)',
    ],
    timestampOf: (r) => r.timestamp,
    toCsvRow: (r) => [
      r.sessionId ?? '',
      r.capturedImageId ?? '',
      r.x,
      r.y,
      r.dxArcsec,
      r.dyArcsec,
      r.magnitudeArcsec,
      r.recommendationCode ?? '',
      scienceCsvUtcStamp(r.timestamp),
    ],
  );

  static final calibration = ScienceCsvFormat<FramePhotometricCalibrationRow>(
    fileStem: 'photometric_calibration',
    header: const [
      'Session ID',
      'Image ID',
      'Is Calibrated',
      'Zero Point',
      'Lim Mag 3-sigma',
      'Lim Mag 5-sigma',
      'Matched Stars',
      'Calibration RMS',
      'Catalog Source',
      'Solver ID',
      'Timestamp (UTC)',
    ],
    timestampOf: (c) => c.timestamp,
    toCsvRow: (c) => [
      c.sessionId ?? '',
      c.capturedImageId ?? '',
      c.isCalibrated,
      c.zeroPoint ?? '',
      c.limitingMag3Sigma ?? '',
      c.limitingMag5Sigma ?? '',
      c.matchedStarCount,
      c.calibrationRms,
      c.catalogSource,
      c.solverId,
      scienceCsvUtcStamp(c.timestamp),
    ],
  );

  static final movingObjects = ScienceCsvFormat<MovingObjectCandidateRow>(
    fileStem: 'moving_objects',
    header: const [
      'Session ID',
      'Image ID',
      'Candidate ID',
      'RA (deg)',
      'Dec (deg)',
      'Motion (arcsec/min)',
      'Position Angle (deg)',
      'Confidence',
      'Is Known Object',
      'Object Name',
      'Source',
      'Timestamp (UTC)',
    ],
    timestampOf: (m) => m.timestamp,
    toCsvRow: (m) => [
      m.sessionId ?? '',
      m.capturedImageId ?? '',
      m.candidateId,
      m.raDegrees,
      m.decDegrees,
      m.motionArcsecPerMinute,
      m.positionAngleDegrees,
      m.confidence,
      m.isKnownObject,
      m.objectName ?? '',
      m.source,
      scienceCsvUtcStamp(m.timestamp),
    ],
  );
}
