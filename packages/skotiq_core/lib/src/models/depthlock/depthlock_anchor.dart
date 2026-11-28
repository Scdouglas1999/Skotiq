/// What a client sends to anchor a DepthLock region, and what the imaging
/// host answers.
///
/// The host owns the frames, their plate solves and the calibration library,
/// so a client names only the frame and the two rectangles drawn on it. The
/// host resolves everything else and answers with a definition the goal
/// editor opens on.
library;

import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../calibration/calibration_library_models.dart';
import '../imaging/gnomonic_projection.dart';
import 'depthlock_models.dart';

/// A rectangle drawn on a frame, in that frame's 0-based image pixels, with
/// the corners in any order.
@immutable
class DepthLockPixelRect {
  const DepthLockPixelRect({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final double x0;
  final double y0;
  final double x1;
  final double y1;

  factory DepthLockPixelRect.fromJson(Map<String, dynamic> json) =>
      DepthLockPixelRect(
        x0: (json['x0'] as num).toDouble(),
        y0: (json['y0'] as num).toDouble(),
        x1: (json['x1'] as num).toDouble(),
        y1: (json['y1'] as num).toDouble(),
      );

  Map<String, dynamic> toJson() => {'x0': x0, 'y0': y0, 'x1': x1, 'y1': y1};
}

/// A region marked on a frame the imaging host holds.
@immutable
class DepthLockAnchorRequest {
  const DepthLockAnchorRequest({
    required this.framePath,
    this.capturedImageId,
    required this.structure,
    required this.background,
    this.drawnOnWidth,
    this.drawnOnHeight,
    this.frameCapturedAt,
    this.projectId,
  });

  /// The frame's path on the imaging host.
  final String framePath;

  /// The frame's `captured_images` row on the host, when the client knows
  /// it. The host otherwise looks the row up by [framePath].
  final int? capturedImageId;
  final DepthLockPixelRect structure;
  final DepthLockPixelRect background;

  /// The pixel grid the rectangles were drawn on, when the client knows it.
  /// A live stack is drawn on its own image, which has to share the
  /// reference sub's grid for the rectangles to mean anything.
  final int? drawnOnWidth;
  final int? drawnOnHeight;

  /// When the frame the region was marked on was captured (its exposure
  /// start). The live view writes every frame over one file, so this is what
  /// tells the host whether that file still holds the frame.
  final DateTime? frameCapturedAt;

  /// The project the operator has open on the client, if any.
  final String? projectId;

  factory DepthLockAnchorRequest.fromJson(Map<String, dynamic> json) =>
      DepthLockAnchorRequest(
        framePath: json['framePath'] as String,
        capturedImageId: (json['capturedImageId'] as num?)?.toInt(),
        structure: DepthLockPixelRect.fromJson(
          (json['structure'] as Map).cast<String, dynamic>(),
        ),
        background: DepthLockPixelRect.fromJson(
          (json['background'] as Map).cast<String, dynamic>(),
        ),
        drawnOnWidth: (json['drawnOnWidth'] as num?)?.toInt(),
        drawnOnHeight: (json['drawnOnHeight'] as num?)?.toInt(),
        frameCapturedAt: switch (json['frameCapturedAt']) {
          final num millis => DateTime.fromMillisecondsSinceEpoch(
            millis.toInt(),
            isUtc: true,
          ),
          _ => null,
        },
        projectId: json['projectId'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'framePath': framePath,
    if (capturedImageId != null) 'capturedImageId': capturedImageId,
    'structure': structure.toJson(),
    'background': background.toJson(),
    if (drawnOnWidth != null) 'drawnOnWidth': drawnOnWidth,
    if (drawnOnHeight != null) 'drawnOnHeight': drawnOnHeight,
    if (frameCapturedAt != null)
      'frameCapturedAt': frameCapturedAt!.toUtc().millisecondsSinceEpoch,
    if (projectId != null) 'projectId': projectId,
  };
}

/// The host's answer to a [DepthLockAnchorRequest]: a definition a new goal
/// opens its editor on, and the calibration masters the host's library
/// matched for the frame.
@immutable
class DepthLockAnchoredGoal {
  const DepthLockAnchoredGoal({
    required this.definition,
    this.capturedImageId,
    this.masters,
    this.mastersIssue,
  });

  /// The reference geometry, acquisition and sky rectangles come from the
  /// host's own record of the frame. `darkPath` and `flatPath` are the
  /// library's matches, or empty where nothing matched.
  final DepthLockGoalDefinition definition;

  /// The frame's `captured_images` row on the host, when it has one.
  final int? capturedImageId;

  /// What the host's calibration library matched for the frame, or null when
  /// the library could not answer ([mastersIssue] says why).
  final CalibrationMatchSet? masters;
  final String? mastersIssue;

  factory DepthLockAnchoredGoal.fromJson(Map<String, dynamic> json) {
    final masters = json['masters'];
    return DepthLockAnchoredGoal(
      definition: DepthLockGoalDefinition.fromJson(
        (json['definition'] as Map).cast<String, dynamic>(),
      ),
      capturedImageId: (json['capturedImageId'] as num?)?.toInt(),
      masters: masters is Map
          ? CalibrationMatchSet.fromJson(masters.cast<String, dynamic>())
          : null,
      mastersIssue: json['mastersIssue'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'definition': definition.toJson(),
    if (capturedImageId != null) 'capturedImageId': capturedImageId,
    if (masters != null) 'masters': masters!.toJson(),
    if (mastersIssue != null) 'mastersIssue': mastersIssue,
  };
}

/// The host could not anchor the region; [message] is one sentence for the
/// operator.
class DepthLockAnchorRefusal implements Exception {
  const DepthLockAnchorRefusal(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The goal spec's text for an id or a file path a goal does not have.
///
/// The native spec takes plain strings, not options, so "no project", "no
/// target", "no profile" and "no master" are each the empty string; the native
/// side refuses a non-empty master path that does not resolve.
String depthLockSpecText(Object? value) => value == null ? '' : '$value';

/// The aperture side a new goal opens on, in arcseconds: the Faint preset.
const double kDepthLockSeedScaleArcsec = 10;

/// The signal-to-noise threshold a new goal opens on: the Faint preset.
const double kDepthLockSeedThreshold = 5;

/// The coverage a new goal starts on: nine apertures in ten must stay
/// measurable. It is the loosest the native estimator accepts, which is the
/// right default for a region an operator drew by hand around real structure.
const double kDepthLockDefaultCoverage = 0.9;

/// The error floor a freshly built definition carries until the editor has
/// derived one from the operator's masters.
///
/// It exists only because the native validator refuses a floor of zero, so a
/// definition has to hold *something* to be checkable at all. Its source note
/// says exactly that, so a goal can never be saved with a number nobody chose:
/// the editor replaces both the moment `suggestDepthLockFloor` answers, and
/// refuses to save while neither a derived nor a typed floor exists.
const double kDepthLockSeedFloorAdu = 0.5;

/// The source note that ships with [kDepthLockSeedFloorAdu].
const String kDepthLockSeedFloorSource = 'Not yet derived from your masters';

/// [scaleArcsec] pulled inside the sampler's limits for a frame at
/// [pixelScaleArcsec].
///
/// The sampler refuses an aperture narrower than 4 or wider than 64 native
/// pixels, and the measurement definition refuses anything under 2″. A preset
/// is a nominal angular size, so on a very long or very short focal length it
/// has to give way to the instrument rather than produce a definition the
/// validator rejects.
double depthLockClampedScaleArcsec(
  double scaleArcsec, {
  required double pixelScaleArcsec,
}) {
  if (pixelScaleArcsec <= 0) return scaleArcsec;
  final double lower = math.max(2.0, 4.0 * pixelScaleArcsec);
  final double upper = math.max(lower, 64.0 * pixelScaleArcsec);
  final double clamped = scaleArcsec.clamp(lower, upper).toDouble();
  return double.parse(clamped.toStringAsFixed(2));
}

/// An aperture side that is legal for both the sampler and the grid.
///
/// The native limits pull in opposite directions: the sampler wants an
/// aperture of 4–64 native pixels, and the grid wants 16–256 whole apertures
/// inside the region. This picks a scale near a hundred apertures and then
/// pulls it inside whichever bound it broke, so the editor opens on something
/// the validator accepts instead of on an error the operator did not cause.
double depthLockProposedScaleArcsec({
  required double regionWidthArcsec,
  required double regionHeightArcsec,
  required double pixelScaleArcsec,
}) {
  final double lower = math.max(2.0, 4.0 * pixelScaleArcsec);
  final double upper = math.max(lower, 64.0 * pixelScaleArcsec);
  final double shortSide = math.min(regionWidthArcsec, regionHeightArcsec);
  double scale = shortSide <= 0 ? lower : shortSide / 10.0;
  scale = scale.clamp(lower, upper);

  int cells(double side) {
    final int columns = (regionWidthArcsec / side).floor();
    final int rows = (regionHeightArcsec / side).floor();
    return columns <= 0 || rows <= 0 ? 0 : columns * rows;
  }

  // Coarsen while the grid is too fine, then refine while it is too coarse.
  // Both loops are bounded by the sampler's own limits, so neither can run
  // away on a degenerate region.
  var guard = 0;
  while (cells(scale) > 256 && scale < upper && guard++ < 32) {
    scale = math.min(upper, scale * 1.25);
  }
  guard = 0;
  while (cells(scale) < 16 && scale > lower && guard++ < 32) {
    scale = math.max(lower, scale / 1.25);
  }
  return double.parse(scale.toStringAsFixed(2));
}

/// The frozen reference geometry equivalent to [wcs], or null when [wcs]
/// cannot anchor a region.
///
/// The native side speaks FITS: 1-based `CRPIX`, and a CD matrix that maps
/// `(x − (crpix1−1), y − (crpix2−1))` straight to the tangent-plane
/// `(xi, eta)` in degrees. [SolvedWcs] uses the same mapping in 0-based
/// pixels about its reference pixel, so its effective CD matrix (the solver's
/// own, or one rebuilt from scale, rotation and parity) carries straight over.
ReferenceGeometry? depthLockReferenceFromSolvedWcs(SolvedWcs wcs) {
  if (!wcs.isValid) return null;
  final fits = wcs.fitsTerms;
  var crval1 = fits.crval1 % 360.0;
  if (crval1 < 0) crval1 += 360.0;
  final double crval2 = fits.crval2;
  // The native validator refuses a reference outside ±85° — the tangent plane
  // stops behaving near the pole — so refuse here rather than let the create
  // call fail with geometry the operator cannot see anything wrong with.
  if (crval2.abs() > 85.0) return null;

  return ReferenceGeometry(
    width: wcs.imageWidth,
    height: wcs.imageHeight,
    crval1: crval1,
    crval2: crval2,
    crpix1: fits.crpix1,
    crpix2: fits.crpix2,
    cd1_1: fits.cd1_1,
    cd1_2: fits.cd1_2,
    cd2_1: fits.cd2_1,
    cd2_2: fits.cd2_2,
  );
}
