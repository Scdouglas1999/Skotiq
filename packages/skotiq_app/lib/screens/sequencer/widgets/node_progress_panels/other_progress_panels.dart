part of '../node_progress_panels.dart';

class _SlewProgressPanel extends StatelessWidget {
  final SkotiqColors colors;
  final double progressPercent;

  /// The Center step's latest report; null for a slew.
  final InstructionProgressDetail_Center? centering;
  final bool isCentering;

  const _SlewProgressPanel({
    required this.colors,
    required this.progressPercent,
    required this.centering,
    required this.isCentering,
  });

  @override
  Widget build(BuildContext context) {
    final separation = centering?.lastSeparationArcsec;

    return _ProgressPanelContainer(
      colors: colors,
      accentColor: colors.warning,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isCentering ? LucideIcons.locateFixed : LucideIcons.navigation,
                size: 16,
                color: colors.warning,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isCentering ? 'Centering Target' : 'Slewing to Target',
                  style: SkotiqTypography.labelStrongSm
                      .copyWith(color: colors.textPrimary),
                ),
              ),
              if (separation != null && isCentering)
                Text(
                  '${separation.toStringAsFixed(1)}" remaining',
                  style: TextStyle(
                    fontSize: SkotiqTypography.fontSize10,
                    color: colors.textMuted,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _AnimatedProgressBar(
            colors: colors,
            progress: progressPercent / 100.0,
            color: colors.warning,
          ),
        ],
      ),
    );
  }
}

class _FilterProgressPanel extends StatelessWidget {
  final SkotiqColors colors;
  final double progressPercent;
  final String detail;

  const _FilterProgressPanel({
    required this.colors,
    required this.progressPercent,
    required this.detail,
  });

  @override
  Widget build(BuildContext context) {
    return _ProgressPanelContainer(
      colors: colors,
      accentColor: colors.accent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(SkotiqIcons.filter, size: 16, color: colors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  detail.isNotEmpty ? detail : 'Changing Filter',
                  style: SkotiqTypography.labelStrongSm
                      .copyWith(color: colors.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _AnimatedProgressBar(
            colors: colors,
            progress: progressPercent / 100.0,
            color: colors.accent,
          ),
        ],
      ),
    );
  }
}

class _DefaultProgressPanel extends StatelessWidget {
  final SkotiqColors colors;
  final double progressPercent;
  final String detail;

  const _DefaultProgressPanel({
    required this.colors,
    required this.progressPercent,
    required this.detail,
  });

  @override
  Widget build(BuildContext context) {
    final isError = detail.toLowerCase().startsWith('error');
    final accentColor = isError ? colors.error : colors.info;

    return _ProgressPanelContainer(
      colors: colors,
      accentColor: accentColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (detail.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  if (isError)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(
                        SkotiqIcons.error,
                        size: 14,
                        color: colors.error,
                      ),
                    ),
                  Expanded(
                    child: Text(
                      detail,
                      style: TextStyle(
                        fontSize: SkotiqTypography.fontSize11,
                        color: isError ? colors.error : colors.textPrimary,
                        fontWeight:
                            isError ? FontWeight.w600 : FontWeight.normal,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (!isError)
            _AnimatedProgressBar(
              colors: colors,
              progress: progressPercent / 100.0,
              color: accentColor,
            ),
        ],
      ),
    );
  }
}

/// A polar alignment step's activity line: the point or adjustment frame,
/// what the rig is doing and its timer.
class _PolarAlignmentProgressPanel extends StatefulWidget {
  final SkotiqColors colors;
  final InstructionProgressDetail_PolarAlignment report;
  final String text;

  const _PolarAlignmentProgressPanel({
    required this.colors,
    required this.report,
    required this.text,
  });

  @override
  State<_PolarAlignmentProgressPanel> createState() =>
      _PolarAlignmentProgressPanelState();
}

class _PolarAlignmentProgressPanelState
    extends State<_PolarAlignmentProgressPanel> {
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
    final view =
        polarStepActivityView(widget.report, widget.text, DateTime.now());
    return _ProgressPanelContainer(
      colors: widget.colors,
      accentColor: view.failed ? widget.colors.warning : widget.colors.info,
      child: ActivityLine(
        keyPrefix: 'polar-step',
        label: view.label,
        timer: view.timer,
        detail: view.detail,
        failed: view.failed,
      ),
    );
  }
}
