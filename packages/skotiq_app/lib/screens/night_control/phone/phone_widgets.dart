// The pieces the phone's Tonight board is built from: a titled section, a
// card, a tile, a link, a folded row and a target's altitude curve.
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// A section of the board: its title, an optional note or link at the
/// right, and its content.
class PhoneSection extends StatelessWidget {
  const PhoneSection({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
  });

  final String title;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                flex: 3,
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: SkotiqTypography.sectionTitle.copyWith(
                      fontSize: 17,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ),
              if (trailing case final trailing?) ...<Widget>[
                const SizedBox(width: SkotiqTokens.spaceSm),
                Flexible(
                  flex: 2,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: trailing,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          child,
        ],
      ),
    );
  }
}

/// A note at a section title's right ("dark in 2 h 14 m", "2 to check").
class PhoneNote extends StatelessWidget {
  const PhoneNote(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: SkotiqTypography.bodySm.copyWith(
          color: color ?? context.skotiqColors.textSecondary,
        ),
        textAlign: TextAlign.end,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
}

/// The board's card: a raised surface with the large radius.
class PhoneCard extends StatelessWidget {
  const PhoneCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(SkotiqTokens.spaceLg),
    this.onTap,
    this.semanticLabel,
  });

  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;

  /// Read for the whole card when it is one button.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final radius = BorderRadius.circular(SkotiqTokens.radiusXl);
    Widget card = Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? Padding(padding: padding, child: child)
          : InkWell(
              onTap: onTap,
              child: Padding(padding: padding, child: child),
            ),
    );
    if (onTap != null && semanticLabel != null) {
      card = Semantics(
        button: true,
        label: semanticLabel,
        excludeSemantics: true,
        onTap: onTap,
        child: card,
      );
    }
    return card;
  }
}

/// A text button in the link color, with the touch target's height.
class PhoneLink extends StatelessWidget {
  const PhoneLink({
    super.key,
    required this.label,
    required this.onPressed,
    this.semanticLabel,
  });

  final String label;
  final VoidCallback onPressed;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    return Semantics(
      button: true,
      label: semanticLabel ?? label,
      excludeSemantics: true,
      onTap: onPressed,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusSm),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: SkotiqTouchTarget.minExtent(context),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: 1,
              child: Text(
                label,
                style: SkotiqTypography.bodySm.copyWith(color: colors.accent),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A row that opens more: a dot, a title, a line under it and a chevron.
class PhoneMoreRow extends StatelessWidget {
  const PhoneMoreRow({
    super.key,
    required this.title,
    required this.onTap,
    this.detail,
    this.dot,
    this.icon,
    this.expanded,
  });

  final String title;
  final String? detail;
  final Color? dot;
  final IconData? icon;
  final VoidCallback onTap;

  /// Set when the row folds content open in place rather than opening a
  /// sheet or a screen.
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    return Semantics(
      button: true,
      expanded: expanded,
      label: <String>[title, if (detail != null) detail!].join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: PhoneCard(
        padding: const EdgeInsets.symmetric(
          horizontal: SkotiqTokens.spaceLg,
          vertical: SkotiqTokens.spaceMd,
        ),
        onTap: onTap,
        child: Row(
          children: <Widget>[
            if (dot != null) ...<Widget>[
              PhoneDot(color: dot!),
              const SizedBox(width: SkotiqTokens.spaceMd),
            ] else if (icon != null) ...<Widget>[
              Icon(icon, size: 18, color: colors.textSecondary),
              const SizedBox(width: SkotiqTokens.spaceMd),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: SkotiqTypography.body.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                  if (detail case final detail?)
                    Text(
                      detail,
                      style: SkotiqTypography.bodySm.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: SkotiqTokens.spaceSm),
            Icon(
              expanded == null
                  ? LucideIcons.chevronRight
                  : expanded!
                      ? LucideIcons.chevronUp
                      : LucideIcons.chevronDown,
              size: 18,
              color: colors.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}

/// A status dot.
class PhoneDot extends StatelessWidget {
  const PhoneDot({super.key, required this.color, this.size = 8});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
}

/// Lays [children] out [columns] to a row, each row as tall as its tallest
/// child.
class PhoneGrid extends StatelessWidget {
  const PhoneGrid({
    super.key,
    required this.columns,
    required this.children,
    this.gap = SkotiqTokens.spaceSm,
  });

  final int columns;
  final double gap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i += columns) {
      final cells = <Widget>[];
      for (var c = 0; c < columns; c++) {
        if (c > 0) cells.add(SizedBox(width: gap));
        final index = i + c;
        cells.add(
          Expanded(
            child: index < children.length
                ? children[index]
                : const SizedBox.shrink(),
          ),
        );
      }
      if (rows.isNotEmpty) rows.add(SizedBox(height: gap));
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: cells,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }
}

/// A target's altitude across the night as a small curve over the horizon
/// line, in the accent color.
class PhoneAltitudeCurve extends StatelessWidget {
  const PhoneAltitudeCurve({
    super.key,
    required this.altitudes,
    this.width = 64,
    this.height = 28,
  });

  /// Degrees, evenly spaced from sunset to sunrise.
  final List<double> altitudes;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size(width, height),
        painter: _CurvePainter(
          altitudes: altitudes,
          line: colors.accent,
          ground: colors.borderHighlight,
        ),
      ),
    );
  }
}

class _CurvePainter extends CustomPainter {
  const _CurvePainter({
    required this.altitudes,
    required this.line,
    required this.ground,
  });

  final List<double> altitudes;
  final Color line;
  final Color ground;

  @override
  void paint(Canvas canvas, Size size) {
    final horizon = size.height - 1;
    canvas.drawLine(
      Offset(0, horizon),
      Offset(size.width, horizon),
      Paint()
        ..color = ground
        ..strokeWidth = 1,
    );
    if (altitudes.length < 2) return;
    final path = Path();
    var drawing = false;
    for (var i = 0; i < altitudes.length; i++) {
      final x = size.width * i / (altitudes.length - 1);
      final alt = altitudes[i];
      if (alt < 0) {
        drawing = false;
        continue;
      }
      final y = horizon - (alt / 90).clamp(0.0, 1.0) * (horizon - 2);
      if (drawing) {
        path.lineTo(x, y);
      } else {
        path.moveTo(x, y);
        drawing = true;
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_CurvePainter old) =>
      old.line != line || old.ground != ground || old.altitudes != altitudes;
}
