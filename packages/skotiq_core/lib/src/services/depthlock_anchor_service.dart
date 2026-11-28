import 'package:path/path.dart' as p;

import '../backend/roles/depthlock_backend.dart';
import '../backend/roles/host_data/calibration_library.dart';
import '../backend/roles/host_data/depthlock_anchor.dart';
import '../database/daos/images_dao.dart';
import '../database/database.dart' show DbCapturedImage;
import '../errors/error_text.dart';
import '../models/calibration/calibration_library_models.dart';
import '../models/depthlock/depthlock_anchor.dart';
import '../models/depthlock/depthlock_models.dart';
import '../models/imaging/gnomonic_projection.dart';
import 'wcs/plate_solve_data_from_result.dart' show solvedWcsFromStored;

/// The imaging host's side of [DepthLockAnchor]: anchors a region on a frame
/// from this process's own record of it.
///
/// The reference geometry comes from the file's own header when it carries an
/// undistorted TAN solution, which is the frame's own statement about where
/// it was pointing, and from the plate solve recorded on the frame's
/// `captured_images` row when the header has none.
final class LocalDepthLockAnchor implements DepthLockAnchor {
  LocalDepthLockAnchor({
    required DepthLockBackend Function() backend,
    required ImagesDao Function() images,
    required CalibrationLibrary Function() calibrationLibrary,
    required Future<String> Function() activeProfileId,
  }) : _backend = backend,
       _images = images,
       _calibrationLibrary = calibrationLibrary,
       _activeProfileId = activeProfileId;

  final DepthLockBackend Function() _backend;
  final ImagesDao Function() _images;
  final CalibrationLibrary Function() _calibrationLibrary;

  /// The active equipment profile's id, or empty.
  final Future<String> Function() _activeProfileId;

  @override
  Future<DepthLockAnchoredGoal> anchor(DepthLockAnchorRequest request) async {
    final String path = request.framePath;
    final backend = _backend();
    final DepthLockReferenceInfo info = await backend.inspectDepthLockReference(
      path,
    );
    final int? drawnWidth = request.drawnOnWidth;
    final int? drawnHeight = request.drawnOnHeight;
    // The rectangles are in the pixels of whatever was on screen. If that is
    // not the same grid as the reference frame (a stack that does not match
    // the sub it claims to be registered to) the region would land somewhere
    // else entirely, and no later check would notice.
    if (drawnWidth != null &&
        drawnHeight != null &&
        (info.width != drawnWidth || info.height != drawnHeight)) {
      throw DepthLockAnchorRefusal(
        'The image the region was drawn on is $drawnWidth × $drawnHeight, '
        'but ${p.basename(path)} is ${info.width} × ${info.height}. They '
        'have to be the same grid for the region to mean anything.',
      );
    }
    if (!info.monochrome) {
      throw const DepthLockAnchorRefusal(
        'DepthLock measures monochrome 16-bit data. This file is not a mono '
        'sub, so it cannot anchor a goal.',
      );
    }

    final DbCapturedImage? row = await _row(request);
    final ReferenceGeometry? geometry =
        info.geometry ??
        await _recordedGeometry(row, width: info.width, height: info.height);
    if (geometry == null) {
      throw DepthLockAnchorRefusal(
        info.geometryIssue ??
            'This frame carries no usable astrometry, so the region cannot be '
                'anchored on the sky. Plate-solve the sub and try again.',
      );
    }
    final AcquisitionSettings? acquisition = info.acquisition;
    if (info.acquisitionIssue != null || acquisition == null) {
      throw DepthLockAnchorRefusal(
        info.acquisitionIssue ??
            'This frame\'s header does not say how it was acquired, so a goal '
                'cannot record the setup later frames must match.',
      );
    }

    final SkyRectangle region = await _sky(
      backend,
      geometry,
      request.structure,
    );
    final SkyRectangle background = await _sky(
      backend,
      geometry,
      request.background,
    );
    final masters = await _matchMasters(acquisition);

    return DepthLockAnchoredGoal(
      capturedImageId: row?.id,
      masters: masters.set,
      mastersIssue: masters.issue,
      definition: DepthLockGoalDefinition(
        label: p.basenameWithoutExtension(path),
        projectId: request.projectId,
        targetId: row?.targetId?.toString() ?? '',
        profileId: await _activeProfileId(),
        filterName: acquisition.filter,
        filterIndex: null,
        referencePath: path,
        reference: geometry,
        acquisition: acquisition,
        temperatureToleranceC: 1.0,
        darkPath: masters.set?.dark?.record.filePath ?? '',
        flatPath: masters.set?.flat?.record.filePath ?? '',
        measurement: DepthLockMeasurement(
          region: region,
          background: background,
          scaleArcsec: _seedScale(region, geometry.pixelScaleArcsec),
          threshold: kDepthLockSeedThreshold,
          minCoverage: kDepthLockDefaultCoverage,
          systematicFloorAdu: kDepthLockSeedFloorAdu,
          systematicFloorSource: kDepthLockSeedFloorSource,
        ),
        enabled: true,
        // Automation is off until the operator turns it on, deliberately: a
        // goal that could end a filter early the moment it is created is not
        // something to opt out of after the fact.
        automaticCompletion: false,
      ),
    );
  }

  /// The frame's row: the one the client named, else the newest recorded at
  /// the frame's path.
  Future<DbCapturedImage?> _row(DepthLockAnchorRequest request) async {
    final dao = _images();
    final int? id = request.capturedImageId;
    if (id != null) {
      final row = await dao.getImageById(id);
      if (row != null) return row;
    }
    return dao.getLatestImageByFilePath(request.framePath);
  }

  Future<ReferenceGeometry?> _recordedGeometry(
    DbCapturedImage? row, {
    required int width,
    required int height,
  }) async {
    if (row == null || !row.isPlateSolved) return null;
    final distortion = await _images().getStoredWcsDistortion(row.id);
    final SolvedWcs? wcs = solvedWcsFromStored(
      raHours: row.solvedRa,
      decDegrees: row.solvedDec,
      rotationDeg: row.solvedRotation,
      pixelScaleArcsec: row.solvedPixelScale,
      imageWidth: width,
      imageHeight: height,
      cd1_1: distortion?.cd1_1,
      cd1_2: distortion?.cd1_2,
      cd2_1: distortion?.cd2_1,
      cd2_2: distortion?.cd2_2,
      sip: distortion?.sip,
    );
    return wcs == null ? null : depthLockReferenceFromSolvedWcs(wcs);
  }

  static Future<SkyRectangle> _sky(
    DepthLockBackend backend,
    ReferenceGeometry geometry,
    DepthLockPixelRect rect,
  ) => backend.depthLockSkyRectangle(
    reference: geometry,
    x0: rect.x0,
    y0: rect.y0,
    x1: rect.x1,
    y1: rect.y1,
  );

  /// A new goal opens on the Faint preset, which is what an operator who
  /// just drew a box around something they can see is asking for. A small
  /// region cannot hold sixteen whole apertures at that scale, so it falls
  /// back to the finest scale the region and the sampler both allow rather
  /// than opening the editor on a definition the validator refuses.
  static double _seedScale(SkyRectangle region, double pixelScaleArcsec) {
    final double presetScale = depthLockClampedScaleArcsec(
      kDepthLockSeedScaleArcsec,
      pixelScaleArcsec: pixelScaleArcsec,
    );
    final int presetCells =
        (region.widthArcsec / presetScale).floor() *
        (region.heightArcsec / presetScale).floor();
    return presetCells >= 16
        ? presetScale
        : depthLockProposedScaleArcsec(
            regionWidthArcsec: region.widthArcsec,
            regionHeightArcsec: region.heightArcsec,
            pixelScaleArcsec: pixelScaleArcsec,
          );
  }

  /// What the calibration library matches for this acquisition. A library
  /// that cannot answer is not a reason to refuse the goal: the editor asks
  /// for the two files instead, and says why it is asking.
  Future<({CalibrationMatchSet? set, String? issue})> _matchMasters(
    AcquisitionSettings acquisition,
  ) async {
    try {
      final set = await _calibrationLibrary().match(
        LightFrameContext(
          gain: acquisition.gain,
          offset: acquisition.offset,
          exposureSeconds: acquisition.exposureSecs,
          temperature: acquisition.ccdTempC,
          filter: acquisition.filter,
          binX: acquisition.binX,
          binY: acquisition.binY,
        ),
      );
      return (set: set, issue: null);
    } catch (error) {
      return (set: null, issue: userFacingError(error));
    }
  }
}
