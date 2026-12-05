import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import '../layout/shell_layout.dart';
import 'adaptive_dialog_constraints.dart';

/// Responsive breakpoint utilities for adaptive UI layouts.
///
/// Usage:
/// ```dart
/// if (Responsive.isMobile(context)) {
///   // Mobile layout
/// }
/// ```
abstract final class Responsive {
  Responsive._();

  /// Returns true on a **phone**, in either orientation: [ShellLayout.isPhone].
  ///
  /// Prefer this, or a [LayoutBuilder] reading the region's own width, when
  /// building phone layouts. [isMobile] (`< 768`) lumps small tablets in with
  /// phones. Pair with [isPhoneLandscape] to choose the per-orientation
  /// reflow.
  static bool isPhone(BuildContext context) => ShellLayout.of(context).isPhone;

  /// A phone or a small tablet: [ShellLayout.tierBelowTablet]. For phone
  /// reflow use [isPhone].
  static bool isMobile(BuildContext context) =>
      ShellLayout.of(context).tierBelowTablet;

  /// [ShellLayout.tierAtLeastDesktop].
  static bool isDesktop(BuildContext context) =>
      ShellLayout.of(context).tierAtLeastDesktop;

  /// Dialog constraints that fit within the viewport: the preferred size capped
  /// at [maxWidthPercent] / [maxHeightPercent] of the screen, floored at
  /// [minWidth] / [minHeight].
  static BoxConstraints dialogConstraints(
    BuildContext context, {
    double maxWidthPercent = AdaptiveDialogConstraints.defaultWidthFraction,
    double maxHeightPercent = AdaptiveDialogConstraints.defaultHeightFraction,
    double? preferredWidth,
    double? preferredHeight,
    double? minWidth,
    double? minHeight,
  }) {
    final size = MediaQuery.sizeOf(context);
    final maxW = size.width * maxWidthPercent;
    final maxH = size.height * maxHeightPercent;
    final resolvedMaxWidth = preferredWidth != null
        ? math.min(preferredWidth, maxW)
        : maxW;
    final resolvedMaxHeight = preferredHeight != null
        ? math.min(preferredHeight, maxH)
        : maxH;

    return BoxConstraints(
      // A desktop-oriented minimum must never make the constraints invalid on
      // a viewport whose responsive maximum is smaller than that minimum.
      minWidth: math.min(minWidth ?? 0.0, resolvedMaxWidth),
      minHeight: math.min(minHeight ?? 0.0, resolvedMaxHeight),
      maxWidth: resolvedMaxWidth,
      maxHeight: resolvedMaxHeight,
    );
  }

  /// Calculates responsive panel width based on screen size.
  ///
  /// [initialPercent] - Initial width as percentage of screen width
  /// [minPercent] - Minimum width as percentage of screen width
  /// [maxPercent] - Maximum width as percentage of screen width
  /// [absoluteMin] - Absolute minimum width in logical pixels
  /// [absoluteMax] - Absolute maximum width in logical pixels
  static ({double initial, double min, double max}) panelDimensions(
    BuildContext context, {
    double initialPercent = 0.25,
    double minPercent = 0.15,
    double maxPercent = 0.4,
    double absoluteMin = 200.0,
    double absoluteMax = 500.0,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    return (
      initial: (screenWidth * initialPercent).clamp(absoluteMin, absoluteMax),
      min: (screenWidth * minPercent).clamp(absoluteMin * 0.8, absoluteMin),
      max: (screenWidth * maxPercent).clamp(absoluteMax * 0.7, absoluteMax),
    );
  }

  static bool isPortrait(BuildContext context) => !isLandscape(context);

  static bool isLandscape(BuildContext context) =>
      ShellLayout.of(context).isLandscape;

  /// True on a **phone held in landscape** (see [isPhone] — device-class on
  /// mobile, so this fires correctly when a phone is rotated).
  ///
  /// In this configuration there is usually enough width to place the
  /// image/canvas beside its controls (a side-by-side split) even though the
  /// device is a phone. Pair with [TwoPane] / [AdaptivePanelLayout]. Do NOT
  /// fall through to the tablet/desktop layout here — a landscape phone is
  /// still a phone and must reflow, not show desktop chrome.
  static bool isPhoneLandscape(BuildContext context) =>
      isPhone(context) && isLandscape(context);

  /// Returns true if the screen is ultrawide (aspect ratio > 2.0).
  ///
  /// Ultrawide screens (21:9, 32:9) need special layout considerations.
  static bool isUltraWideAspect(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width / size.height > 2.0;
  }

  /// Returns true if the screen is approximately square (aspect ratio 0.8-1.25).
  static bool isSquareAspect(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final ratio = size.width / size.height;
    return ratio >= 0.8 && ratio <= 1.25;
  }

  /// Returns the aspect ratio of the screen (width / height).
  static double aspectRatio(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width / size.height;
  }

  /// Picks a value by aspect-ratio band: square from 0.8 to 1.25 when
  /// [square] is given, portrait below 1.0, ultrawide above 2.0, landscape
  /// otherwise. [ultrawide] falls back to [landscape].
  static T aspectValue<T>(
    BuildContext context, {
    required T portrait,
    T? square,
    required T landscape,
    T? ultrawide,
  }) {
    if (square != null && isSquareAspect(context)) return square;
    if (isPortrait(context)) return portrait;
    if (isUltraWideAspect(context)) return ultrawide ?? landscape;
    return landscape;
  }

  /// Returns the number of columns for a grid based on screen width.
  ///
  /// [minItemWidth] - Minimum width for each item in logical pixels.
  /// [maxColumns] - Maximum number of columns allowed.
  static int gridColumns(
    BuildContext context, {
    double minItemWidth = 300,
    int maxColumns = 6,
  }) {
    final width = MediaQuery.sizeOf(context).width;
    final columns = (width / minItemWidth).floor();
    return columns.clamp(1, maxColumns);
  }

  /// Maximum width for panels overlaid on image/canvas previews.
  ///
  /// Shrinks on narrow viewports using [widthFraction] while never exceeding
  /// [maxAbsolute] (default 320 logical pixels).
  static double previewOverlayMaxWidth(
    double viewportWidth, {
    double maxAbsolute = 320,
    double widthFraction = 0.4,
  }) {
    if (viewportWidth <= 0) return maxAbsolute;
    return math.min(maxAbsolute, viewportWidth * widthFraction);
  }
}
