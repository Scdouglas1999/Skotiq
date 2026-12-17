import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

import '../../../widgets/help/field_help_copy.dart';
import '../../../utils/safety_fail_mode_labels.dart';
import 'settings_widgets.dart';

class SequencerSettings extends ConsumerStatefulWidget {
  const SequencerSettings({super.key});

  @override
  ConsumerState<SequencerSettings> createState() => _SequencerSettingsState();
}

class _SequencerSettingsState extends ConsumerState<SequencerSettings> {
  Widget _buildBroadcastSection(
    SequencerDefaults defaults,
    AppSettingsState settings,
    Object authority,
  ) {
    final notifier = ref.read(sequencerDefaultsProvider.notifier);
    return SettingsSection(
      title: SequencerRows.liveStackingBroadcast.title,
      children: [
        SettingRow(
          title: SequencerRows.disableBroadcastEverywhere.title,
          subtitle: SequencerRows.disableBroadcastEverywhere.subtitle,
          trailing: SettingsSwitch(
            value: defaults.livestackingDisableEverywhere,
            onChanged: (value) {
              return notifier.updateLiveStackingDefaults(
                disableEverywhere: value,
              );
            },
          ),
        ),
        SettingRow(
          title: SequencerRows.defaultStackMethod.title,
          subtitle: SequencerRows.defaultStackMethod.subtitle,
          trailing: settingsTrailingChoice<LiveStackingMethod>(
            value: defaults.livestackingDefaultStackMethod,
            values: LiveStackingMethod.values,
            labelOf: (method) => method.label,
            designWidth: 200,
            onChanged: (method) => notifier.updateLiveStackingDefaults(
              defaultStackMethod: method,
            ),
          ),
        ),
        SettingRow(
          title: SequencerRows.defaultWatermarkTemplate.title,
          subtitle: '${SequencerRows.defaultWatermarkTemplate.subtitle} '
              r'(e.g. "${target.name}: L ${integration.hms}") applied at '
              'render time. Leave empty for no watermark.',
          trailing: settingsTrailingTextInput(
            context: context,
            authoritativeValue: defaults.livestackingDefaultWatermark ?? '',
            authorityKey: authority,
            hint: 'e.g. M42: \${integration.hms}',
            designWidth: 240,
            onChanged: (value) {
              // Persist empty string as cleared (null in memory). The
              // notifier's _sentinel pattern preserves the distinction
              // so reload sees an empty default rather than the
              // hard-coded fallback.
              return notifier.updateLiveStackingDefaults(
                defaultWatermark: value.isEmpty ? null : value,
              );
            },
          ),
        ),
        SettingRow(
          title: SequencerRows.publicDefault.title,
          subtitle: SequencerRows.publicDefault.subtitle,
          trailing: SettingsSwitch(
            value: defaults.livestackingPublicByDefault,
            onChanged: (value) {
              return notifier.updateLiveStackingDefaults(
                publicByDefault: value,
              );
            },
          ),
        ),
        SettingRow(
          title: SequencerRows.defaultThumbnailSize.title,
          subtitle: SequencerRows.defaultThumbnailSize.subtitle,
          trailing: settingsTrailingChoice<LiveStackingThumbnailSize>(
            value: defaults.livestackingDefaultThumbnailSize,
            values: LiveStackingThumbnailSize.values,
            labelOf: (size) => size.label,
            designWidth: 220,
            onChanged: (size) => notifier.updateLiveStackingDefaults(
              defaultThumbnailSize: size,
            ),
          ),
        ),
        SettingRow(
          title: SequencerRows.alignmentLimitFromStarSize.title,
          subtitle: SequencerRows.alignmentLimitFromStarSize.subtitle,
          trailing: SettingsNumberInput.of(
            AppSettingDefs.liveStackMaxAlignmentResidualHfr,
            settings: settings,
            authorityKey: authority,
            suffix: '× HFR',
            decimals: 1,
          ),
        ),
      ],
    );
  }

  Widget _buildMeridianFlipSection(
    MeridianFlipSettings flipSettings,
    Object authority,
  ) {
    final notifier = ref.read(globalMeridianFlipSettingsProvider.notifier);
    final standaloneSupported =
        flipSettings.triggerMethod.supportsStandaloneMonitoring;

    return SettingsSection(
      title: SequencerRows.meridianFlip.title,
      children: [
        // Standalone monitoring
        SettingRow(
          title: SequencerRows.standaloneMonitoring.title,
          subtitle: standaloneSupported
              ? 'Monitor meridian even when no sequence is running'
              : '${flipSettings.triggerMethod.standaloneMonitoringLimitation} '
                  'Standalone monitoring is unavailable for this trigger.',
          trailing: SettingsSwitch(
            value:
                flipSettings.standaloneMonitoringEnabled && standaloneSupported,
            enabled: standaloneSupported,
            onChanged: (value) {
              return notifier.setStandaloneMonitoringEnabled(value);
            },
          ),
        ),
        // Trigger method
        SettingRow(
          title: SequencerRows.triggerMethod.title,
          subtitle: flipSettings.triggerMethod.description,
          // Each method shows its own rows.
          standsInFor: _otherMethodRows(flipSettings.triggerMethod),
          trailing: settingsTrailingChoice<MeridianTriggerMethod>(
            value: flipSettings.triggerMethod,
            values: MeridianTriggerMethod.values,
            labelOf: (method) => method.displayName,
            designWidth: 200,
            onChanged: notifier.setTriggerMethod,
          ),
        ),
        // Trigger value - minutes past meridian
        if (flipSettings.triggerMethod ==
            MeridianTriggerMethod.minutesPastMeridian)
          SettingRow(
            title: SequencerRows.minutesPastMeridian.title,
            helpId: FieldHelpId.meridianFlipTrigger,
            subtitle: SequencerRows.minutesPastMeridian.subtitle,
            trailing: SettingsNumberInput(
              authoritativeValue: flipSettings.minutesPastMeridian,
              authorityKey: authority,
              suffix: 'min',
              min: 0,
              max: 120,
              decimals: 1,
              onChanged: (value) {
                return notifier.setMinutesPastMeridian(value);
              },
            ),
          ),
        // Trigger value - minutes before limit
        if (flipSettings.triggerMethod ==
            MeridianTriggerMethod.minutesBeforeLimit)
          SettingRow(
            title: SequencerRows.minutesBeforeLimit.title,
            subtitle: SequencerRows.minutesBeforeLimit.subtitle,
            trailing: SettingsNumberInput(
              authoritativeValue: flipSettings.minutesBeforeLimit,
              authorityKey: authority,
              suffix: 'min',
              min: 0,
              max: 120,
              decimals: 1,
              onChanged: (value) {
                return notifier.setMinutesBeforeLimit(value);
              },
            ),
          ),
        // Trigger value - hour angle threshold
        if (flipSettings.triggerMethod ==
            MeridianTriggerMethod.hourAngleThreshold)
          SettingRow(
            title: SequencerRows.hourAngleThreshold.title,
            subtitle: SequencerRows.hourAngleThreshold.subtitle,
            trailing: SettingsNumberInput(
              authoritativeValue: flipSettings.hourAngleThreshold,
              authorityKey: authority,
              suffix: 'h',
              min: 0,
              max: 6,
              decimals: 2,
              onChanged: (value) {
                return notifier.setHourAngleThreshold(value);
              },
            ),
          ),
        // The hold runs under the two methods that time the flip from the
        // meridian.
        if (flipSettings.triggerMethod ==
                MeridianTriggerMethod.minutesPastMeridian ||
            flipSettings.triggerMethod ==
                MeridianTriggerMethod.hourAngleThreshold)
          SettingRow(
            title: SequencerRows.stopTrackingBeforeMeridian.title,
            subtitle: SequencerRows.stopTrackingBeforeMeridian.subtitle,
            trailing: SettingsNumberInput(
              authoritativeValue: flipSettings.pauseBeforeMeridianMinutes,
              authorityKey: authority,
              suffix: 'min',
              min: 0,
              max: 120,
              decimals: 1,
              onChanged: (value) {
                return notifier.setPauseBeforeMeridianMinutes(value);
              },
            ),
          ),
        // Trigger value - tracking limit wait time
        if (flipSettings.triggerMethod ==
            MeridianTriggerMethod.onTrackingLimitHit)
          SettingRow(
            title: SequencerRows.waitBeforeFlip.title,
            subtitle: SequencerRows.waitBeforeFlip.subtitle,
            trailing: SettingsNumberInput(
              authoritativeValue: flipSettings.trackingLimitWaitMinutes,
              authorityKey: authority,
              suffix: 'min',
              min: 0,
              max: 60,
              decimals: 1,
              onChanged: (value) {
                return notifier.setTrackingLimitWaitMinutes(value);
              },
            ),
          ),
        // What a stop at the mount's own tracking limit does
        SettingRow(
          title: SequencerRows.whenMountStopsIts.title,
          subtitle: flipSettings.trackingLimitPolicy.description,
          trailing: settingsTrailingChoice<TrackingLimitPolicy>(
            value: flipSettings.trackingLimitPolicy,
            values: TrackingLimitPolicy.values,
            labelOf: (policy) => policy.displayName,
            designWidth: 200,
            onChanged: notifier.setTrackingLimitPolicy,
          ),
        ),
        // Flip sequence - pause guiding
        SettingRow(
          title: SequencerRows.pauseGuidingBeforeFlip.title,
          subtitle: SequencerRows.pauseGuidingBeforeFlip.subtitle,
          trailing: SettingsSwitch(
            value: flipSettings.pauseGuidingBeforeFlip,
            onChanged: (value) {
              return notifier.setPauseGuidingBeforeFlip(value);
            },
          ),
        ),
        // Flip sequence - recenter
        SettingRow(
          title: SequencerRows.recenterAfterFlip.title,
          subtitle: SequencerRows.recenterAfterFlip.subtitle,
          trailing: SettingsSwitch(
            value: flipSettings.recenterAfterFlip,
            onChanged: (value) {
              return notifier.setRecenterAfterFlip(value);
            },
          ),
        ),
        // Flip sequence - refocus
        SettingRow(
          title: SequencerRows.refocusAfterFlip.title,
          subtitle: SequencerRows.refocusAfterFlip.subtitle,
          trailing: SettingsSwitch(
            value: flipSettings.refocusAfterFlip,
            onChanged: (value) {
              return notifier.setRefocusAfterFlip(value);
            },
          ),
        ),
        // Flip sequence - resume guiding
        SettingRow(
          title: SequencerRows.resumeGuidingAfterFlip.title,
          subtitle: SequencerRows.resumeGuidingAfterFlip.subtitle,
          trailing: SettingsSwitch(
            value: flipSettings.resumeGuidingAfterFlip,
            onChanged: (value) {
              return notifier.setResumeGuidingAfterFlip(value);
            },
          ),
        ),
        // Settle time
        SettingRow(
          title: SequencerRows.settleTime.title,
          subtitle: SequencerRows.settleTime.subtitle,
          trailing: SettingsNumberInput(
            authoritativeValue: flipSettings.settleTimeSeconds,
            authorityKey: authority,
            suffix: 'sec',
            min: 0,
            max: 300,
            decimals: 0,
            onChanged: (value) {
              return notifier.setSettleTimeSeconds(value);
            },
          ),
        ),
        // Error handling - max retries
        SettingRow(
          title: SequencerRows.maxRetries.title,
          subtitle: SequencerRows.maxRetries.subtitle,
          trailing: SettingsNumberInput(
            authoritativeValue: flipSettings.maxRetries.toDouble(),
            authorityKey: authority,
            suffix: '',
            min: 0,
            max: 10,
            decimals: 0,
            onChanged: (value) {
              return notifier.setMaxRetries(value.toInt());
            },
          ),
        ),
        // Error handling - failure action
        SettingRow(
          title: SequencerRows.failure.title,
          subtitle: flipSettings.failureAction.description,
          trailing: settingsTrailingChoice<FlipFailureAction>(
            value: flipSettings.failureAction,
            values: FlipFailureAction.values,
            labelOf: (action) => action.displayName,
            designWidth: 160,
            onChanged: notifier.setFailureAction,
          ),
        ),
        // Notifications - sound
        SettingRow(
          title: SequencerRows.soundAlert.title,
          subtitle: SequencerRows.soundAlert.subtitle,
          trailing: SettingsSwitch(
            value: flipSettings.soundAlertOnFlip,
            onChanged: (value) {
              return notifier.setSoundAlertOnFlip(value);
            },
          ),
        ),
        // Notifications - push
        SettingRow(
          title: SequencerRows.pushNotification.title,
          subtitle: SequencerRows.pushNotification.subtitle,
          trailing: SettingsSwitch(
            value: flipSettings.pushNotificationOnFlip,
            onChanged: (value) {
              return notifier.setPushNotificationOnFlip(value);
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(appSettingsProvider);
    final flipSettings = ref.watch(globalMeridianFlipSettingsProvider);
    final flipLoadState = ref.watch(
      globalMeridianFlipSettingsLoadStateProvider,
    );
    if (flipLoadState.isLoading) {
      return const SettingsLoadingState();
    }
    if (flipLoadState.hasError) {
      return SettingsErrorState(
        error: flipLoadState.error!,
        onRetry: () {
          ref.invalidate(globalMeridianFlipSettingsProvider);
        },
      );
    }

    return settingsAsync.when(
      loading: () => const SettingsLoadingState(),
      error: (error, stack) => SettingsErrorState(
        error: error,
        onRetry: () => ref.invalidate(appSettingsProvider),
      ),
      data: (settings) {
        final authority = ref.watch(backendProvider);
        final seqDefaults = ref.watch(sequencerDefaultsProvider);
        // This row and Weather Safety > "Auto-park mount" are two views of one
        // runtime gate (`parkOnUnsafeWeather && autoParkEnabled`). Show and
        // write the composed value from both places, otherwise turning this off
        // silently disarms auto-park while the other page still reads "on".
        final weatherSettings = ref.watch(weatherSettingsProvider);
        final autoParkOnUnsafe =
            settings.parkOnUnsafeWeather && weatherSettings.autoParkEnabled;

        return SettingsPage(
          hideHeader: false,
          title: SequencerRows.sequencer.title,
          description: 'Automation and sequence settings',
          children: [
            SettingsSection(
              title: SequencerRows.safety.title,
              children: [
                SettingRow(
                  title: SequencerRows.parkUnsafeWeather.title,
                  subtitle: SequencerRows.parkUnsafeWeather.subtitle,
                  trailing: SettingsSwitch(
                    value: autoParkOnUnsafe,
                    onChanged: (value) {
                      return ref
                          .read(weatherSettingsActionsProvider)
                          .setAutoParkOnUnsafe(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.parkBeforeDawn.title,
                  subtitle: SequencerRows.parkBeforeDawn.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.parkBeforeDawn,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setParkBeforeDawn(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.stopRunQualityProblems.title,
                  subtitle: SequencerRows.stopRunQualityProblems.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.stopRunOnQualityProblems,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setStopRunOnQualityProblems(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.recoverMountItsOwn.title,
                  subtitle: SequencerRows.recoverMountItsOwn.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.mountGuardAutoSyncResume,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setMountGuardAutoSyncResume(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.safetyFailMode.title,
                  subtitle: settings.safetyFailMode.description,
                  trailing: settingsTrailingChoice<SafetyFailMode>(
                    value: settings.safetyFailMode,
                    values: SafetyFailModeLabels.choices,
                    labelOf: (mode) => mode.label,
                    designWidth: 180,
                    onChanged: (mode) => ref
                        .read(appSettingsProvider.notifier)
                        .setSafetyFailMode(mode),
                  ),
                ),
              ],
            ),
            SettingsSection(
              title: SequencerRows.deviceRetries.title,
              children: [
                SettingRow(
                  title: SequencerRows.cameraRetries.title,
                  subtitle: SequencerRows.cameraRetries.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs.cameraRetries,
                    settings: settings,
                    authorityKey: authority,
                    suffix: 'retries',
                  ),
                ),
                SettingRow(
                  title: SequencerRows.filterWheelRetries.title,
                  subtitle: SequencerRows.filterWheelRetries.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs.filterWheelRetries,
                    settings: settings,
                    authorityKey: authority,
                    suffix: 'retries',
                  ),
                ),
              ],
            ),
            _buildMeridianFlipSection(flipSettings, authority),
            SettingsSection(
              title: SequencerRows.autoFocus.title,
              children: [
                SettingRow(
                  title: SequencerRows.autoFocusFilterChange.title,
                  subtitle: SequencerRows.autoFocusFilterChange.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.autoFocusOnFilterChange,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setAutoFocusOnFilterChange(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.autoFocusInterval.title,
                  subtitle: SequencerRows.autoFocusInterval.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs.autoFocusEveryMinutes,
                    settings: settings,
                    authorityKey: authority,
                    suffix: 'min',
                  ),
                ),
                // Frames-based AutofocusInterval cadence: the right number
                // depends on the sub length. The run configuration follows
                // the saved value, so a running sequence takes the change.
                SettingRow(
                  title: SequencerRows.autoFocusEveryN.title,
                  subtitle: SequencerRows.autoFocusEveryN.subtitle,
                  trailing: SettingsNumberInput(
                    authoritativeValue:
                        seqDefaults.autofocusIntervalFrames.toDouble(),
                    authorityKey: authority,
                    suffix: 'frames',
                    min: 0,
                    max: 9999,
                    decimals: 0,
                    onChanged: (value) async {
                      await ref
                          .read(sequencerDefaultsProvider.notifier)
                          .updateAutofocusDefaults(
                            intervalFrames: value.toInt(),
                          );
                    },
                  ),
                ),
              ],
            ),
            SettingsSection(
              title: SequencerRows.dithering.title,
              children: [
                SettingRow(
                  title: SequencerRows.enableDithering.title,
                  subtitle: SequencerRows.enableDithering.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.ditherEnabled,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setDitherEnabled(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.ditherEvery.title,
                  subtitle: SequencerRows.ditherEvery.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs.ditherEveryFrames,
                    settings: settings,
                    authorityKey: authority,
                    suffix: 'frames',
                  ),
                ),
              ],
            ),
            // Live Stacking & Broadcast defaults. New
            // LiveStackingNodes inherit these knobs (port, stack method,
            // watermark template, thumbnail size, public-by-default,
            // master kill switch). Sits between Dithering and Notes
            // because it logically follows the per-frame capture
            // pipeline knobs above and precedes the post-run journaling
            // surface below.
            _buildBroadcastSection(seqDefaults, settings, authority),
            // Notes prompt opt-out lives here under
            // Sequencer because the prompt fires at sequence-run end.
            // Placed before Development so the user always sees the
            // toggle (Development section is hidden in release builds).
            SettingsSection(
              title: SequencerRows.notesJournal.title,
              children: [
                SettingRow(
                  title: SequencerRows.promptNotesAfterRun.title,
                  subtitle: SequencerRows.promptNotesAfterRun.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.promptForNotesAfterRun,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setPromptForNotesAfterRun(value);
                    },
                  ),
                ),
              ],
            ),
            // Smart Night defaults live here too because
            // they all govern sequence-builder behavior. The wizard
            // mutates these values as the user adjusts knobs, and reads
            // them back on next launch so preferences persist across
            // restarts.
            SettingsSection(
              title: SequencerRows.smartNightDefaults.title,
              children: [
                SettingRow(
                  title: SequencerRows.autofocusCadenceFrames.title,
                  subtitle: SequencerRows.autofocusCadenceFrames.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs.smartNightDefaultAfCadenceFrames,
                    settings: settings,
                    authorityKey: authority,
                    suffix: 'frames',
                  ),
                ),
                SettingRow(
                  title: SequencerRows.integrationBudgetPerTarget.title,
                  subtitle: SequencerRows.integrationBudgetPerTarget.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs
                        .smartNightDefaultIntegrationBudgetMinsPerTarget,
                    settings: settings,
                    authorityKey: authority,
                    suffix: 'min',
                  ),
                ),
                SettingRow(
                  title: SequencerRows.includeFlatsEnd.title,
                  subtitle: SequencerRows.includeFlatsEnd.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.smartNightIncludeFlatsAtEnd,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setSmartNightIncludeFlatsAtEnd(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.schedulerMultiTargetNights.title,
                  subtitle: SequencerRows.schedulerMultiTargetNights.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.smartNightUseSchedulerForMultiTarget,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setSmartNightUseSchedulerForMultiTarget(value);
                    },
                  ),
                ),
                SettingRow(
                  title: SequencerRows.schedulerThresholdTargets.title,
                  subtitle: SequencerRows.schedulerThresholdTargets.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs.smartNightSchedulerTargetThreshold,
                    settings: settings,
                    authorityKey: authority,
                  ),
                ),
                SettingRow(
                  title: SequencerRows.polarAlignmentStaleAfter.title,
                  subtitle: SequencerRows.polarAlignmentStaleAfter.subtitle,
                  trailing: SettingsNumberInput.of(
                    AppSettingDefs.smartNightPolarAlignmentStaleAfterDays,
                    settings: settings,
                    authorityKey: authority,
                    suffix: 'days',
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// The rows of the trigger methods other than [method], which the page does
/// not show while [method] is chosen.
List<SequencerRows> _otherMethodRows(MeridianTriggerMethod method) => [
      if (method != MeridianTriggerMethod.minutesPastMeridian)
        SequencerRows.minutesPastMeridian,
      if (method != MeridianTriggerMethod.minutesBeforeLimit)
        SequencerRows.minutesBeforeLimit,
      if (method != MeridianTriggerMethod.hourAngleThreshold)
        SequencerRows.hourAngleThreshold,
      if (method != MeridianTriggerMethod.minutesPastMeridian &&
          method != MeridianTriggerMethod.hourAngleThreshold)
        SequencerRows.stopTrackingBeforeMeridian,
      if (method != MeridianTriggerMethod.onTrackingLimitHit)
        SequencerRows.waitBeforeFlip,
    ];
