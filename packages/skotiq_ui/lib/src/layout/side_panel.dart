import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../components/skotiq_icon_button.dart';
import '../components/skotiq_tooltip.dart';
import 'package:skotiq_design/skotiq_design.dart';
import '../theme/skotiq_control_styles.dart';
import '../tokens/shell_chrome_metrics.dart';
import '../utils/touch_target.dart';

/// One section of a [SidePanel]'s icon strip.
@immutable
class SidePanelSection {
  const SidePanelSection({
    required this.icon,
    required this.tooltip,
    this.label,
    this.buttonKey,
  });

  /// The strip glyph. Lucide only.
  final IconData icon;

  /// What the section is, in sentence case. Shown on hover and used as the
  /// strip button's accessible name.
  final String tooltip;

  /// The short name printed under the glyph. When every section of a strip
  /// has one, the strip is drawn wider ([SidePanel.labeledStripWidth]) and
  /// names each glyph.
  final String? label;

  /// Optional key for the section's strip button (e.g. a tour target).
  final Key? buttonKey;
}

/// The right column: 320px by default, with an optional 44px vertical icon
/// strip on its OUTER edge.
///
/// With [sections] the strip carries one `SkotiqIconButton(size: strip)`
/// per section and the content area is `width − stripWidth`. When every
/// section has a [SidePanelSection.label] the strip is
/// [labeledStripWidth] wide, each button names its section, and the panel
/// grows by the difference so the content keeps its width. Without them
/// (Sequencer properties 300, Guiding 300, Plan detail 380, Equipment 320)
/// there is no strip and the content takes the full width.
///
/// Content padding is 16, sections are 16 apart, and each starts with a
/// `SectionTitle`.
class SidePanel extends StatelessWidget {
  const SidePanel({
    super.key,
    required this.child,
    this.width,
    this.sections,
    this.selectedSection = 0,
    this.onSectionSelected,
    this.collapsed = false,
  });

  /// The panel's content — normally a `Column` of sections.
  final Widget child;

  /// Total width INCLUDING the strip; by default [defaultWidth], plus what a
  /// labeled strip adds.
  final double? width;

  /// When given, the strip is drawn and one button per entry appears on it.
  final List<SidePanelSection>? sections;

  final int selectedSection;

  /// Called with the tapped section's index.
  final ValueChanged<int>? onSectionSelected;

  /// Animates the panel closed. The width goes to zero over
  /// [SkotiqTokens.durationSmooth]; the caller keeps the toggle (the page
  /// header's `panel-right` button).
  final bool collapsed;

  /// The default side-panel width (03 §3.4 `sidePanelWidth`).
  static const double defaultWidth = ShellChromeMetrics.sidePanelWidth;

  /// The icon strip's width (03 §3.4 `sidePanelStripWidth`).
  static const double stripWidth = ShellChromeMetrics.sidePanelStripWidth;

  /// The strip's width when its buttons carry labels.
  static const double labeledStripWidth =
      ShellChromeMetrics.sidePanelLabeledStripWidth;

  static const EdgeInsets contentPadding = SkotiqTokens.paddingLg;

  static const double sectionGap = SkotiqTokens.spaceLg;

  /// Vertical padding at the top and bottom of the strip.
  static const double stripPadding = SkotiqTokens.spaceSm;

  static const double stripGap = 2;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final strip = sections ?? const <SidePanelSection>[];
    final hasStrip = strip.isNotEmpty;
    final labeled = hasStrip && strip.every((s) => s.label != null);
    final iconStripWidth = SkotiqTouchTarget.isTouch(context)
        ? math.max(stripWidth, SkotiqTokens.minTouchTarget + 1)
        : stripWidth;
    final barWidth = labeled ? labeledStripWidth : iconStripWidth;
    final width =
        this.width ??
        defaultWidth + (hasStrip ? barWidth - stripWidth : 0);

    final content = Padding(
      padding: contentPadding,
      // The panel's own width is fixed, so the content is clipped rather than
      // allowed to push it wider mid-animation.
      child: child,
    );

    final body = Row(
      children: <Widget>[
        Expanded(child: content),
        if (hasStrip) ...<Widget>[
          Container(width: 1, color: colors.border),
          SizedBox(
            width: barWidth - 1,
            child: Column(
              // The strip is as tall as its buttons, so a panel laid out in a
              // context with no height of its own does not throw.
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                const SizedBox(height: stripPadding),
                for (var i = 0; i < strip.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(height: stripGap),
                  if (labeled)
                    _LabeledStripButton(
                      key: strip[i].buttonKey,
                      section: strip[i],
                      selected: i == selectedSection,
                      onPressed: onSectionSelected == null
                          ? null
                          : () => onSectionSelected!(i),
                    )
                  else
                    SkotiqIconButton(
                      key: strip[i].buttonKey,
                      icon: strip[i].icon,
                      tooltip: strip[i].tooltip,
                      size: IconButtonSize.strip,
                      selected: i == selectedSection,
                      onPressed: onSectionSelected == null
                          ? null
                          : () => onSectionSelected!(i),
                    ),
                ],
              ],
            ),
          ),
        ],
      ],
    );

    return AnimatedContainer(
      duration: SkotiqTokens.durationSmooth,
      curve: SkotiqTokens.curveStandard,
      width: collapsed ? 0 : width,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(left: BorderSide(color: colors.border)),
      ),
      // A collapsing panel is narrower than its content for the whole 220ms;
      // clipping is what keeps the content from painting over the page while
      // it closes.
      clipBehavior: Clip.hardEdge,
      child: OverflowBox(
        alignment: Alignment.centerLeft,
        minWidth: width,
        maxWidth: width,
        child: body,
      ),
    );
  }
}

/// A strip button that names its section under the glyph, painted in the
/// same states as `SkotiqIconButton(size: strip)`.
class _LabeledStripButton extends StatefulWidget {
  const _LabeledStripButton({
    super.key,
    required this.section,
    required this.selected,
    required this.onPressed,
  });

  final SidePanelSection section;
  final bool selected;
  final VoidCallback? onPressed;

  static const double width = SidePanel.labeledStripWidth - 8;
  static const double height = 44;

  @override
  State<_LabeledStripButton> createState() => _LabeledStripButtonState();
}

class _LabeledStripButtonState extends State<_LabeledStripButton> {
  bool _hovered = false;
  bool _focused = false;

  void _setHovered(bool value) {
    if (!mounted || _hovered == value) return;
    setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final disabled = widget.onPressed == null;
    final states = <WidgetState>{
      if (disabled) WidgetState.disabled,
      if (_hovered) WidgetState.hovered,
      if (widget.selected) WidgetState.selected,
    };
    final foreground = SkotiqControlStyles.iconForeground(colors, states);
    final section = widget.section;

    final buttonHeight = math.max(
      _LabeledStripButton.height,
      SkotiqTouchTarget.minExtent(context),
    );
    final face = AnimatedContainer(
      duration: SkotiqTokens.durationFast,
      curve: SkotiqTokens.curveStandard,
      width: _LabeledStripButton.width,
      height: buttonHeight,
      decoration: BoxDecoration(
        color: SkotiqControlStyles.iconFill(colors, states),
        borderRadius: SkotiqTokens.borderRadiusSm,
        border: Border.all(
          color: _focused && !disabled ? colors.primary : Colors.transparent,
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Icon(
            section.icon,
            size: SkotiqTokens.iconGlyphStrip,
            color: foreground,
          ),
          const SizedBox(height: 2),
          Text(
            section.label!,
            maxLines: 1,
            overflow: TextOverflow.clip,
            softWrap: false,
            style: SkotiqTypography.captionSm.copyWith(
              fontSize: SkotiqTypography.fontSize10,
              height: 1.2,
              color: foreground,
              fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );

    return Semantics(
      container: true,
      button: true,
      selected: widget.selected,
      enabled: !disabled,
      label: section.tooltip,
      child: TooltipVisibility(
        visible: false,
        child: Tooltip(
          message: section.tooltip,
          excludeFromSemantics: true,
          child: SkotiqTooltip(
            message: section.tooltip,
            position: SkotiqTooltipPosition.left,
            child: MouseRegion(
              onEnter: (_) => _setHovered(true),
              onExit: (_) => _setHovered(false),
              cursor: disabled
                  ? SystemMouseCursors.basic
                  : SystemMouseCursors.click,
              child: FocusableActionDetector(
                enabled: !disabled,
                onShowFocusHighlight: (value) {
                  if (!mounted || _focused == value) return;
                  setState(() => _focused = value);
                },
                actions: <Type, Action<Intent>>{
                  ActivateIntent: CallbackAction<ActivateIntent>(
                    onInvoke: (_) {
                      widget.onPressed?.call();
                      return null;
                    },
                  ),
                },
                child: GestureDetector(
                  onTap: disabled ? null : widget.onPressed,
                  child: ExcludeSemantics(child: face),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
