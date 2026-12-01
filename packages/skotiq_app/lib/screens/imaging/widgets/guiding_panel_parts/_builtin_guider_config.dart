// Built-in guider configuration section.
part of '../guiding_panel.dart';

/// The built-in guider's settings behind a collapsible header, shown while
/// the built-in guider is the active guider.
class _BuiltinGuiderConfigSection extends StatelessWidget {
  final SkotiqColors colors;
  final bool isExpanded;
  final VoidCallback onToggle;

  const _BuiltinGuiderConfigSection({
    required this.colors,
    required this.isExpanded,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: onToggle,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Row(
              children: [
                Icon(
                  isExpanded
                      ? SkotiqIcons.chevronDown
                      : SkotiqIcons.chevronRight,
                  size: 14,
                  color: colors.textPrimary,
                ),
                const SizedBox(width: 6),
                Text(
                  'Guider configuration',
                  style:
                      SkotiqTypography.h6.copyWith(color: colors.textPrimary),
                ),
              ],
            ),
          ),
        ),
        if (isExpanded) ...[
          const SizedBox(height: 12),
          SkotiqCard(
            padding: const EdgeInsets.all(14),
            borderRadius: SkotiqTokens.radiusLg,
            child: const BuiltinGuiderSettings(),
          ),
        ],
      ],
    );
  }
}
