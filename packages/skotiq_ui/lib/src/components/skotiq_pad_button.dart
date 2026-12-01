import 'package:flutter/material.dart';

import 'package:skotiq_design/skotiq_design.dart';

/// One square of a move pad: a direction letter, or the pad's Stop.
///
/// The face only. A pad that moves while a square is held drives it with its
/// own pointer listener and passes [active]; a square that acts on a tap
/// passes [onTap].
class SkotiqPadButton extends StatelessWidget {
  const SkotiqPadButton({
    super.key,
    required this.label,
    this.enabled = true,
    this.active = false,
    this.focused = false,
    this.destructive = false,
    this.onTap,
  });

  final String label;

  /// False mutes the label.
  final bool enabled;

  /// The square is held down and its axis is moving.
  final bool active;

  /// Keyboard focus is on the square.
  final bool focused;

  /// The pad's Stop: hollow with an error outline and error ink.
  final bool destructive;

  final VoidCallback? onTap;

  /// The square's edge in logical pixels.
  static const double extent = SkotiqTokens.padButtonSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final radius = SkotiqTokens.borderRadiusButton;
    final ink = !enabled
        ? colors.textMuted
        : destructive
        ? colors.error
        : colors.textPrimary;
    final side = focused
        ? BorderSide(color: colors.primary, width: 2)
        : destructive
        ? BorderSide(
            color: colors.error.withValues(alpha: SkotiqTokens.opacityMuted),
          )
        : BorderSide.none;
    return SizedBox(
      width: extent,
      height: extent,
      child: Material(
        color: active
            ? colors.primary.withValues(alpha: SkotiqTokens.opacityStrong)
            : destructive
            ? Colors.transparent
            : colors.surfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: radius, side: side),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.clip,
              style:
                  (destructive
                          ? SkotiqTypography.labelStrongSm
                          : SkotiqTypography.labelStrong)
                      .copyWith(color: ink),
            ),
          ),
        ),
      ),
    );
  }
}
