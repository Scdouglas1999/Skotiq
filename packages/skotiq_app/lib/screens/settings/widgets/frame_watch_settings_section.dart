import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart' show ObstructionAction;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart' show ImageGradingRows;

import '../../../utils/snackbar_helper.dart';
import 'settings_widgets.dart';

/// The run's frame watch: how far a frame's solved center may drift from the
/// target before the run recenters, whether frames are checked for an
/// obstruction, and what a confirmed obstruction does. All are read when a
/// run starts.
class FrameWatchSettingsSection extends ConsumerStatefulWidget {
  const FrameWatchSettingsSection({
    super.key,
    this.showObstructionDetection = true,
  });

  final bool showObstructionDetection;

  @override
  ConsumerState<FrameWatchSettingsSection> createState() =>
      _FrameWatchSettingsSectionState();
}

class _FrameWatchSettingsSectionState
    extends ConsumerState<FrameWatchSettingsSection> {
  Future<void> _save(Future<void> Function() write) async {
    try {
      await write();
    } catch (e) {
      if (mounted)
        context.showErrorSnackBar('Could not save: ${userFacingError(e)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(frameWatchSettingsProvider).valueOrNull ??
        FrameWatchSettings.initial;
    final notifier = ref.read(frameWatchSettingsProvider.notifier);
    return SettingsSection(
      title: widget.showObstructionDetection
          ? 'Frame watch'
          : 'Recenter after drift',
      children: [
        SettingRow(
          title: ImageGradingRows.recenterAfterDriftTrigger.title,
          subtitle: ImageGradingRows.recenterAfterDriftTrigger.subtitle,
          trailing: SettingsSwitch(
            key: const ValueKey('frame-watch-recenter-enabled'),
            value: settings.recenterEnabled,
            onChanged: (value) =>
                _save(() => notifier.setRecenterEnabled(value)),
          ),
        ),
        SettingRow(
          title: ImageGradingRows.maximumDrift.title,
          subtitle: ImageGradingRows.maximumDrift.subtitle,
          trailing: SettingsNumberInput(
            key: const ValueKey('frame-watch-drift-limit'),
            authoritativeValue: settings.driftLimitArcsec,
            authorityKey: ref.watch(backendProvider),
            suffix: 'arcsec',
            min: frameWatchDriftLimitMinArcsec,
            max: frameWatchDriftLimitMaxArcsec,
            decimals: 0,
            onChanged: (value) =>
                _save(() => notifier.setDriftLimitArcsec(value)),
          ),
        ),
        SettingRow(
          title: ImageGradingRows.offTargetLimit.title,
          subtitle: ImageGradingRows.offTargetLimit.subtitle,
          trailing: SettingsNumberInput(
            key: const ValueKey('frame-watch-off-target-limit'),
            authoritativeValue: settings.excludeOffsetPercent,
            authorityKey: ref.watch(backendProvider),
            suffix: '% of field',
            min: 0,
            max: frameWatchExcludeOffsetMaxPercent,
            decimals: 0,
            onChanged: (value) =>
                _save(() => notifier.setExcludeOffsetPercent(value)),
          ),
        ),
        SettingRow(
          title: ImageGradingRows.newReferenceAfterAutofocus.title,
          subtitle: ImageGradingRows.newReferenceAfterAutofocus.subtitle,
          trailing: SettingsSwitch(
            key: const ValueKey('frame-watch-rebaseline-after-autofocus'),
            value: settings.rebaselineAfterAutofocus,
            onChanged: (value) =>
                _save(() => notifier.setRebaselineAfterAutofocus(value)),
          ),
        ),
        if (widget.showObstructionDetection) ...[
          SettingRow(
            title: ImageGradingRows.detectObstructions.title,
            subtitle: ImageGradingRows.detectObstructions.subtitle,
            // What to do about an obstruction shows once detection is on.
            standsInFor: settings.obstructionDetection
                ? const []
                : const [ImageGradingRows.whenObstructionConfirmed],
            trailing: SettingsSwitch(
              key: const ValueKey('frame-watch-obstruction-detection'),
              value: settings.obstructionDetection,
              onChanged: (value) =>
                  _save(() => notifier.setObstructionDetection(value)),
            ),
          ),
          if (settings.obstructionDetection)
            SettingRow(
              title: ImageGradingRows.whenObstructionConfirmed.title,
              subtitle: ImageGradingRows.whenObstructionConfirmed.subtitle,
              trailing: settingsTrailingChoice<ObstructionAction>(
                value: settings.obstructionAction,
                values: ObstructionAction.values,
                labelOf: (action) => switch (action) {
                  ObstructionAction.notify => 'Notify',
                  ObstructionAction.moveOn => 'Move on',
                },
                onChanged: (action) =>
                    _save(() => notifier.setObstructionAction(action)),
              ),
            ),
        ],
      ],
    );
  }
}
