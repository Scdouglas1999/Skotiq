import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:skotiq_bridge/skotiq_bridge.dart' show PlateSolveResult;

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
import '../utils/depthlock_reference_copies.dart';
import 'wcs/plate_solve_data_from_result.dart'
    show solvedWcsFromResult, solvedWcsFromStored;

/// The imaging host's side of [DepthLockAnchor]: anchors a region on a frame
/// from this process's own record of it.
///
/// The reference geometry comes from the file's own header when it carries an
/// undistorted TAN solution, which is the frame's own statement about where
/// it was pointing, then from the plate solve recorded on the frame's
/// `captured_images` row, and when neither exists the host plate-solves the
/// frame itself (the solve is kept on the frame's row when it has one).
final class LocalDepthLockAnchor implements DepthLockAnchor {
  LocalDepthLockAnchor({
    required DepthLockBackend Function() backend,
    required ImagesDao Function() images,
    required CalibrationLibrary Function() calibrationLibrary,
    required Future<int?> Function() activeProfileId,
    required Future<PlateSolveResult?> Function(String path) solveFrame,
    required Future<DateTime?> Function(String path) frameStart,
    required Future<Directory> Function() referencesFolder,
  }) : _solveFrame = solveFrame,
       _referencesFolder = referencesFolder,
       _frameStart = frameStart,
       _backend = backend,
       _images = images,
       _calibrationLibrary = calibrationLibrary,
       _activeProfileId = activeProfileId;

  final DepthLockBackend Function() _backend;
  final ImagesDao Function() _images;
  final CalibrationLibrary Function() _calibrationLibrary;

  /// The active equipment profile's id, if one is loaded.
  final Future<int?> Function() _activeProfileId;

  /// Plate-solves a frame on this host. Null when the solve was given up
  /// before it started.
  final Future<PlateSolveResult?> Function(String path) _solveFrame;

  /// The capture start of the frame the host last saved at a live-view
  /// path, or null when it holds none it can name.
  final Future<DateTime?> Function(String path) _frameStart;

  /// Where the copies of live-view frames are kept.
  final Future<Directory> Function() _referencesFolder;

  @override
  Future<DepthLockAnchoredGoal> anchor(DepthLockAnchorRequest request) async {
    final Directory references = await _referencesFolder();
    // Copies an abandoned goal editor left go first. Only a store that says
    // which goals exist can say which copies are not theirs.
    final goals = await _backend().listDepthLockGoals();
    await sweepDepthLockReferenceCopies(
      folder: references,
      named: [for (final goal in goals) goal.definition.referencePath],
      now: DateTime.now(),
    );
    final String path = await _pinnedFrame(request, references);
    var anchored = false;
    try {
      final DepthLockAnchoredGoal goal = await _anchorOn(path, request);
      anchored = true;
      return goal;
    } finally {
      // A pinned copy belongs to the goal it was made for; a refused region
      // has no goal, so its copy goes too.
      if (!anchored && path != request.framePath) await File(path).delete();
    }
  }

  Future<DepthLockAnchoredGoal> _anchorOn(
    String path,
    DepthLockAnchorRequest request,
  ) async {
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
    final ReferenceGeometry geometry =
        info.geometry ??
        await _recordedGeometry(row, width: info.width, height: info.height) ??
        await _solvedGeometry(path, width: info.width, height: info.height);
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
        label: _defaultLabel(
          request,
          pinned: path != request.framePath,
          filter: acquisition.filter,
        ),
        projectId: depthLockSpecText(request.projectId),
        targetId: depthLockSpecText(row?.targetId),
        profileId: depthLockSpecText(await _activeProfileId()),
        filterName: acquisition.filter,
        filterIndex: null,
        referencePath: path,
        reference: geometry,
        acquisition: acquisition,
        temperatureToleranceC: 1.0,
        darkPath: depthLockSpecText(masters.set?.dark?.record.filePath),
        flatPath: depthLockSpecText(masters.set?.flat?.record.filePath),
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

  /// What a new goal is called until the operator names it: a saved frame's
  /// file name, or for a live-view frame, which has only the scratch file the
  /// live view reuses, the filter and the time the frame was taken.
  static String _defaultLabel(
    DepthLockAnchorRequest request, {
    required bool pinned,
    required String filter,
  }) {
    final DateTime? marked = request.frameCapturedAt?.toLocal();
    if (!pinned || marked == null) {
      return p.basenameWithoutExtension(request.framePath);
    }
    String two(int value) => value.toString().padLeft(2, '0');
    return '$filter live view at ${two(marked.hour)}:${two(marked.minute)}';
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

  /// The frame's own plate solve, made now on this host.
  Future<ReferenceGeometry> _solvedGeometry(
    String path, {
    required int width,
    required int height,
  }) async {
    final String name = p.basename(path);
    final PlateSolveResult? result;
    try {
      result = await _solveFrame(path);
    } catch (error) {
      throw DepthLockAnchorRefusal(
        'The imaging host could not plate-solve $name to anchor the region: '
        '${userFacingError(error)}',
      );
    }
    if (result == null) {
      throw DepthLockAnchorRefusal(
        'The plate solve of $name was given up before it started. Mark the '
        'region again.',
      );
    }
    if (!result.success) {
      throw DepthLockAnchorRefusal(
        'The imaging host could not plate-solve $name to anchor the region: '
        '${result.error ?? 'the solver found no solution.'}',
      );
    }
    final SolvedWcs? wcs = solvedWcsFromResult(
      result,
      imageWidth: width,
      imageHeight: height,
    );
    final ReferenceGeometry? geometry = wcs == null
        ? null
        : depthLockReferenceFromSolvedWcs(wcs);
    if (geometry == null) {
      throw DepthLockAnchorRefusal(
        'The plate solve of $name gives no usable sky geometry (a field '
        'within 5° of a celestial pole cannot anchor a goal).',
      );
    }
    return geometry;
  }

  /// The live view writes every frame over one file per camera, so a goal
  /// anchored on it would name a file that changes under it. That frame is
  /// copied first, beside the scratch frames, and the copy is the reference.
  ///
  /// The copy has to be the frame the region was marked on, or the region is
  /// refused: anchoring it on a later frame would put it on pixels the
  /// operator never saw.
  Future<String> _pinnedFrame(
    DepthLockAnchorRequest request,
    Directory pinned,
  ) async {
    final String path = request.framePath;
    final String folder = p.dirname(path);
    final String name = p.basename(path);
    if (p.basename(folder) != 'scratch_frames' ||
        !name.startsWith('liveview_')) {
      return path;
    }
    final DateTime? marked = request.frameCapturedAt;
    if (marked == null) {
      throw const DepthLockAnchorRefusal(
        'The region does not say which live-view frame it was marked on, so '
        'the imaging host cannot tell whether it still holds that frame. Mark '
        'the region again.',
      );
    }
    await _ensureHolds(path, marked);
    await pinned.create(recursive: true);
    final String stamp = DateTime.now()
        .toUtc()
        .millisecondsSinceEpoch
        .toString();
    final String copy = p.join(
      pinned.path,
      '${p.basenameWithoutExtension(name)}_$stamp${p.extension(name)}',
    );
    final source = File(path);
    final FileStat before = await source.stat();
    await source.copy(copy);
    final FileStat after = await source.stat();
    // A frame written over the file while it was copied leaves a copy that
    // is part one frame and part the next.
    if (after.modified != before.modified || after.size != before.size) {
      await File(copy).delete();
      throw const DepthLockAnchorRefusal(
        'The live view wrote a new frame while the imaging host was keeping '
        'the one the region was marked on. Mark the region again.',
      );
    }
    try {
      await _ensureHolds(path, marked);
    } on DepthLockAnchorRefusal {
      await File(copy).delete();
      rethrow;
    }
    return copy;
  }

  /// Refuses unless the live-view file at [path] still holds the frame
  /// captured at [marked], by the host's own record of what it saved there.
  Future<void> _ensureHolds(String path, DateTime marked) async {
    final DateTime? held = await _frameStart(path);
    if (held == null ||
        held.toUtc().millisecondsSinceEpoch !=
            marked.toUtc().millisecondsSinceEpoch) {
      throw const DepthLockAnchorRefusal(
        'The imaging host no longer holds the live-view frame the region was '
        'marked on: the live view has moved on. Mark the region again, or '
        'take a snapshot to keep a frame.',
      );
    }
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
  /// just drew a box around something they can see is asking for. The grid
  /// must hold 16 to 256 whole apertures, so a region too small or too large
  /// for that at the preset's scale gets the scale the region and the sampler
  /// both allow instead, rather than opening the editor on a definition the
  /// validator refuses.
  static double _seedScale(SkyRectangle region, double pixelScaleArcsec) {
    final double presetScale = depthLockClampedScaleArcsec(
      kDepthLockSeedScaleArcsec,
      pixelScaleArcsec: pixelScaleArcsec,
    );
    final int presetCells =
        (region.widthArcsec / presetScale).floor() *
        (region.heightArcsec / presetScale).floor();
    return presetCells >= 16 && presetCells <= 256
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
