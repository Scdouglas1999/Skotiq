part of '../mobile_widgets.dart';

class CompassCalibrationDialog extends StatelessWidget {
  const CompassCalibrationDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return SkotiqDialog(
      title: 'Compass calibration',
      icon: SkotiqIcons.compass,
      width: SkotiqDialog.widthConfirm,
      actions: [
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(false),
          label: 'Cancel',
          variant: ButtonVariant.ghost,
        ),
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(true),
          label: 'Enable sky aiming',
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'For accurate sky aiming, calibrate your compass by moving your device in a figure-8 pattern several times.',
            style: SkotiqTypography.body.copyWith(color: colors.textPrimary),
          ),
          const SizedBox(height: SkotiqTokens.spaceLg),
          Container(
            padding: const EdgeInsets.all(SkotiqTokens.spaceMd),
            decoration: SkotiqDecorations.emphasisSurface(colors.info),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tips for best results:',
                  style:
                      SkotiqTypography.labelStrong.copyWith(color: colors.info),
                ),
                const SizedBox(height: SkotiqTokens.spaceSm),
                const _CalibrationTip(
                    text: 'Move away from metal objects and magnets'),
                const _CalibrationTip(
                    text: 'Remove phone cases with magnetic clasps'),
                const _CalibrationTip(
                    text: 'Rotate device slowly in all three axes'),
                const _CalibrationTip(
                    text:
                        'A colored dot shows accuracy: green = good, red = poor'),
              ],
            ),
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          Text(
            'Accuracy of a few degrees is typical for phone compasses. This mode is best for quick sky orientation, not precision pointing.',
            style: SkotiqTypography.caption.copyWith(color: colors.textMuted),
          ),
        ],
      ),
    );
  }
}

class _CalibrationTip extends StatelessWidget {
  final String text;

  const _CalibrationTip({required this.text});

  @override
  Widget build(BuildContext context) {
    final accent = SkotiqColors.of(context).info;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Icon(SkotiqIcons.check, size: 12, color: accent),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                  fontSize: SkotiqTypography.fontSize12, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }
}
