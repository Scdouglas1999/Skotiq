import 'package:flutter/material.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// One line saying a value the surface reads could not be read, why, and
/// what the surface does without it. Used where the value only refines the
/// surface, so nothing else is blocked.
class CouldNotReadNote extends StatelessWidget {
  const CouldNotReadNote({
    super.key,
    required this.what,
    required this.error,
    this.consequence,
  }) : chipLabel = null;

  /// The note as a warning chip labeled [chipLabel], for a row of actions;
  /// the full sentence is its tooltip.
  const CouldNotReadNote.chip({
    super.key,
    required this.what,
    required this.error,
    required String this.chipLabel,
    this.consequence,
  });

  /// What could not be read, as it reads after "Could not read".
  final String what;

  final Object error;

  /// What the surface does without it, as a sentence.
  final String? consequence;

  final String? chipLabel;

  String get message {
    final reason = 'Could not read $what: ${userFacingError(error)}';
    return consequence == null ? reason : '$reason. $consequence';
  }

  @override
  Widget build(BuildContext context) {
    if (chipLabel case final label?) {
      return Tooltip(
        message: message,
        child: SkotiqChip(
          label: label,
          icon: SkotiqIcons.warning,
          tone: ChipTone.warning,
        ),
      );
    }
    final colors = SkotiqColors.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(SkotiqIcons.warning, size: 14, color: colors.warning),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            message,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: SkotiqTypography.fontSize12,
            ),
          ),
        ),
      ],
    );
  }
}
