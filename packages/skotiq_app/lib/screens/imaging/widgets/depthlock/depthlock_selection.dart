import 'dart:ui' show Size;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

/// What the imaging screen can offer DepthLock right now: which file the
/// displayed frame is, what anchors it to the sky, and what — if anything —
/// stands in the way of marking a region on it.
@immutable
class DepthLockSelection {
  const DepthLockSelection({
    this.referencePath,
    this.capturedImageId,
    this.wcs,
    this.geometry,
    this.imageSize,
    this.blocker,
    this.advisory,
    this.isLiveStackReference = false,
    this.frameCapturedAt,
  });

  /// The displayed frame's file on the imaging host. The host anchors a
  /// region from its own record of this file, so it is the only thing the
  /// create path strictly needs.
  final String? referencePath;

  /// The `captured_images` row id for that file, when the session knows it.
  /// The host finds the frame's record by it; the overlay's astrometry hangs
  /// off it too.
  final int? capturedImageId;

  /// The frame's plate solve as Skotiq recorded it. Needed to DRAW saved
  /// goals over this frame.
  final SolvedWcs? wcs;

  /// The TAN solution saved goals are DRAWN through: Skotiq's plate solve
  /// for the frame when it has one, else the file's own header solution. The
  /// stack canvas gets it from its reference sub's header when the sub was
  /// never solved, which is why drawing does not require a database row.
  final ReferenceGeometry? geometry;

  final Size? imageSize;

  /// When the frame on screen was captured (its exposure start): the
  /// identity the host checks a live-view frame by, since the live view
  /// writes every frame over one file.
  final DateTime? frameCapturedAt;

  /// One sentence saying why a region cannot be marked at all, or null.
  final String? blocker;

  /// One sentence about something the operator should know but that does not
  /// stop them, or null.
  final String? advisory;

  /// The frame on screen is the sub a running live stack is aligned to.
  ///
  /// This is the only frame on which "mark it on the stack" is a coherent
  /// request: the stack itself is a registered, scaled composite with no
  /// header of its own, and every frame it holds is registered to THIS sub.
  /// A region drawn on any other sub belongs to that sub's pixels.
  final bool isLiveStackReference;

  bool get canSelect => referencePath != null && blocker == null;
}

/// Resolve [DepthLockSelection] from what the imaging screen is showing.
final depthLockSelectionProvider = Provider<DepthLockSelection>((ref) {
  final image = ref.watch(currentImageProvider);
  final stack = ref.watch(liveStackingProvider);
  final String? stackReference = stack.status == LiveStackingStatus.running &&
          (stack.referenceImagePath?.trim().isNotEmpty ?? false)
      ? stack.referenceImagePath!.trim()
      : null;

  if (image == null) {
    return DepthLockSelection(
      blocker: stackReference == null
          ? 'No frame is on screen. Capture or open a sub, then mark the '
              'region on it.'
          // The stack is a registered composite with no header and no
          // calibration of its own, so it can never be a goal's reference.
          // Its reference sub can, and that is a file the operator can open.
          : 'A live stack is running on ${p.basename(stackReference)}. Open '
              'that sub in the viewer to mark a region on it. The stack '
              'itself is not a calibrated light and cannot anchor a goal.',
    );
  }
  final Size size = Size(image.width.toDouble(), image.height.toDouble());
  final String? path = image.filePath;
  if (path == null || path.trim().isEmpty) {
    return DepthLockSelection(
      imageSize: size,
      blocker: 'This preview is not a file on disk, so there is nothing for '
          'DepthLock to re-read. Save the sub, or open one from the session '
          'frames.',
    );
  }
  if (image.isColor) {
    return DepthLockSelection(
      referencePath: path,
      imageSize: size,
      blocker: 'DepthLock measures monochrome, linear data. Open a mono sub '
          'through the filter you want to reach.',
    );
  }

  final int? imageId = _capturedImageIdForPath(
    ref.watch(recentSessionFramesProvider),
    path,
  );
  final SolvedWcs? wcs = imageId == null
      ? null
      : _solvedWcs(
          ref.watch(capturedImageWcsProvider(imageId)).valueOrNull,
          size,
        );
  final bool isStackReference = stackReference != null &&
      _normalizePath(stackReference) == _normalizePath(path);

  return DepthLockSelection(
    referencePath: path,
    capturedImageId: imageId,
    frameCapturedAt: image.capturedAt,
    wcs: wcs,
    geometry: wcs == null ? null : depthLockReferenceFromSolvedWcs(wcs),
    imageSize: size,
    isLiveStackReference: isStackReference,
    advisory: wcs != null
        ? (isStackReference
            ? 'This is the sub the live stack is aligned to, so a region '
                'marked here is the one the stack is accumulating.'
            : null)
        : isStackReference
            ? 'The live stack\'s reference sub ${p.basename(path)} has no plate '
                'solve on record yet. When you mark a region, the imaging host '
                'uses the file\'s own header solution or plate-solves the sub.'
            : 'Skotiq has no plate solve on record for this frame yet. When you '
                'mark a region, the imaging host uses the file\'s own header '
                'solution or plate-solves the frame. Saved goals are drawn over '
                'a solved frame.',
  );
});

/// The `captured_images` row whose file is [path].
///
/// Mirrors the preview's own frame resolver: paths reach the two sides through
/// different code (one from the capture pipeline, one from the database), so
/// they are compared normalized, and a basename match is only accepted when it
/// is unambiguous.
int? _capturedImageIdForPath(List<CapturedImage> frames, String path) {
  final String wanted = _normalizePath(path);
  for (final frame in frames) {
    if (_normalizePath(frame.filePath) == wanted) {
      final parsed = int.tryParse(frame.id);
      if (parsed != null) return parsed;
    }
  }
  final String wantedName = _normalizePath(p.basename(path));
  final matches = frames
      .where(
        (frame) => _normalizePath(p.basename(frame.filePath)) == wantedName,
      )
      .toList(growable: false);
  if (matches.length == 1) return int.tryParse(matches.single.id);
  return null;
}

String _normalizePath(String value) => value
    .trim()
    .replaceAll('\\', '/')
    .replaceAll(RegExp(r'/+'), '/')
    .toLowerCase();

SolvedWcs? _solvedWcs(CapturedImageWcsData? data, Size size) =>
    data?.solvedWcs(width: size.width.round(), height: size.height.round());

/// A goal re-anchored on the frame its region was just re-drawn on.
///
/// The rectangles are stored on the sky, so moving a goal's region to a new
/// reference frame is legitimate — but the frozen geometry and the path it
/// came from have to describe the SAME frame, or the goal carries a stale
/// inherited WCS, which is the first of the design's named hazards. So the
/// reference, its path and the acquisition all come from [fresh] together,
/// while everything the operator chose — the label, the filter, the depth, the
/// masters, the preferences — stays as it was.
///
/// The caller is responsible for having said that this is a revision and that
/// the evidence starts over.
DepthLockGoalDefinition depthLockDefinitionWithNewRegion({
  required DepthLockGoalDefinition previous,
  required DepthLockGoalDefinition fresh,
}) =>
    DepthLockGoalDefinition(
      label: previous.label,
      projectId: previous.projectId,
      targetId: previous.targetId,
      profileId: previous.profileId,
      filterName: previous.filterName,
      filterIndex: previous.filterIndex,
      referencePath: fresh.referencePath,
      reference: fresh.reference,
      acquisition: fresh.acquisition,
      temperatureToleranceC: previous.temperatureToleranceC,
      darkPath: previous.darkPath,
      flatPath: previous.flatPath,
      measurement: previous.measurement.copyWith(
        region: fresh.measurement.region,
        background: fresh.measurement.background,
      ),
      enabled: previous.enabled,
      automaticCompletion: previous.automaticCompletion,
    );

/// Which canvas the region tool is working on.
///
/// Two canvases can host the tool — the live view's sub and the live stack —
/// and a region belongs to exactly one of them. The Imaging screen sets this
/// from the tab it is showing; everything that asks "can a region be marked
/// right now" reads [depthLockActiveSelectionProvider] rather than picking a
/// canvas itself.
enum DepthLockCanvas { liveView, liveStack }

final depthLockCanvasProvider = StateProvider<DepthLockCanvas>(
  (ref) => DepthLockCanvas.liveView,
);

/// The running stack's reference sub, as the native inspector describes it.
///
/// The stack has no header of its own, so everything a goal needs — the
/// dimensions to check against, the acquisition, and the header TAN solution
/// when there is one — comes from the sub the stack is registered to.
final depthLockStackReferenceProvider =
    FutureProvider<DepthLockReferenceInfo?>((ref) async {
  // Selected down to the two fields that matter, NOT the whole stacking
  // state: that state carries the preview buffer and changes on every
  // stacked frame, and re-reading the reference file from disk once a
  // frame would be a header read per exposure for an answer that cannot
  // change while the stack runs.
  final path = ref.watch(
    liveStackingProvider.select(
      (state) => state.status == LiveStackingStatus.running
          ? state.referenceImagePath?.trim()
          : null,
    ),
  );
  if (path == null || path.isEmpty) return null;
  return ref.watch(depthLockBackendProvider).inspectDepthLockReference(
        path,
      );
});

/// What the live stack canvas can offer DepthLock.
///
/// The stacker warps every frame into the reference sub's pixel grid, so a
/// rectangle drawn on the stacked image IS a rectangle in the reference sub's
/// pixels — which is what makes marking here legitimate at all. That identity
/// is only true while the two are the same size, so a disagreement is a hard
/// block rather than a warning.
final depthLockStackSelectionProvider = Provider<DepthLockSelection>((ref) {
  final stack = ref.watch(liveStackingProvider);
  if (stack.status != LiveStackingStatus.running) {
    return const DepthLockSelection(
      blocker: 'The live stacker is not running. Start a stack from a sub and '
          'the region can be marked on the stacked image.',
    );
  }
  final String? referencePath = stack.referenceImagePath?.trim();
  if (referencePath == null || referencePath.isEmpty) {
    return const DepthLockSelection(
      blocker: 'This stack was not started from a file, so it has no '
          'reference sub to anchor a region to.',
    );
  }
  if (stack.previewData == null ||
      stack.previewWidth <= 0 ||
      stack.previewHeight <= 0) {
    return const DepthLockSelection(
      blocker: 'The stack has no image yet. Once a frame has been stacked the '
          'region can be marked on it.',
    );
  }

  final slot = stack.activeFilterStack;
  final referenceWidth = slot?.referenceWidth ?? stack.previewWidth;
  final referenceHeight = slot?.referenceHeight ?? stack.previewHeight;
  final left = slot?.originX ?? 0;
  final top = slot?.originY ?? 0;
  final Size stackSize = Size(
    referenceWidth.toDouble(),
    referenceHeight.toDouble(),
  );
  final AsyncValue<DepthLockReferenceInfo?> info = ref.watch(
    depthLockStackReferenceProvider,
  );
  final DepthLockReferenceInfo? reference = info.valueOrNull;
  if (info.hasError) {
    return DepthLockSelection(
      imageSize: stackSize,
      blocker: userFacingError(info.error!),
    );
  }
  if (reference == null) {
    return DepthLockSelection(
      imageSize: stackSize,
      blocker: 'Reading the stack\'s reference sub '
          '${p.basename(referencePath)}…',
    );
  }
  if (!reference.monochrome) {
    return DepthLockSelection(
      imageSize: stackSize,
      blocker: 'DepthLock measures monochrome, linear data. The stack\'s '
          'reference sub ${p.basename(referencePath)} is not a mono sub.',
    );
  }
  if (reference.width != referenceWidth ||
      reference.height != referenceHeight ||
      left < 0 ||
      top < 0 ||
      left + stack.previewStackWidth > referenceWidth ||
      top + stack.previewStackHeight > referenceHeight) {
    return DepthLockSelection(
      imageSize: stackSize,
      blocker:
          'The stack is ${stack.previewStackWidth} × '
          '${stack.previewStackHeight} but its '
          'reference sub ${p.basename(referencePath)} is ${reference.width} × '
          '${reference.height}. A region drawn here would not land on the '
          'reference frame, so DepthLock cannot anchor it.',
    );
  }

  // Saved goals are drawn through Skotiq's own plate solve for the
  // reference sub when it has one, else through the sub's header solution —
  // both are full TAN geometries, and the stack shares the sub's pixel grid.
  final int? imageId = _capturedImageIdForPath(
    ref.watch(recentSessionFramesProvider),
    referencePath,
  );
  final SolvedWcs? wcs = imageId == null
      ? null
      : _solvedWcs(
          ref.watch(capturedImageWcsProvider(imageId)).valueOrNull,
          stackSize,
        );
  final ReferenceGeometry? geometry =
      wcs != null ? depthLockReferenceFromSolvedWcs(wcs) : reference.geometry;

  return DepthLockSelection(
    referencePath: referencePath,
    capturedImageId: imageId,
    wcs: wcs,
    geometry: geometry,
    imageSize: stackSize,
    isLiveStackReference: true,
    advisory: geometry != null
        ? 'Marking on the stacked image. The goal is anchored to '
            '${p.basename(referencePath)}, the sub the stack is aligned to'
            '${wcs == null ? ', through its own header solution' : ''}.'
        : 'Neither Skotiq nor the file\'s header has a plate solve for '
            'the stack\'s reference sub ${p.basename(referencePath)} yet. '
            'When you mark a region, the imaging host plate-solves that sub '
            'to anchor it.',
  );
});

/// The selection for the canvas the operator is actually looking at.
final depthLockActiveSelectionProvider = Provider<DepthLockSelection>((ref) {
  return switch (ref.watch(depthLockCanvasProvider)) {
    DepthLockCanvas.liveView => ref.watch(depthLockSelectionProvider),
    DepthLockCanvas.liveStack => ref.watch(depthLockStackSelectionProvider),
  };
});
