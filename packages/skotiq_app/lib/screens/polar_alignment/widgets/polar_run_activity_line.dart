import 'dart:async';

import 'package:flutter/material.dart';
import 'package:skotiq_core/bridge_events.dart' show PolarAlignActivity;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../polar_alignment_activity.dart';

/// One line saying what a live polar alignment run is doing now, with its
/// timer, and under it the adjustment frame and the age of its last solve.
///
/// The timer ticks here, from the times the run stated, so it keeps counting
/// between status events and survives the layout rebuilding the line.
///
/// While the operator turns the mount by hand the line offers [onRotationDone],
/// so the run measures the next point as soon as the mount is turned.
class PolarRunActivityLine extends StatefulWidget {
  final PolarAlignmentState state;
  final VoidCallback? onRotationDone;

  const PolarRunActivityLine({
    super.key,
    required this.state,
    this.onRotationDone,
  });

  @override
  State<PolarRunActivityLine> createState() => _PolarRunActivityLineState();
}

class _PolarRunActivityLineState extends State<PolarRunActivityLine> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final view = polarRunActivityView(widget.state, DateTime.now());
    final tone = view.failed ? colors.warning : colors.textPrimary;
    final detail = view.detail;
    final timer = view.timer;
    final onRotationDone = widget.onRotationDone;
    final turningByHand =
        widget.state.activity == PolarAlignActivity.rotatingByHand &&
            onRotationDone != null;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 14,
          height: 14,
          child: view.failed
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
                      view.label,
                      key: const Key('polar-activity-label'),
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
                      key: const Key('polar-activity-timer'),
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
                  key: const Key('polar-activity-detail'),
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
        if (turningByHand) ...[
          const SizedBox(width: SkotiqTokens.spaceSm),
          SkotiqButton(
            key: const Key('polar-rotation-done'),
            label: 'Turned',
            icon: SkotiqIcons.check,
            size: ButtonSize.small,
            onPressed: onRotationDone,
          ),
        ],
      ],
    );
  }
}
