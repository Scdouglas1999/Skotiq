import 'package:flutter/material.dart';

import 'package:skotiq_design/skotiq_design.dart';
import '../utils/adaptive_dialog_constraints.dart';
import '../utils/responsive_utils.dart';

/// How a phone-tier [showAdaptiveModal] presents itself.
enum PhoneModalMode {
  /// A draggable bottom sheet anchored to the bottom edge (default).
  bottomSheet,

  /// A full-screen route — use for content-heavy / multi-step modals.
  fullScreen,
}

/// Shows a modal that is a centered, viewport-capped **dialog** on tablet and
/// desktop but becomes a **bottom sheet or full-screen route** on a phone.
///
/// The adaptive replacement for `showDialog` for any modal that would otherwise
/// be a fixed desktop-sized dialog on a phone. On tablet/desktop it reuses
/// [AdaptiveDialogConstraints] so the dialog never overflows a narrow window.
///
/// [phoneMode] picks the phone presentation; the bottom sheet is
/// [showSkotiqSheet], which always opens on the root navigator.
/// [isDismissible] / [barrierLabel] behave as in `showDialog` /
/// `showModalBottomSheet`. [useRootNavigator] applies to the full-screen route
/// and the dialog.
Future<T?> showAdaptiveModal<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double designWidth = 640,
  double? designHeight,
  PhoneModalMode phoneMode = PhoneModalMode.bottomSheet,
  bool isDismissible = true,
  bool useRootNavigator = true,
  String? barrierLabel,
}) {
  // Device-class, not width: a phone in landscape (wide viewport) must still
  // present as a sheet / full-screen route, never a centered desktop dialog.
  if (Responsive.isPhone(context)) {
    switch (phoneMode) {
      case PhoneModalMode.fullScreen:
        // A route is a bare page: it needs its own Material (text styles,
        // ink) and must keep its content out of the status and navigation
        // bars, which a pushed route draws under.
        return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
          MaterialPageRoute<T>(
            fullscreenDialog: true,
            builder: (routeContext) => Material(
              color: routeContext.skotiqColors.surface,
              child: SafeArea(child: builder(routeContext)),
            ),
          ),
        );
      case PhoneModalMode.bottomSheet:
        return showSkotiqSheet<T>(
          context: context,
          builder: builder,
          isDismissible: isDismissible,
          barrierLabel: barrierLabel,
        );
    }
  }

  // Tablet / desktop: a centered, viewport-capped dialog.
  return showDialog<T>(
    context: context,
    barrierDismissible: isDismissible,
    barrierLabel: barrierLabel,
    useRootNavigator: useRootNavigator,
    builder: (dialogContext) {
      final size = AdaptiveDialogConstraints.dialogSize(
        dialogContext,
        designWidth: designWidth,
        designHeight: designHeight,
      );
      final colors = dialogContext.skotiqColors;
      return Dialog(
        backgroundColor: colors.surface,
        insetPadding: const EdgeInsets.all(SkotiqTokens.space2xl),
        shape: RoundedRectangleBorder(
          borderRadius: SkotiqTokens.borderRadiusXl,
          side: BorderSide(color: colors.border),
        ),
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: builder(dialogContext),
        ),
      );
    },
  );
}

/// Builds the content of a draggable [showSkotiqSheet]. Give
/// [scrollController] to the content's main scroll view so dragging the list
/// also resizes the sheet.
typedef SkotiqScrollableSheetBuilder =
    Widget Function(BuildContext context, ScrollController scrollController);

/// The heights of a draggable [showSkotiqSheet], as fractions of the height
/// the sheet may use.
class SkotiqSheetExtent {
  const SkotiqSheetExtent({
    this.initial = 0.7,
    this.min = 0.4,
    this.max = SkotiqTokens.sheetMaxHeightFraction,
  }) : assert(min <= initial && initial <= max);

  final double initial;
  final double min;
  final double max;
}

/// The look every bottom sheet shares. The theme's `bottomSheetTheme` uses
/// these too, so a plain `showModalBottomSheet` matches [showSkotiqSheet].
abstract final class SkotiqSheet {
  /// Black at [SkotiqTokens.opacityScrim], the scrim behind every modal.
  static final Color scrimColor = ImageOverlayColors.shadow.withValues(
    alpha: SkotiqTokens.opacityScrim,
  );

  static const BorderRadius borderRadius = BorderRadius.vertical(
    top: Radius.circular(SkotiqTokens.radiusXl),
  );

  /// The sheet outline: [borderRadius] top corners and a 1px `border` edge.
  static ShapeBorder shape(SkotiqColors colors) => RoundedRectangleBorder(
    borderRadius: borderRadius,
    side: BorderSide(color: colors.border),
  );

  static const BoxConstraints constraints = BoxConstraints(
    maxWidth: SkotiqTokens.sheetMaxWidth,
  );

  /// The handle's size: [SkotiqTokens.sheetHandleWidth] x
  /// [SkotiqTokens.sheetHandleHeight].
  static const Size handleSize = Size(
    SkotiqTokens.sheetHandleWidth,
    SkotiqTokens.sheetHandleHeight,
  );
}

/// The one drag handle at the top of a bottom sheet. [showSkotiqSheet] draws
/// it; sheet content never draws its own.
class SkotiqSheetHandle extends StatelessWidget {
  const SkotiqSheetHandle({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceSm),
      child: Center(
        child: Container(
          width: SkotiqSheet.handleSize.width,
          height: SkotiqSheet.handleSize.height,
          decoration: BoxDecoration(
            color: context.skotiqColors.border,
            borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
          ),
        ),
      ),
    );
  }
}

/// Shows a bottom sheet in the one sheet style, on every platform.
///
/// It opens on the root navigator, so it covers the shell's bottom navigation
/// and mini bar. The sheet draws the surface, the [SkotiqSheet.borderRadius]
/// top corners, the one [SkotiqSheetHandle], the scrim, the bottom safe area
/// and the room the keyboard takes; content draws none of these. The content
/// sees no bottom view inset, so it must not pad for the keyboard itself.
///
/// Give exactly one of [builder] (content sized to itself, capped at
/// [SkotiqTokens.sheetMaxHeightFraction] of the screen) or
/// [scrollableBuilder] (a draggable sheet sized by [extent], for long lists).
Future<T?> showSkotiqSheet<T>({
  required BuildContext context,
  WidgetBuilder? builder,
  SkotiqScrollableSheetBuilder? scrollableBuilder,
  SkotiqSheetExtent extent = const SkotiqSheetExtent(),
  bool isDismissible = true,
  String? barrierLabel,
}) {
  assert(
    (builder == null) != (scrollableBuilder == null),
    'Give exactly one of builder and scrollableBuilder.',
  );
  final colors = context.skotiqColors;
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    isDismissible: isDismissible,
    enableDrag: isDismissible,
    showDragHandle: false,
    backgroundColor: colors.surface,
    barrierColor: SkotiqSheet.scrimColor,
    barrierLabel: barrierLabel,
    shape: SkotiqSheet.shape(colors),
    clipBehavior: Clip.antiAlias,
    constraints: SkotiqSheet.constraints,
    builder: (sheetContext) {
      final Widget body;
      if (scrollableBuilder != null) {
        body = DraggableScrollableSheet(
          expand: false,
          initialChildSize: extent.initial,
          minChildSize: extent.min,
          maxChildSize: extent.max,
          builder: (dragContext, scrollController) => Column(
            children: [
              const SkotiqSheetHandle(),
              Expanded(child: scrollableBuilder(dragContext, scrollController)),
            ],
          ),
        );
      } else {
        final maxHeight =
            MediaQuery.sizeOf(sheetContext).height *
            SkotiqTokens.sheetMaxHeightFraction;
        body = ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SkotiqSheetHandle(),
              // Built below the inset removal, so it sees no keyboard.
              Flexible(child: Builder(builder: builder!)),
            ],
          ),
        );
      }
      return Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: MediaQuery.removeViewInsets(
          context: sheetContext,
          removeBottom: true,
          child: SafeArea(top: false, child: body),
        ),
      );
    },
  );
}
