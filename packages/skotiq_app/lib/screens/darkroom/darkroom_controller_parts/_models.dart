part of '../darkroom_controller.dart';

/// The words the step card prints for a stage.
extension DarkroomOpStageLabel on DarkroomOpStage {
  String get label {
    switch (this) {
      case DarkroomOpStage.linear:
        return 'Linear';
      case DarkroomOpStage.stretched:
        return 'Stretched';
      case DarkroomOpStage.unmodelled:
        return 'Stage unstated';
    }
  }
}

/// Which control the editor draws for a parameter.
extension DarkroomParamSpecControl on DarkroomParamSpec {
  /// True when a continuous control can span this parameter's range.
  ///
  /// A slider over `blackPoint`'s documented ±1e12 range moves by 4×10⁹ per
  /// pixel of travel, so wide-ranged parameters take a typed field instead. The
  /// threshold is a span a slider can resolve to roughly one part in a thousand
  /// across a panel a few hundred pixels wide.
  bool get isSliderRanged {
    final lo = min;
    final hi = max;
    if (lo == null || hi == null) return false;
    if (!lo.isFinite || !hi.isFinite) return false;
    final span = hi - lo;
    return span > 0 && span <= kDarkroomSliderMaxSpan;
  }
}

/// The pixels of one render, in the shape [AstroImageViewer] decodes.
@immutable
class DarkroomPreviewImage {
  final int width;
  final int height;
  final bool isColor;

  /// Row-major RGBA8 samples, four bytes per pixel.
  final Uint8List rgba;

  /// The display transfer the engine applied — a still-linear stage is shown
  /// through a screen transfer, and saying so is what keeps the picture from
  /// being read as the recipe's own output.
  final DarkroomEncoding encoding;

  /// The pyramid level rendered (level 0 is the master's own pixels), or null
  /// when the reply named none.
  final int? level;

  /// Rendered pixels per master pixel at [level] — `1.0` at level 0, `0.5` one
  /// level down, and so on. The zoom readout multiplies by it so the percentage
  /// on screen is relative to the MASTER, not to whichever level happened to be
  /// cheap enough to render. Null when the reply stated no scale, and the
  /// readout then says so rather than claiming master-resolution pixels.
  final double? scaleFromMaster;

  const DarkroomPreviewImage({
    required this.width,
    required this.height,
    required this.isColor,
    required this.rgba,
    required this.encoding,
    required this.level,
    required this.scaleFromMaster,
  });
}

/// A master that has no recipe yet, and the two ways to give it one.
@immutable
class DarkroomStartOffer {
  final int masterId;

  /// The target the master was integrated for, carried onto the new recipe so
  /// the row keeps the same identity the master has.
  final int? targetId;

  final String masterName;
  final String masterFitsPath;
  final int channels;
  final int width;
  final int height;

  const DarkroomStartOffer({
    required this.masterId,
    required this.targetId,
    required this.masterName,
    required this.masterFitsPath,
    required this.channels,
    required this.width,
    required this.height,
  });

  /// True when the master has the three channels the color calibration fits.
  bool get isColor => channels == 3;
}
