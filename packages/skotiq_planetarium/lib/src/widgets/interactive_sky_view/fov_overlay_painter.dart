part of '../interactive_sky_view.dart';

/// FOV rectangle overlay painter.
///
/// Everything it draws is placed through [SkyProjector], so the sensor
/// footprint lands exactly where the stars say it should.
///
/// One limitation is deliberate and explicit: pinning the box to a fixed
/// [fovCenter] in [SkyViewMode.horizontal] needs the observer latitude and
/// local sidereal time to rotate RA/Dec into alt/az, and the host does not pass
/// them to this painter (it does pass them to the measurement overlay). In that
/// frame a *pinned* box is therefore not drawn at all rather than drawn in the
/// wrong place. An unpinned box — the common case, [fovCenter] `null` — is
/// centered on the view and is correct in both frames.
class _FOVOverlayPainter extends CustomPainter {
  final SkyViewState viewState;
  final double? fovWidth;
  final double? fovHeight;
  final CelestialCoordinate? fovCenter;
  final double rotation;
  final bool showCrosshair;

  _FOVOverlayPainter({
    required this.viewState,
    this.fovWidth,
    this.fovHeight,
    this.fovCenter,
    this.rotation = 0,
    this.showCrosshair = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final width = fovWidth;
    final height = fovHeight;
    if (width == null || height == null) return;
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      return;
    }
    if (size.shortestSide <= 0 || viewState.fieldOfView <= 0) return;

    final projector = SkyProjector.forSize(viewState, size);
    final center = projector.screenCenter;
    final scale = projector.pixelsPerDegree;

    // Convert FOV to screen pixels
    final rectWidth = width * scale;
    final rectHeight = height * scale;

    // Place the box. An unpinned box sits at the view center; a pinned one is
    // projected through the same maths as the stars, so it lands on the target
    // in every projection, at any view rotation, and across the 0h/24h seam.
    // A null projection means the target is behind the viewer (or unplaceable
    // in this frame) — draw nothing rather than garbage.
    Offset rectCenter = center;
    // Screen angle of celestial north at the box: exactly the view rotation at
    // the view center, and the projection-tilted local north anywhere else.
    double northAngleRad = viewState.rotation * math.pi / 180;
    final target = fovCenter;
    if (target != null) {
      final projected = projector.project(target);
      if (projected == null) return;
      rectCenter = projected;
      northAngleRad = projector.northAngleAt(target) ?? northAngleRad;
    }

    // Draw FOV rectangle
    canvas.save();
    canvas.translate(rectCenter.dx, rectCenter.dy);
    canvas.rotate(rotation * math.pi / 180 + northAngleRad);

    final rect = Rect.fromCenter(
      center: Offset.zero,
      width: rectWidth,
      height: rectHeight,
    );

    final borderPaint = Paint()
      ..color = FieldOfViewColors.green
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;

    canvas.drawRect(rect, borderPaint);

    // Draw corner brackets
    final bracketLength = math.min(rectWidth, rectHeight) * 0.1;
    final bracketPaint = Paint()
      ..color = FieldOfViewColors.green
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;

    // Top-left
    canvas.drawLine(
      Offset(-rectWidth / 2, -rectHeight / 2 + bracketLength),
      Offset(-rectWidth / 2, -rectHeight / 2),
      bracketPaint,
    );
    canvas.drawLine(
      Offset(-rectWidth / 2, -rectHeight / 2),
      Offset(-rectWidth / 2 + bracketLength, -rectHeight / 2),
      bracketPaint,
    );

    // Top-right
    canvas.drawLine(
      Offset(rectWidth / 2 - bracketLength, -rectHeight / 2),
      Offset(rectWidth / 2, -rectHeight / 2),
      bracketPaint,
    );
    canvas.drawLine(
      Offset(rectWidth / 2, -rectHeight / 2),
      Offset(rectWidth / 2, -rectHeight / 2 + bracketLength),
      bracketPaint,
    );

    // Bottom-right
    canvas.drawLine(
      Offset(rectWidth / 2, rectHeight / 2 - bracketLength),
      Offset(rectWidth / 2, rectHeight / 2),
      bracketPaint,
    );
    canvas.drawLine(
      Offset(rectWidth / 2, rectHeight / 2),
      Offset(rectWidth / 2 - bracketLength, rectHeight / 2),
      bracketPaint,
    );

    // Bottom-left
    canvas.drawLine(
      Offset(-rectWidth / 2 + bracketLength, rectHeight / 2),
      Offset(-rectWidth / 2, rectHeight / 2),
      bracketPaint,
    );
    canvas.drawLine(
      Offset(-rectWidth / 2, rectHeight / 2),
      Offset(-rectWidth / 2, rectHeight / 2 - bracketLength),
      bracketPaint,
    );

    if (showCrosshair) {
      final crosshairPaint = Paint()
        ..color = FieldOfViewColors.green.withValues(alpha: 0.5)
        ..strokeWidth = 1;

      canvas.drawLine(
        const Offset(-15, 0),
        const Offset(15, 0),
        crosshairPaint,
      );
      canvas.drawLine(
        const Offset(0, -15),
        const Offset(0, 15),
        crosshairPaint,
      );
    }

    // Draw rotation indicator
    if (rotation != 0) {
      canvas.drawLine(
        Offset(0, -rectHeight / 2 - 20),
        Offset(0, -rectHeight / 2 - 5),
        borderPaint,
      );
    }

    canvas.restore();

    // Draw FOV dimensions label
    final fovText =
        '${width.toStringAsFixed(2)}° × ${height.toStringAsFixed(2)}°';
    final textPainter = TextPainter(
      text: TextSpan(
        text: fovText,
        style: SkotiqTypography.canvas(
          color: FieldOfViewColors.green,
          fontSize: SkotiqTypography.fontSize11,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset(
        rectCenter.dx - textPainter.width / 2,
        rectCenter.dy + rectHeight / 2 + 10,
      ),
    );
  }

  @override
  bool shouldRepaint(covariant _FOVOverlayPainter oldDelegate) {
    return showCrosshair != oldDelegate.showCrosshair ||
        viewState != oldDelegate.viewState ||
        fovWidth != oldDelegate.fovWidth ||
        fovHeight != oldDelegate.fovHeight ||
        // Without this the box stays where it was when the user picks a new
        // target — the overlay would point at the previous object.
        fovCenter != oldDelegate.fovCenter ||
        rotation != oldDelegate.rotation;
  }
}
