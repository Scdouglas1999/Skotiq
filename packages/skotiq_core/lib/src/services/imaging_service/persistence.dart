part of '../imaging_service.dart';

extension _ImagingServicePersistence on ImagingService {
  /// Saves the keeper at [filePath], or with no [filePath] a scratch frame
  /// named [scratchName]. Returns the path the frame is recorded by (see
  /// [ImagingBackend.saveFitsFromLastCapture]), or null when this backend no
  /// longer has authority.
  Future<String?> _saveFitsFile({
    required SkotiqBackend backend,
    required String deviceId,
    required String? filePath,
    String? scratchName,
    required ExposureSettings exposureSettings,
    String? targetName,
    required DateTime timestamp,
    required bool keepCameraFile,
  }) async {
    if (!_hasBackendAuthority(backend)) return null;

    // The host reads the rig when it writes the file, as it does for a
    // sequence's frame; this carries only what the devices cannot say.
    final header = await manualFrameHeader(
      _ref,
      objectName: targetName,
      exposureTime: exposureSettings.exposureTime,
      startedAtUtc: timestamp,
      frameType: exposureSettings.frameType.imageType,
      filter: exposureSettings.filter,
      gain: exposureSettings.gain,
      offset: exposureSettings.offset,
      binX: exposureSettings.binningX,
      binY: exposureSettings.binningY,
    );

    if (!_hasBackendAuthority(backend)) return null;
    if (filePath == null) {
      return backend.saveScratchFrameFromLastCapture(
        deviceId: deviceId,
        name: scratchName!,
        headerData: header,
      );
    }
    return backend.saveFitsFromLastCapture(
      deviceId: deviceId,
      filePath: filePath,
      headerData: header,
      keepCameraFile: keepCameraFile,
    );
  }

  Future<int?> _saveToDatabase({
    required SkotiqBackend backend,
    required bool fileOnHost,
    required String filePath,
    required CapturedImageResult capturedImage,
    required ExposureSettings exposureSettings,
    required AppSettingsState appSettings,
    String? targetName,
    required DateTime timestamp,
  }) async {
    if (!_hasBackendAuthority(backend)) return null;
    final records = _ref.read(imagingRecordsProvider);

    final sessionState = _ref.read(sessionStateProvider);
    final sessionId = sessionState.dbSessionId;

    final cameraState = _ref.read(cameraStateProvider);
    final sensitivity = _ref.read(cameraSensitivityProvider);
    final commanded = sensitivity.commanded(
      gain: exposureSettings.gain,
      offset: exposureSettings.offset,
    );
    final mountState = _ref.read(mountStateProvider);
    final focuserState = _ref.read(focuserStateProvider);
    final rotatorState = _ref.read(rotatorStateProvider);
    final guiderState = _ref.read(guiderStateProvider);

    // Calculate quality score using Rust implementation
    final qualityScore = _calculateQualityScore(
      hfr: capturedImage.stats.hfr,
      starCount: capturedImage.stats.starCount,
      mean: capturedImage.stats.mean,
      stdDev: capturedImage.stats.stdDev,
    );

    // Stat the on-disk file BEFORE inserting so the row carries
    // a real byte count. The caller's _saveFitsFile() finishes writing
    // the FITS synchronously before we get here, so the file is on disk.
    // If the stat fails (permissions, race with external deletion), the
    // row goes in with NULL size — the size is auxiliary metadata, the
    // row itself must be written so the capture is recorded.
    int? fileSize;
    // A companion's frame is written on the imaging host, at a host path this
    // machine cannot open.
    if (!fileOnHost) {
      try {
        fileSize = await File(filePath).length();
      } catch (e) {
        if (!_hasBackendAuthority(backend)) return null;
        _logger.warning(
          'Failed to stat captured FITS for size: $filePath ($e) — '
          'row will be inserted with NULL file_size',
          source: 'ImagingService',
        );
      }
    }
    if (!_hasBackendAuthority(backend)) return null;

    final row = FrameRow(
      filePath: filePath,
      fileSize: fileSize,
      sessionId: sessionId,
      frameType: exposureSettings.frameType,
      exposureDuration: exposureSettings.exposureTime,
      // A control the camera does not have (offset on a DSLR, gain on some
      // CCDs) records none, as the file's header does.
      gain: commanded.gain,
      gainKind: sensitivity.gainKind,
      offset: commanded.offset,
      binX: exposureSettings.binningX,
      binY: exposureSettings.binningY,
      filter: exposureSettings.filter,
      sensorTemp: cameraState.temperature,
      coolerPower: cameraState.coolerPower,
      hfr: capturedImage.stats.hfr,
      starCount: capturedImage.stats.starCount.toInt(),
      background: capturedImage.stats.mean,
      noise: capturedImage.stats.stdDev,
      qualityScore: qualityScore,
      guidingRmsRa: guiderState.rmsRa,
      guidingRmsDec: guiderState.rmsDec,
      guidingRmsTotal: guiderState.rmsTotal,
      mountRa: mountState.ra,
      mountDec: mountState.dec,
      mountAltitude: mountState.altitude,
      mountAzimuth: mountState.azimuth,
      pierSide: mountState.sideOfPier.label,
      focuserPosition: focuserState.position,
      focuserTemp: focuserState.temperature,
      rotatorAngle: rotatorState.position,
      capturedAt: timestamp,
    );

    final imageId = await records.createImage(row.toCompanion());
    if (!_hasBackendAuthority(backend)) return null;

    // The library files the frame by its path on this machine, so a frame
    // saved on a linked host is not filed here.
    final registrar = _frameRegistrar?.call();
    if (!fileOnHost && registrar != null) {
      await registrar.fileCalibrationFrame(row, source: 'ImagingService');
      if (!_hasBackendAuthority(backend)) return null;
    }

    final eccentricity = capturedImage.stats.eccentricity;
    final fwhm = capturedImage.stats.fwhm;
    if (eccentricity != null || fwhm != null) {
      try {
        await records.stampProducingNode(
          imageId: imageId,
          eccentricity: eccentricity,
          fwhm: fwhm,
        );
      } catch (e) {
        if (!_hasBackendAuthority(backend)) return null;
        _logger.warning(
          'Failed to stamp eccentricity for image $imageId ($filePath): $e',
          source: 'ImagingService',
        );
      }
      if (!_hasBackendAuthority(backend)) return null;
    }

    // A frame the sequencer stores gets its thumbnail from
    // `insertSequenceFrame`; this is the ad-hoc capture path.
    if (_hasBackendAuthority(backend) && filePath.isNotEmpty) {
      try {
        if (records case final ImagingBookkeeping host) {
          host.scheduleThumbnail(imageId: imageId, fitsPath: filePath);
        }
      } catch (e) {
        _logger.warning(
          'Failed to schedule sidecar for image $imageId ($filePath): $e',
          source: 'ImagingService',
        );
      }
    }

    return imageId;
  }
}
