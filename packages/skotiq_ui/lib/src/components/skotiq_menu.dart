import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:skotiq_design/skotiq_design.dart';
import '../theme/skotiq_icons.dart';
import '../utils/menu_position.dart';
import '../utils/touch_target.dart';
import 'skotiq_icon_button.dart';

/// One row of a menu opened by [showSkotiqMenu], [showSkotiqMenuAt],
/// [SkotiqMenuButton] or `SkotiqMenuChip`.
sealed class SkotiqMenuEntry<T> {
  const SkotiqMenuEntry();
}

/// A row the operator can pick.
final class SkotiqMenuChoice<T> extends SkotiqMenuEntry<T> {
  const SkotiqMenuChoice(
    this.value,
    this.label, {
    this.checked = false,
    this.destructive = false,
    this.enabled = true,
    this.icon,
    this.subtitle,
    this.tooltip,
  });

  final T value;
  final String label;

  /// False shows the row muted and takes no pick; [subtitle] or [tooltip]
  /// says why.
  final bool enabled;

  final IconData? icon;

  /// A second, muted line under [label].
  final String? subtitle;

  /// Shown when the pointer rests on the row: why a row is disabled, when
  /// the reason is too long or too repetitive for a [subtitle].
  final String? tooltip;

  /// Carries a check: the value the control is on now, or one of several
  /// picked.
  final bool checked;

  /// Painted in the error color: the row deletes something.
  final bool destructive;
}

/// A hairline between two runs of rows.
final class SkotiqMenuDivider<T> extends SkotiqMenuEntry<T> {
  const SkotiqMenuDivider();
}

/// The widest a menu grows before its rows ellipsize.
const double _menuMaxWidth = 320;

/// The height of one menu row: [SkotiqTokens.menuRowHeight] on a pointer
/// platform, the touch minimum on a touch one.
double skotiqMenuRowHeight(BuildContext context) =>
    SkotiqTouchTarget.isTouch(context)
    ? SkotiqTokens.minTouchTarget
    : SkotiqTokens.menuRowHeight;

/// Opens [entries] below the control that owns [anchor] and returns the
/// value picked, as a record so a null value and a dismissed menu stay apart.
///
/// Pass the control's own context (a [Builder] around it), not an
/// ancestor's: the menu is placed against the box [anchor] belongs to.
Future<(T,)?> showSkotiqMenu<T>(
  BuildContext anchor,
  List<SkotiqMenuEntry<T>> entries,
) => _show(anchor, menuPositionBelowWidget(anchor), entries);

/// Opens [entries] at [globalPosition], a pointer position such as a
/// right-click's or a long-press's `details.globalPosition`, and returns the
/// value picked the way [showSkotiqMenu] does.
Future<(T,)?> showSkotiqMenuAt<T>(
  BuildContext context,
  Offset globalPosition,
  List<SkotiqMenuEntry<T>> entries,
) => _show(context, menuPositionFromPoint(context, globalPosition), entries);

/// Opens [entries] against [globalAnchor], a rect in global coordinates: part
/// of a control (a thumbnail's corner) or a menu-wide box ending at a
/// control's trailing edge, so the menu lines up with that edge. Returns the
/// value picked the way [showSkotiqMenu] does.
Future<(T,)?> showSkotiqMenuAtRect<T>(
  BuildContext context,
  Rect globalAnchor,
  List<SkotiqMenuEntry<T>> entries,
) => _show(context, menuPositionFromRect(context, globalAnchor), entries);

Future<(T,)?> _show<T>(
  BuildContext context,
  RelativeRect position,
  List<SkotiqMenuEntry<T>> entries,
) {
  final colors = context.skotiqColors;
  final rowHeight = skotiqMenuRowHeight(context);
  return showMenu<(T,)>(
    context: context,
    position: position,
    constraints: const BoxConstraints(
      minWidth: 2 * kMinInteractiveDimension,
      maxWidth: _menuMaxWidth,
    ),
    items: <PopupMenuEntry<(T,)>>[
      for (final entry in entries)
        switch (entry) {
          SkotiqMenuDivider<T>() => const PopupMenuDivider(
            height: SkotiqTokens.spaceSm,
          ),
          SkotiqMenuChoice<T>() => PopupMenuItem<(T,)>(
            value: (entry.value,),
            enabled: entry.enabled,
            height: rowHeight,
            child: _MenuRow(entry: entry, colors: colors),
          ),
        },
    ],
  );
}

class _MenuRow<T> extends StatelessWidget {
  const _MenuRow({required this.entry, required this.colors});

  final SkotiqMenuChoice<T> entry;
  final SkotiqColors colors;

  @override
  Widget build(BuildContext context) {
    final ink = !entry.enabled
        ? colors.textMuted
        : entry.destructive
        ? colors.error
        : colors.textPrimary;
    final subtitle = entry.subtitle;
    final row = Row(
      children: <Widget>[
        if (entry.icon != null) ...<Widget>[
          Icon(entry.icon, size: SkotiqTokens.iconSm, color: ink),
          const SizedBox(width: SkotiqTokens.spaceSm),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                entry.label,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
                style: SkotiqTypography.body.copyWith(color: ink),
              ),
              if (subtitle != null)
                Text(
                  subtitle,
                  overflow: TextOverflow.ellipsis,
                  style: SkotiqTypography.caption.copyWith(
                    color: colors.textMuted,
                  ),
                ),
            ],
          ),
        ),
        if (entry.checked)
          Icon(
            LucideIcons.check,
            size: SkotiqTokens.iconSm,
            color: colors.primary,
          ),
      ],
    );
    // Two lines get breathing room above and below, so stacked rows with
    // subtitles read as separate rows.
    final body = subtitle == null
        ? row
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceXs),
            child: row,
          );
    final tooltip = entry.tooltip;
    if (tooltip == null) return body;
    // A finger cannot raise a tooltip, so a disabled row says why in its name.
    return Tooltip(
      message: tooltip,
      child: entry.enabled
          ? body
          : Semantics(
              label: '${entry.label}: $tooltip',
              excludeSemantics: true,
              child: body,
            ),
    );
  }
}

/// The icon button at the end of a row, card or header that opens a menu of
/// [entries] below itself: "more" by default.
class SkotiqMenuButton<T> extends StatelessWidget {
  const SkotiqMenuButton({
    super.key,
    required this.tooltip,
    required this.entries,
    required this.onSelected,
    this.icon = SkotiqIcons.more,
    this.size = IconButtonSize.md,
    this.color,
  });

  /// Names what the actions act on: "More actions for M31 LRGB".
  final String tooltip;
  final List<SkotiqMenuEntry<T>> entries;

  /// Called with the picked value. Null disables the button.
  final ValueChanged<T>? onSelected;
  final IconData icon;
  final IconButtonSize size;

  /// The glyph's resting color; see [SkotiqIconButton.color].
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final select = onSelected;
    return Builder(
      builder: (anchor) => SkotiqIconButton(
        icon: icon,
        tooltip: tooltip,
        size: size,
        color: color,
        onPressed: select == null
            ? null
            : () async {
                final picked = await showSkotiqMenu<T>(anchor, entries);
                if (picked != null) select(picked.$1);
              },
      ),
    );
  }
}
