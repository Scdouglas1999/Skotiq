import 'dart:async';

import 'package:flutter/material.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// "7 s", "1 min 05 s".
String formatActivityDuration(Duration d) {
  final seconds = d.isNegative ? 0 : d.inSeconds;
  if (seconds < 60) return '$seconds s';
  final rest = (seconds % 60).toString().padLeft(2, '0');
  return '${seconds ~/ 60} min $rest s';
}

/// One line saying what a long operation is doing now: a spinner (a warning
/// icon when [failed]), the stage, its [timer], and an optional [detail] line
/// under it. Every long operation (polar alignment, autofocus, centering,
/// flats, framing solves) shows its stage this way.
class ActivityLine extends StatelessWidget {
  const ActivityLine({
    super.key,
    required this.label,
    this.timer,
    this.detail,
    this.failed = false,
    this.trailing,
    this.keyPrefix = 'activity',
  });

  final String label;
  final String? timer;
  final String? detail;
  final bool failed;
  final Widget? trailing;

  /// Prefix of the `-label`, `-timer` and `-detail` keys.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final tone = failed ? colors.warning : colors.textPrimary;
    final timer = this.timer;
    final detail = this.detail;
    final trailing = this.trailing;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 14,
          height: 14,
          child: failed
              ? Icon(SkotiqIcons.warning, size: 14, color: colors.warning)
              : SkotiqSpinner(size: 14, color: colors.primary),
        ),
        const SizedBox(width: SkotiqTokens.spaceSm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      label,
                      key: Key('$keyPrefix-label'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SkotiqTypography.bodySm.copyWith(
                        color: tone,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (timer != null) ...[
                    const SizedBox(width: SkotiqTokens.spaceSm),
                    Text(
                      timer,
                      key: Key('$keyPrefix-timer'),
                      style: TextStyle(
                        fontSize: SkotiqTypography.fontSize12,
                        fontFamily: SkotiqTypography.fontFamilyMono,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
              if (detail != null)
                Text(
                  detail,
                  key: Key('$keyPrefix-detail'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: SkotiqTypography.fontSize11,
                    color: colors.textMuted,
                  ),
                ),
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: SkotiqTokens.spaceSm),
          trailing,
        ],
      ],
    );
  }
}

/// An [ActivityLine] whose timer counts from when [stage] began: the time
/// this widget first saw the current [stage] value. For operations whose
/// state names the stage but not when it started.
class StageTimerLine extends StatefulWidget {
  const StageTimerLine({
    super.key,
    required this.label,
    Object? stage,
    this.detail,
    this.failed = false,
    this.keyPrefix = 'activity',
    this.now = DateTime.now,
  }) : stage = stage ?? label;

  final String label;

  /// Identity of the stage; a new value restarts the timer. Defaults to
  /// [label].
  final Object stage;
  final String? detail;
  final bool failed;
  final String keyPrefix;
  final DateTime Function() now;

  @override
  State<StageTimerLine> createState() => _StageTimerLineState();
}

class _StageTimerLineState extends State<StageTimerLine> {
  late DateTime _since = widget.now();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant StageTimerLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.stage != oldWidget.stage) _since = widget.now();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ActivityLine(
        label: widget.label,
        timer: formatActivityDuration(widget.now().difference(_since)),
        detail: widget.detail,
        failed: widget.failed,
        keyPrefix: widget.keyPrefix,
      );
}
