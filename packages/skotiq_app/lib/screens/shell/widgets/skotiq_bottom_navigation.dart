import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../localization/skotiq_localizations.dart';
import '../../../tours/tour_target.dart';
import '../shell_navigation.dart';

/// The narrow shell's navigation (04-shell §3.3).
///
/// Five slots, 64 px: Tonight, Imaging, Sequencer, Guiding, More. Four of them
/// route; the fifth opens a sheet holding everything without a slot.
///
/// It is the ONLY bottom chrome below the tablet breakpoint — the instrument
/// bar is not mounted there at all — so it does not share the edge with a
/// second bar the way the six-slot version did.
class SkotiqBottomNavigation extends StatelessWidget {
  final String currentRoute;
  final ValueChanged<AppRoute> onRouteSelected;

  /// Routes currently needing attention (Equipment disconnected, Weather
  /// unsafe). Lights a dot on the More slot and on the matching row inside the
  /// More sheet.
  final Set<AppRoute> badgedRoutes;

  /// Whether red-night theme is currently active, for the quick field toggle
  /// in the More sheet.
  final bool isRedNight;

  /// Toggles red-night mode directly from the More sheet when provided.
  final ValueChanged<bool>? onToggleRedNight;

  /// Opens the command palette from the More sheet when provided.
  final VoidCallback? onOpenCommandPalette;

  const SkotiqBottomNavigation({
    super.key,
    required this.currentRoute,
    required this.onRouteSelected,
    this.vertical = false,
    this.badgedRoutes = const {},
    this.isRedNight = false,
    this.onToggleRedNight,
    this.onOpenCommandPalette,
  });

  /// A rail down the left edge instead of a bar along the bottom: a phone
  /// held on its side has width to spare and height to save.
  final bool vertical;

  /// The rail's width when [vertical].
  static const double railWidth = 76;

  /// Quick field tools surfaced in the More sheet so operators do not have to
  /// hunt for them inside sub-panels at the telescope.
  static const List<AppRoute> _fieldTools = [
    AppRoute.polarAlignment,
    AppRoute.flatWizard,
  ];

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final l10n = context.l10n;
    final overflowIsCurrent = ShellNavigation.moreSheet
        .any((d) => ShellNavigation.hosts(d, currentRoute));
    final moreHasBadge =
        ShellNavigation.moreSheet.any(badgedRoutes.contains);

    final items = <Widget>[
      for (final dest in ShellNavigation.phoneBar)
        _BottomNavItem(
          key: TourTarget.forDestination(dest)?.key,
          icon: dest.icon!,
          label: (dest.shortLabel ?? dest.label!).of(l10n),
          isSelected: ShellNavigation.hosts(dest, currentRoute),
          hasBadge: badgedRoutes.contains(dest),
          colors: colors,
          onTap: () => onRouteSelected(dest),
        ),
      _BottomNavItem(
        key: TourTarget.navMore.key,
        icon: LucideIcons.menu,
        label: l10n.text('navMore'),
        isSelected: overflowIsCurrent,
        hasBadge: moreHasBadge,
        colors: colors,
        onTap: () => _showMoreSheet(context, l10n, colors),
      ),
    ];

    if (vertical) {
      return Container(
        width: railWidth,
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(right: BorderSide(color: colors.border, width: 1)),
        ),
        // Scrolls rather than overflows in a window shorter than five slots.
        child: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in items)
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: BottomNavMetrics.barHeight,
                    ),
                    child: item,
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border, width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: BottomNavMetrics.barHeight,
          ),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final item in items) Expanded(child: item)],
            ),
          ),
        ),
      ),
    );
  }

  void _showMoreSheet(
    BuildContext context,
    SkotiqLocalizations l10n,
    SkotiqColors colors,
  ) {
    final screenRoutes = ShellNavigation.moreSheet
        .where((d) => d.listedOnThisDevice && d != AppRoute.settings)
        .toList();
    final hasSettings = ShellNavigation.moreSheet.contains(AppRoute.settings);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.surface,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.85;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                SkotiqTokens.spaceLg,
                0,
                SkotiqTokens.spaceLg,
                SkotiqTokens.spaceLg,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const _MoreSectionHeading('SCREENS'),
                      for (final dest in screenRoutes)
                        _MoreSheetRow(
                          icon: dest.icon!,
                          label: dest.label!.of(l10n),
                          isCurrent: ShellNavigation.hosts(dest, currentRoute),
                          hasBadge: badgedRoutes.contains(dest),
                          colors: colors,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            onRouteSelected(dest);
                          },
                        ),
                      const SizedBox(height: SkotiqTokens.spaceMd),
                      const _MoreSectionHeading('FIELD TOOLS'),
                      for (final tool in _fieldTools)
                        _MoreSheetRow(
                          icon: tool.icon!,
                          label: tool.label!.of(l10n),
                          isCurrent: tool.contains(currentRoute),
                          hasBadge: false,
                          colors: colors,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            onRouteSelected(tool);
                          },
                        ),
                      const SizedBox(height: SkotiqTokens.spaceMd),
                      const _MoreSectionHeading('APP'),
                      if (onOpenCommandPalette != null)
                        _MoreSheetRow(
                          icon: LucideIcons.search,
                          label: 'Quick jump',
                          isCurrent: false,
                          hasBadge: false,
                          colors: colors,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            onOpenCommandPalette!();
                          },
                        ),
                      if (onToggleRedNight != null)
                        _MoreSheetSwitchRow(
                          icon: LucideIcons.moon,
                          label: 'Red night mode',
                          value: isRedNight,
                          colors: colors,
                          onChanged: (next) {
                            Navigator.of(sheetContext).pop();
                            onToggleRedNight!(next);
                          },
                        ),
                      if (hasSettings)
                        _MoreSheetRow(
                          icon: AppRoute.settings.icon!,
                          label: AppRoute.settings.label!.of(l10n),
                          isCurrent: ShellNavigation.hosts(
                            AppRoute.settings,
                            currentRoute,
                          ),
                          hasBadge: false,
                          colors: colors,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            onRouteSelected(AppRoute.settings);
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MoreSectionHeading extends StatelessWidget {
  final String text;
  const _MoreSectionHeading(this.text);

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SkotiqTokens.spaceSm,
        SkotiqTokens.spaceXs,
        SkotiqTokens.spaceSm,
        SkotiqTokens.spaceXs,
      ),
      child: Text(
        text,
        style: SkotiqTypography.eyebrow.copyWith(color: colors.textMuted),
      ),
    );
  }
}

class _MoreSheetRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isCurrent;
  final bool hasBadge;
  final SkotiqColors colors;
  final VoidCallback onTap;

  const _MoreSheetRow({
    required this.icon,
    required this.label,
    required this.isCurrent,
    required this.hasBadge,
    required this.colors,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: isCurrent,
      label: label,
      child: Material(
        color: isCurrent
            ? colors.primary.withValues(alpha: SkotiqTokens.opacityAccentTint)
            : Colors.transparent,
        borderRadius: SkotiqTokens.borderRadiusMd,
        child: InkWell(
          onTap: onTap,
          borderRadius: SkotiqTokens.borderRadiusMd,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: SkotiqTokens.minTouchTarget,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SkotiqTokens.spaceSm,
                vertical: SkotiqTokens.spaceSm,
              ),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: SkotiqTokens.iconRail,
                    color: isCurrent ? colors.primary : colors.textSecondary,
                  ),
                  const SizedBox(width: SkotiqTokens.spaceMd),
                  Expanded(
                    child: Text(
                      label,
                      style: SkotiqTypography.body.copyWith(
                        color: isCurrent ? colors.primary : colors.textPrimary,
                        fontWeight:
                            isCurrent ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (hasBadge)
                    Padding(
                      padding: const EdgeInsets.only(right: SkotiqTokens.spaceSm),
                      child: StatusDot(color: colors.warning),
                    ),
                  Icon(
                    LucideIcons.chevronRight,
                    size: SkotiqTokens.iconSm,
                    color: colors.textMuted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoreSheetSwitchRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool value;
  final SkotiqColors colors;
  final ValueChanged<bool> onChanged;

  const _MoreSheetSwitchRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.colors,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: SkotiqTokens.borderRadiusMd,
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: SkotiqTokens.borderRadiusMd,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: SkotiqTokens.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SkotiqTokens.spaceSm,
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: SkotiqTokens.iconRail,
                  color: value ? colors.primary : colors.textSecondary,
                ),
                const SizedBox(width: SkotiqTokens.spaceMd),
                Expanded(
                  child: Text(
                    label,
                    style: SkotiqTypography.body.copyWith(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Semantics(
                  label: label,
                  child: SkotiqSwitch(
                    value: value,
                    onChanged: onChanged,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One slot: a 48 x 28 pill behind a 21 px glyph, with an 11 px label under it.
///
/// The pill is what carries selection, not a color change on the glyph alone:
/// at arm's length in the dark a tinted icon and an untinted one are the same
/// icon, and the filled shape is legible from further away than the color is.
class _BottomNavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isSelected;
  final bool hasBadge;
  final VoidCallback onTap;
  final SkotiqColors colors;

  const _BottomNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.isSelected,
    this.hasBadge = false,
    required this.onTap,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    // Same annotation the rail's NavItem carries, because the bar is the
    // rail's phone-width replacement and has to answer the same three
    // questions. A bare InkWell contributes a tap action and nothing else: no
    // role, no `selected` on the one the operator is standing in, and no
    // `enabled`, which reads to assistive tech as a disabled control. `enabled`
    // is published only when the field is given, so it is given.
    return Semantics(
      enabled: true,
      button: true,
      selected: isSelected,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              vertical: SkotiqTokens.spaceXs,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedContainer(
                      duration: BottomNavMetrics.itemSelectionAnimationDuration,
                      curve: SkotiqTokens.curveStandard,
                      width: BottomNavMetrics.itemPillWidth,
                      height: BottomNavMetrics.itemPillHeight,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? colors.primary.withValues(
                                alpha: SkotiqTokens.opacityAccentTint,
                              )
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          BottomNavMetrics.itemBorderRadius,
                        ),
                      ),
                      child: Icon(
                        icon,
                        size: BottomNavMetrics.itemIconSize,
                        color: isSelected ? colors.primary : colors.textSecondary,
                      ),
                    ),
                    if (hasBadge)
                      Positioned(
                        top: 2,
                        right: 8,
                        child: StatusDot(color: colors.warning),
                      ),
                  ],
                ),
              const SizedBox(height: BottomNavMetrics.itemIconLabelGap),
              // FittedBox: a label a shade too wide for its slot ("Sequence",
              // Spanish "Secuencia") scales down a few percent instead of
              // ellipsizing — an ellipsis in a five-slot bar reads as broken,
              // a 5% smaller glyph is invisible.
              // The Semantics above already carries this word. Left to speak
              // for itself the Text merges into that node and a screen reader
              // says "More More"; excluded HERE rather than with
              // `excludeSemantics` on the wrapper, which would also drop the
              // InkWell's tap action and leave the slot visible but
              // unactivatable.
                ExcludeSemantics(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      style: _labelStyle.copyWith(
                        color:
                            isSelected ? colors.primary : colors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 11 px / 500 (04 §3.3). `captionSm` is 12; the bar's five labels need the
  /// extra pixel back.
  // TODO(observatory): promote to SkotiqTypography.navLabel.
  static const TextStyle _labelStyle = TextStyle(
    fontFamily: SkotiqTypography.fontFamily,
    fontSize: BottomNavMetrics.itemLabelFontSize,
    fontWeight: FontWeight.w500,
    height: 1.2,
    letterSpacing: 0.2,
  );
}
