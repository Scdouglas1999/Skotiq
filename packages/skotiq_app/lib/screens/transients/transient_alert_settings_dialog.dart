import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../utils/snackbar_helper.dart';
import '../../utils/transient_type_style.dart';

/// Opens the [TransientAlertSettingsDialog].
void showTransientSettingsDialog(BuildContext context, WidgetRef ref) {
  showDialog(
    context: context,
    builder: (context) => const TransientAlertSettingsDialog(),
  );
}

/// The one editor of the transient alert settings: sources, types, the
/// magnitude threshold, notifications and auto-queue. The Science page and the
/// transient alerts panel both open it.
class TransientAlertSettingsDialog extends ConsumerStatefulWidget {
  const TransientAlertSettingsDialog({super.key});

  @override
  ConsumerState<TransientAlertSettingsDialog> createState() =>
      _TransientAlertSettingsDialogState();
}

class _TransientAlertSettingsDialogState
    extends ConsumerState<TransientAlertSettingsDialog> {
  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      if (mounted) {
        context.showErrorSnackBar('Could not save the alert settings.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final settings = ref.watch(transientAlertSettingsProvider);
    final notifier = ref.read(transientAlertSettingsProvider.notifier);
    // A linked client's own Science page fills this machine's keyring, which
    // the host never reads.
    final keyHome = ref.watch(linkedHostTransientsProvider) == null
        ? ''
        : ' on the imaging computer';

    return SkotiqDialog(
      title: 'Alert settings',
      icon: SkotiqIcons.settings,
      width: 400,
      actions: [
        SkotiqButton(
          label: 'Done',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Alert sources',
            style: SkotiqTypography.h5.copyWith(color: colors.textPrimary),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          Wrap(
            spacing: SkotiqTokens.spaceSm,
            runSpacing: SkotiqTokens.spaceSm,
            children: TransientSource.values.map((source) {
              // Manual alerts are entered locally rather than fetched, so they
              // stay a real toggle; MPEC and CBAT have no fetch path at all.
              final available = kFetchableTransientSources.contains(source) ||
                  source == TransientSource.manual;
              return SkotiqChip(
                label: available
                    ? TransientSourceStyle.shortLabel(source)
                    : '${TransientSourceStyle.shortLabel(source)}: not available',
                // Never rendered as monitored: the service would ignore the
                // stored flag anyway, and showing it selected was the lie.
                selected: available && settings.enabledSources.contains(source),
                // Carries the unavailability in the chip's appearance, not only
                // in a suffix bolted onto its label.
                enabled: available,
                onTap: available
                    ? () => _run(() => notifier.toggleSource(source))
                    : null,
              );
            }).toList(),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          Text(
            'TNS is the only feed this build queries, and it needs a bot ID, '
            'bot name and API key from Settings > Science'
            '$keyHome. '
            'AAVSO, MPEC and CBAT have no working feed: VSX answers '
            'positional catalog queries, not alert notices.',
            style: SkotiqTypography.captionSm.copyWith(color: colors.textMuted),
          ),
          const SizedBox(height: SkotiqTokens.spaceLg),
          Text(
            'Transient types',
            style: SkotiqTypography.h5.copyWith(color: colors.textPrimary),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          Wrap(
            spacing: SkotiqTokens.spaceSm,
            runSpacing: SkotiqTokens.spaceSm,
            children: TransientType.values.map((type) {
              return SkotiqChip(
                label: TransientTypeStyle.shortLabel(type),
                selected: settings.typesToMonitor.contains(type),
                onTap: () => _run(() => notifier.toggleType(type)),
              );
            }).toList(),
          ),
          const SizedBox(height: SkotiqTokens.spaceLg),
          Text(
            'Magnitude threshold',
            style: SkotiqTypography.h5.copyWith(color: colors.textPrimary),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          Row(
            children: [
              Expanded(
                child: SkotiqSlider(
                  value: settings.magnitudeThreshold,
                  min: 5.0,
                  max: 20.0,
                  divisions: 30,
                  onChanged: (value) =>
                      _run(() => notifier.setMagnitudeThreshold(value)),
                ),
              ),
              const SizedBox(width: SkotiqTokens.spaceMd),
              SizedBox(
                width: 64,
                child: Text(
                  'mag ${settings.magnitudeThreshold.toStringAsFixed(1)}',
                  style: SkotiqTypography.monoSm
                      .copyWith(color: colors.textSecondary),
                ),
              ),
            ],
          ),
          Text(
            'Only show alerts brighter than this magnitude',
            style: SkotiqTypography.captionSm.copyWith(color: colors.textMuted),
          ),
          const SizedBox(height: SkotiqTokens.spaceLg),
          SkotiqSwitchRow(
            label: 'Notifications',
            subtitle: 'Show notifications for new alerts',
            value: settings.notifyOnNew,
            onChanged: (value) => _run(() => notifier.setNotifyOnNew(value)),
          ),
          const SizedBox(height: SkotiqTokens.spaceSm),
          SkotiqSwitchRow(
            label: 'Auto-queue bright transients',
            // Off states the behavior; on states the cutoff, beside the slider
            // that sets it.
            subtitle: settings.autoQueueBright
                ? 'Automatically adds transients brighter than mag '
                    '${settings.autoQueueMagnitude.toStringAsFixed(1)} '
                    'to targets'
                : 'Add bright new transients to your targets '
                    'automatically. Turn this on to set the cutoff.',
            value: settings.autoQueueBright,
            onChanged: (value) =>
                _run(() => notifier.setAutoQueueBright(value)),
          ),
          if (settings.autoQueueBright) ...[
            Row(
              children: [
                Expanded(
                  child: SkotiqSlider(
                    value: settings.autoQueueMagnitude.clamp(5.0, 20.0),
                    min: 5.0,
                    max: 20.0,
                    divisions: 30,
                    onChanged: (value) =>
                        _run(() => notifier.setAutoQueueMagnitude(value)),
                  ),
                ),
                const SizedBox(width: SkotiqTokens.spaceMd),
                SizedBox(
                  width: 64,
                  child: Text(
                    'mag ${settings.autoQueueMagnitude.toStringAsFixed(1)}',
                    style: SkotiqTypography.monoSm
                        .copyWith(color: colors.textSecondary),
                  ),
                ),
              ],
            ),
            // The feed drops alerts fainter than the magnitude threshold
            // before auto-queue sees them.
            if (settings.autoQueueMagnitude > settings.magnitudeThreshold)
              Text(
                'Alerts fainter than the magnitude threshold '
                '(${settings.magnitudeThreshold.toStringAsFixed(1)}) are '
                'filtered out before auto-queue sees them.',
                style: SkotiqTypography.captionSm.copyWith(
                  color: colors.warning,
                ),
              ),
          ],
        ],
      ),
    );
  }
}
