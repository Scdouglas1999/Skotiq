// The sheets the phone's board opens over itself. The board leaves out the
// panel tabs and the plan column; each still exists, whole, one tap away in
// a sheet: a device tile, a setup tool or an action button opens the panel
// at its tab, and "Plan details" opens the plan column.
import 'package:flutter/material.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../night_control_layout.dart';

/// The share of the screen a sheet takes.
const double kPhoneSheetHeight = 0.88;

/// Shows [child] in a sheet that scrolls its own content, as a column of the
/// wide layouts does.
Future<void> showPhoneNightSheet(
  BuildContext context, {
  required String label,
  required Widget child,
}) {
  final colors = context.skotiqColors;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: colors.surface,
    barrierLabel: label,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(SkotiqTokens.radiusXl),
      ),
    ),
    // On Tonight's own navigator, so leaving Tonight closes it; it is
    // measured against the room the shell gives Tonight, above its nav bar.
    builder: (sheetContext) => LayoutBuilder(
      builder: (sheetContext, constraints) {
        final size = MediaQuery.sizeOf(sheetContext);
        final room =
            constraints.hasBoundedHeight ? constraints.maxHeight : size.height;
        return SizedBox(
          height: room * kPhoneSheetHeight,
          child: NightControlDensity(
            // The panel and the plan column scroll themselves, as beside the
            // frame on a wide screen.
            mode: NightControlMode.planDrawer,
            centerWidth: size.width,
            compactHeight: false,
            planDrawerOpen: false,
            openPlanDrawer: null,
            // The steps list closes the plan column after it opens the
            // Sequencer; here that is the sheet.
            closePlanDrawer: () => Navigator.of(sheetContext).maybePop(),
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: label,
              child: child,
            ),
          ),
        );
      },
    ),
  );
}
