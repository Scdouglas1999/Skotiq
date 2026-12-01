part of '../sequence_toolbar.dart';

/// A single toolbar action. `isDivider == true` represents a visual
/// separator between groups (inline) or the start of a new section in
/// the overflow menu. Both renderings are driven by the same data so a hidden
/// button never silently disappears.
class _ToolbarAction {
  final IconData? icon;
  final String? label;
  final VoidCallback? onPressed;
  final bool isDivider;

  const _ToolbarAction({
    required this.icon,
    required this.label,
    required this.onPressed,
  }) : isDivider = false;

  const _ToolbarAction.divider()
      : icon = null,
        label = null,
        onPressed = null,
        isDivider = true;
}

/// The canvas bar's "more" menu: every secondary action, in one popup.
///
/// Entries are disabled-but-visible when an action's `onPressed` is null,
/// matching the inline behavior.
class _ToolbarOverflowMenu extends StatelessWidget {
  final List<_ToolbarAction> actions;

  const _ToolbarOverflowMenu({required this.actions});

  @override
  Widget build(BuildContext context) {
    final entries = <SkotiqMenuEntry<int>>[];
    for (var i = 0; i < actions.length; i++) {
      final a = actions[i];
      if (a.isDivider) {
        if (entries.isNotEmpty) entries.add(const SkotiqMenuDivider());
        continue;
      }
      entries.add(
        SkotiqMenuChoice(i, a.label!,
            icon: a.icon, enabled: a.onPressed != null),
      );
    }
    return SkotiqMenuButton<int>(
      icon: LucideIcons.moreHorizontal,
      tooltip: 'More actions',
      size: IconButtonSize.sm,
      onSelected: entries.isEmpty ? null : (i) => actions[i].onPressed?.call(),
      entries: entries,
    );
  }
}
