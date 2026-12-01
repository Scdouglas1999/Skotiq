part of '../transient_alerts_panel.dart';

class _UnacknowledgedBadge extends ConsumerWidget {
  final SkotiqColors colors;

  const _UnacknowledgedBadge({required this.colors});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(unacknowledgedAlertCountProvider);
    if (count == 0) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: colors.warning,
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: SkotiqTypography.fontSize10,
          fontWeight: FontWeight.w700,
          color: colors.background,
        ),
      ),
    );
  }
}

class _TransientAlertTile extends ConsumerStatefulWidget {
  final TransientAlert alert;
  final TransientAlertState? alertState;

  const _TransientAlertTile({
    super.key,
    required this.alert,
    this.alertState,
  });

  @override
  ConsumerState<_TransientAlertTile> createState() =>
      _TransientAlertTileState();
}

class _TransientAlertTileState extends ConsumerState<_TransientAlertTile> {
  bool _queueing = false;

  Future<void> _queue() async {
    if (_queueing) return;
    setState(() => _queueing = true);
    try {
      await queueTransientForTonight(ref, widget.alert);
    } finally {
      if (mounted) setState(() => _queueing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final alert = widget.alert;
    final effectiveState = widget.alertState ?? TransientAlertState.newAlert;
    final isNew = effectiveState == TransientAlertState.newAlert;
    final isDismissed = effectiveState == TransientAlertState.dismissed;
    final isQueued = effectiveState == TransientAlertState.queued;
    final isObserved = effectiveState == TransientAlertState.observed;

    return Opacity(
      opacity: isDismissed ? 0.5 : 1.0,
      child: Semantics(
          button: true,
          enabled: isNew,
          child: InkWell(
            onTap: isNew
                ? () => _runAlertStateAction(
                      context,
                      () => ref
                          .read(transientAlertStatesProvider.notifier)
                          .acknowledge(alert.id),
                    )
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: _TypeBadge(type: alert.type),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                alert.name,
                                style: TextStyle(
                                  fontSize: SkotiqTypography.fontSize13,
                                  fontWeight:
                                      isNew ? FontWeight.w700 : FontWeight.w500,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                            if (isNew)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: colors.primary.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(
                                      SkotiqTokens.radiusXs),
                                ),
                                child: Text(
                                  'NEW',
                                  style: TextStyle(
                                    fontSize: SkotiqTypography.fontSize9,
                                    fontWeight: FontWeight.w700,
                                    color: colors.primary,
                                  ),
                                ),
                              ),
                            if (isQueued)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: colors.success.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(
                                      SkotiqTokens.radiusXs),
                                ),
                                child: Text(
                                  'QUEUED',
                                  style: TextStyle(
                                    fontSize: SkotiqTypography.fontSize9,
                                    fontWeight: FontWeight.w700,
                                    color: colors.success,
                                  ),
                                ),
                              ),
                            if (isObserved)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: colors.info.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(
                                      SkotiqTokens.radiusXs),
                                ),
                                child: Text(
                                  'OBSERVED',
                                  style: TextStyle(
                                    fontSize: SkotiqTypography.fontSize9,
                                    fontWeight: FontWeight.w700,
                                    color: colors.info,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            Text(
                              TransientTypeStyle.label(alert.type),
                              style: TextStyle(
                                  fontSize: SkotiqTypography.fontSize11,
                                  color: colors.textMuted),
                            ),
                            if (alert.magnitude != null)
                              Text(
                                'mag ${alert.magnitude!.toStringAsFixed(1)}',
                                style: TextStyle(
                                  fontSize: SkotiqTypography.fontSize11,
                                  color: colors.textSecondary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            Text(
                              'RA ${CoordinateFormat.raCompact(alert.raHours)} Dec ${CoordinateFormat.decCompact(alert.decDegrees)}',
                              style: TextStyle(
                                  fontSize: SkotiqTypography.fontSize11,
                                  color: colors.textMuted),
                            ),
                            Text(
                              ClockFormat.monthDay(
                                  alert.discoveryTime.toLocal()),
                              style: TextStyle(
                                  fontSize: SkotiqTypography.fontSize11,
                                  color: colors.textMuted),
                            ),
                          ],
                        ),
                        if (alert.classification != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            alert.classification!,
                            style: TextStyle(
                              fontSize: SkotiqTypography.fontSize10,
                              color: colors.textMuted,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (!isDismissed && !isQueued && !isObserved) ...[
                    const SizedBox(width: 8),
                    Column(
                      children: [
                        SizedBox(
                          width: 28,
                          height: 28,
                          child: SkotiqIconButton(
                            icon: LucideIcons.plus,
                            tooltip: 'Queue for tonight',
                            size: IconButtonSize.sm,
                            color: colors.success,
                            onPressed: _queueing ? null : _queue,
                          ),
                        ),
                        SizedBox(
                          width: 28,
                          height: 28,
                          child: SkotiqIconButton(
                            icon: LucideIcons.x,
                            tooltip: 'Dismiss',
                            size: IconButtonSize.sm,
                            onPressed: () => _runAlertStateAction(
                              context,
                              () => ref
                                  .read(transientAlertStatesProvider.notifier)
                                  .dismiss(alert.id),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          )),
    );
  }
}

class _TypeBadge extends StatelessWidget {
  final TransientType type;

  const _TypeBadge({required this.type});

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final color = TransientTypeStyle.color(type, colors);

    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusMd),
      ),
      child: Icon(TransientTypeStyle.icon(type), size: 14, color: color),
    );
  }
}
