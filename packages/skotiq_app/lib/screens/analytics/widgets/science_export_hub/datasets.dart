part of '../science_export_hub.dart';

/// Where one science dataset's export rows come from: the complete standalone
/// set and one session's rows, written in the dataset's [format].
class _ExportDataset<T> {
  const _ExportDataset({
    required this.format,
    required this.standaloneExport,
    required this.perSession,
  });

  final ScienceCsvFormat<T> format;
  final ProviderListenable<Future<List<T>>> standaloneExport;
  final ProviderListenable<Future<List<T>>> Function(int sessionId) perSession;
}

final _photometryDataset = _ExportDataset<PhotometryMeasurementRow>(
  format: ScienceCsvFormats.photometry,
  standaloneExport: sessionlessPhotometryExportProvider.future,
  perSession: (sessionId) => sessionPhotometryProvider(sessionId).future,
);

final _frameQualityDataset = _ExportDataset<ScienceFrameQualityMetricsRow>(
  format: ScienceCsvFormats.frameQuality,
  standaloneExport: sessionlessFrameQualityMetricsExportProvider.future,
  perSession: (sessionId) =>
      sessionFrameQualityMetricsProvider(sessionId).future,
);

final _transparencyDataset = _ExportDataset<TransparencySampleRow>(
  format: ScienceCsvFormats.transparency,
  standaloneExport: sessionlessTransparencySamplesExportProvider.future,
  perSession: (sessionId) =>
      sessionTransparencySamplesProvider(sessionId).future,
);

final _psfTileDataset = _ExportDataset<PsfFieldTileRow>(
  format: ScienceCsvFormats.psfTiles,
  standaloneExport: sessionlessPsfTilesExportProvider.future,
  perSession: (sessionId) => sessionPsfTilesProvider(sessionId).future,
);

final _residualDataset = _ExportDataset<AstrometryResidualVectorRow>(
  format: ScienceCsvFormats.residuals,
  standaloneExport: sessionlessResidualVectorsExportProvider.future,
  perSession: (sessionId) => sessionResidualVectorsProvider(sessionId).future,
);

final _calibrationDataset = _ExportDataset<FramePhotometricCalibrationRow>(
  format: ScienceCsvFormats.calibration,
  standaloneExport: sessionlessCalibrationsExportProvider.future,
  perSession: (sessionId) => sessionFrameCalibrationsProvider(sessionId).future,
);

final _movingObjectDataset = _ExportDataset<MovingObjectCandidateRow>(
  format: ScienceCsvFormats.movingObjects,
  standaloneExport: sessionlessMovingObjectCandidatesExportProvider.future,
  perSession: (sessionId) =>
      sessionMovingObjectCandidatesProvider(sessionId).future,
);
