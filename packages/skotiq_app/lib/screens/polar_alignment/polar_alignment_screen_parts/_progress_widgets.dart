part of '../polar_alignment_screen.dart';

class _ProgressStep extends StatelessWidget {
  final SkotiqColors colors;
  final int number;
  final String label;
  final bool isActive;
  final bool isComplete;

  const _ProgressStep({
    required this.colors,
    required this.number,
    required this.label,
    required this.isActive,
    required this.isComplete,
  });

  @override
  Widget build(BuildContext context) {
    final color = isComplete
        ? colors.success
        : isActive
            ? colors.primary
            : colors.textMuted;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: isComplete || isActive
                ? color.withValues(alpha: 0.2)
                : colors.surfaceAlt,
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 1.5),
          ),
          child: Center(
            child: isComplete
                ? Icon(SkotiqIcons.check, size: 12, color: color)
                : Text(
                    number.toString(),
                    style: TextStyle(
                      fontSize: SkotiqTypography.fontSize10,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
          ),
        ),
        const SizedBox(width: SkotiqTokens.spaceXs),
        Text(
          label,
          style: TextStyle(
            fontSize: SkotiqTypography.fontSize11,
            fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
            color: color,
          ),
        ),
      ],
    );
  }
}

class _ProgressConnector extends StatelessWidget {
  final SkotiqColors colors;
  final bool isComplete;

  const _ProgressConnector({
    required this.colors,
    required this.isComplete,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 16,
      height: 2,
      margin: const EdgeInsets.symmetric(horizontal: SkotiqTokens.spaceXs),
      color: isComplete ? colors.success : colors.border,
    );
  }
}
