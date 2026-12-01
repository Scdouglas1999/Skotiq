/// The session review's way to build masters: a shortcut into the Darkroom's
/// guided build for this session's target.
///
/// Masters are built in one place. The guided build combines every night of a
/// target, checks the framing before it integrates, and registers what it
/// writes, so the review hands the operator to it rather than integrating this
/// one night on its own.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_core/models.dart' show IntegratedMaster;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../../utils/darkroom_navigation.dart';
import '../../../../utils/host_only.dart';

/// Where the build button goes for [targetName]: the target's framing check,
/// or the Darkroom's target list when the session names no target.
String sessionReviewBuildLocation(String? targetName) {
  final name = targetName?.trim();
  return name == null || name.isEmpty
      ? darkroomTabLocation(DarkroomTab.targets)
      : darkroomFramingLocation(name);
}

class BuildInDarkroomButton extends ConsumerWidget {
  /// The session's target, as the guided build names it; null when the
  /// session's frames name none.
  final String? targetName;

  /// The button's key; a screen showing the shortcut twice keys each one.
  final Key buttonKey;

  /// The small secondary size of a page header action.
  final bool compact;

  const BuildInDarkroomButton({
    super.key,
    required this.targetName,
    this.buttonKey = const ValueKey('session_review_build_in_darkroom'),
    this.compact = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final refusal = watchHostOnlyRefusal(ref, HostOnlyFeature.darkroom);
    final name = targetName?.trim();
    final where = name == null || name.isEmpty
        ? 'Opens the Darkroom target list, where every target\'s nights are '
            'built into masters together.'
        : 'Opens the framing check for $name in the Darkroom. The build '
            'combines every night of $name, not only this one.';
    const label = 'Build masters in the Darkroom';
    final variant = compact ? ButtonVariant.secondary : ButtonVariant.primary;
    final size = compact ? ButtonSize.small : ButtonSize.medium;
    if (refusal != null) {
      // The reason rides on the accessible name: a tooltip alone does not
      // reach the Linux accessibility bridge.
      return Tooltip(
        message: refusal,
        child: Semantics(
          container: true,
          button: true,
          enabled: false,
          label: unavailableControlName(label, refusal),
          child: ExcludeSemantics(
            child: SkotiqButton(
              key: buttonKey,
              label: label,
              icon: SkotiqIcons.layers,
              variant: variant,
              size: size,
              onPressed: null,
            ),
          ),
        ),
      );
    }
    return Tooltip(
      message: where,
      child: SkotiqButton(
        key: buttonKey,
        label: label,
        icon: SkotiqIcons.layers,
        variant: variant,
        size: size,
        semanticsHint: where,
        onPressed: () => context.go(sessionReviewBuildLocation(targetName)),
      ),
    );
  }
}

/// Opens [master] in the Darkroom editor, where gradient removal, color
/// calibration, star reduction and channel combination are recipe steps.
///
/// Refused on a machine that cannot open the Darkroom, with the reason on the
/// control before anybody presses it.
class EditMasterInDarkroomButton extends ConsumerWidget {
  final IntegratedMaster master;

  const EditMasterInDarkroomButton({super.key, required this.master});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final refusal = watchHostOnlyRefusal(ref, HostOnlyFeature.darkroom);
    const label = 'Edit in the Darkroom';
    final button = SkotiqButton(
      key: const ValueKey('session_review_edit_in_darkroom'),
      label: label,
      icon: SkotiqIcons.aperture,
      variant: ButtonVariant.secondary,
      size: ButtonSize.small,
      onPressed: refusal != null
          ? null
          : () => openDarkroomForMasterRow(context, ref, master.id),
    );
    if (refusal == null) return button;
    return Tooltip(
      message: refusal,
      child: Semantics(
        container: true,
        button: true,
        enabled: false,
        label: unavailableControlName(label, refusal),
        child: ExcludeSemantics(child: button),
      ),
    );
  }
}
