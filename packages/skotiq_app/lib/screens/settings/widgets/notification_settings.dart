import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'package:skotiq_remote_protocol/wire.dart';
import 'package:skotiq_core/settings.dart' show NotificationsRows;

import '../push_delivery_targets_provider.dart';
import '../../../services/phone_alert_settings_slot.dart';
import '../../../utils/snackbar_helper.dart';
import '../../../tours/tour_target.dart';
import 'admin_only.dart';
import 'notification_routing_settings.dart';
import 'settings_widgets.dart';
import '../settings_authority.dart';

/// Subtitle for the "Push critical alerts to mobile" row.
///
/// Reports the host's real delivery state rather than restating the toggle's
/// intent. The row is a preference switch, so it stays operable — but it must
/// not imply that turning it on makes alerts arrive when nothing can receive
/// them.
String pushDeliverySubtitleFor(AsyncValue<PushDeliveryTargets> async) {
  if (async.isLoading && !async.hasValue) {
    return 'Checking which devices can receive push alerts…';
  }
  final targets = async.valueOrNull ?? PushDeliveryTargets.none;
  if (targets.canDeliver) {
    final devices = targets.registeredDeviceCount;
    return devices == 1
        ? 'Delivering to 1 registered device'
        : 'Delivering to $devices registered devices';
  }
  final reason = targets.blockedReason ?? 'Push delivery is unavailable';
  return '$reason. Until then a critical alert shows only in the app, while '
      'it is open on your network.';
}

/// Subtitle for one of the three switches over Skotiq's own alerts.
///
/// The switches are live: `NotificationService.notify` refuses the whole
/// alert for a family whose flag is off (see `builtInAlertOn`), so it
/// plays no sound and is sent nowhere. Run events the router reads from the
/// event stream are not affected.
///
/// [sends] says what the family covers. [offByDefault] is true for meridian
/// flip alone, whose stored default is off: the one row where off is
/// Skotiq's choice rather than the owner's, which someone expecting a flip
/// alert has to be told.
String builtInEventAlertSubtitle(
  String sends, {
  required bool enabled,
  bool offByDefault = false,
}) {
  if (enabled) {
    return '$sends Sent where Other alerts go, below.';
  }
  return offByDefault
      ? '$sends Off until you turn it on.'
      : '$sends Off: none are sent.';
}

class NotificationSettings extends ConsumerStatefulWidget {
  const NotificationSettings({super.key});

  @override
  ConsumerState<NotificationSettings> createState() =>
      _NotificationSettingsState();
}

class _NotificationSettingsState extends ConsumerState<NotificationSettings> {
  _NotificationTest? _activeTest;
  int _testGeneration = 0;
  ProviderSubscription<SkotiqBackend>? _backendSubscription;

  @override
  void initState() {
    super.initState();
    _backendSubscription = ref.listenManual<SkotiqBackend>(
      backendProvider,
      (previous, next) {
        if (identical(previous, next)) return;
        _testGeneration++;
        if (mounted && _activeTest != null) {
          setState(() => _activeTest = null);
        }
      },
    );
  }

  @override
  void dispose() {
    _testGeneration++;
    _backendSubscription?.close();
    super.dispose();
  }

  Future<void> _testPushToMobile() async {
    if (_activeTest != null) return;
    final authority = ref.read(backendProvider);
    final generation = ++_testGeneration;
    setState(() => _activeTest = _NotificationTest.push);
    try {
      await ref.read(notificationTransportConfigsProvider).sendTestPush();
      if (mounted &&
          _isCurrentTest(authority, generation, _NotificationTest.push)) {
        context.showSuccessSnackBar(
          'Test sent. A phone receives it once it is paired and has '
          'registered for push.',
        );
      }
    } catch (e) {
      if (mounted &&
          _isCurrentTest(authority, generation, _NotificationTest.push)) {
        context.showErrorSnackBar(
          'Failed to send test notification: ${userFacingError(e)}',
        );
      }
    } finally {
      if (_isCurrentTest(authority, generation, _NotificationTest.push)) {
        setState(() => _activeTest = null);
      }
    }
  }

  bool _isCurrentTest(
    SkotiqBackend authority,
    int generation,
    _NotificationTest test,
  ) =>
      mounted &&
      generation == _testGeneration &&
      _activeTest == test &&
      ref.backendScopeOver(authority).isCurrent;

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(appSettingsProvider);
    final isRemoteController = ref.watch(settingsAuthorityProvider).isClient;
    final credentialsHidden = hostRefusesAdminOnly(ref);
    // The push config is a row of the imaging host's store. A client edits
    // it only while its settings store is the host's; before that it would
    // save into its own database, where nothing reads it.
    final pushConfigEditable =
        !isRemoteController || ref.watch(hostSettingsStoreProvider) != null;
    // Which events reach every phone stays with admin links, as the host's
    // other shared settings do; without admin access it is shown, not changed.
    final pushReadOnly = pushConfigEditable && credentialsHidden;
    final AsyncValue<PushNotificationConfig>? pushConfigAsync =
        pushConfigEditable ? ref.watch(pushNotificationConfigProvider) : null;
    // Real delivery state, so the critical-alert row can stop asserting a
    // capability the system may not have.
    final pushTargetsAsync = ref.watch(pushDeliveryTargetsProvider);
    // On the phone: the switches the host keeps for this phone.
    final phoneAlerts = ref.watch(phoneAlertSettingsSectionProvider);

    return settingsAsync.when(
      loading: () => const SettingsLoadingState(),
      error: (error, stack) => SettingsErrorState(
        error: error,
        onRetry: () => ref.invalidate(appSettingsProvider),
      ),
      data: (settings) {
        final pushConfig = pushConfigAsync?.valueOrNull ??
            const PushNotificationConfig(enabled: false);
        final pushConfigReady = pushConfigAsync != null &&
            pushConfigAsync.hasValue &&
            !pushConfigAsync.isLoading &&
            !pushConfigAsync.hasError;

        return SettingsPage(
          hideHeader: false,
          key: TourTarget.settingsNotifications.key,
          title: NotificationsRows.notifications.title,
          description: 'What Skotiq tells you about, and where it sends it.',
          children: [
            if (phoneAlerts != null) phoneAlerts,
            SettingsSection(
              title: NotificationsRows.skotiqSOwnAlerts.title,
              children: [
                SettingRow(
                  title: NotificationsRows.sendTheseAlerts.title,
                  subtitle: NotificationsRows.sendTheseAlerts.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.notificationsEnabled,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setNotificationsEnabled(value);
                    },
                  ),
                ),
                SettingRow(
                  title: NotificationsRows.sound.title,
                  subtitle: NotificationsRows.sound.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.soundEnabled,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setSoundEnabled(value);
                    },
                  ),
                ),
                SettingRow(
                  title: NotificationsRows.endNight.title,
                  subtitle: builtInEventAlertSubtitle(
                    'The morning message, finished masters and the '
                    'end-of-night calibration.',
                    enabled: settings.notifyOnSequenceComplete,
                  ),
                  trailing: SettingsSwitch(
                    value: settings.notifyOnSequenceComplete,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setNotifyOnSequenceComplete(value);
                    },
                  ),
                ),
                SettingRow(
                  title: NotificationsRows.errors.title,
                  subtitle: builtInEventAlertSubtitle(
                    'A capture that failed, or a device that would not '
                    'reconnect.',
                    enabled: settings.notifyOnError,
                  ),
                  trailing: SettingsSwitch(
                    value: settings.notifyOnError,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setNotifyOnError(value);
                    },
                  ),
                ),
                SettingRow(
                  title: NotificationsRows.meridianFlip.title,
                  subtitle: builtInEventAlertSubtitle(
                    'When the mount starts and finishes a flip.',
                    enabled: settings.notifyOnMeridianFlip,
                    offByDefault: true,
                  ),
                  trailing: SettingsSwitch(
                    value: settings.notifyOnMeridianFlip,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setNotifyOnMeridianFlip(value);
                    },
                  ),
                ),
              ],
            ),
            // A critical problem reaches the owner who has walked away from
            // the computer: a sound in the room and a push to the phone.
            SettingsSection(
              title: NotificationsRows.criticalProblemsDuringRun.title,
              children: [
                SettingRow(
                  title: NotificationsRows.ringComputer.title,
                  subtitle: NotificationsRows.ringComputer.subtitle,
                  trailing: SettingsSwitch(
                    value: settings.audibleAlertsOnCritical,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setAudibleAlertsOnCritical(value);
                    },
                  ),
                ),
                SettingRow(
                  title: NotificationsRows.alarmSound.title,
                  subtitle: NotificationsRows.alarmSound.subtitle,
                  trailing: SettingsDropdown(
                    value: settings.criticalAlertSound,
                    items: const ['systemBell', 'none'],
                    itemLabels: const ['System bell', 'None (silent)'],
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setCriticalAlertSound(value);
                    },
                  ),
                ),
                // The switch is a PREFERENCE ("forward criticals when you
                // can"), not a statement of capability — on Android in a stock
                // build the FCM client is a dormant scaffold pending Firebase
                // provisioning, so no phone ever registers a token. The
                // subtitle therefore reports the host's ACTUAL delivery state
                // rather than the intent.
                SettingRow(
                  title: NotificationsRows.sendPairedPhones.title,
                  subtitle: pushDeliverySubtitleFor(pushTargetsAsync),
                  trailing: SettingsSwitch(
                    value: settings.pushCriticalAlerts,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setPushCriticalAlerts(value);
                    },
                  ),
                ),
              ],
            ),
            if (!pushConfigEditable)
              SettingsSection(
                title: NotificationsRows.pushPhones.title,
                children: [
                  SettingRow(
                    title: NotificationsRows.setImagingComputer.title,
                    subtitle: NotificationsRows.setImagingComputer.subtitle,
                    trailing: const SizedBox.shrink(),
                    // Which events reach the phones is the imaging
                    // computer's setting.
                    standsInFor: const [
                      NotificationsRows.sharedEveryPhone,
                      ..._pushEventRows,
                    ],
                  ),
                ],
              )
            else if (pushConfigAsync!.isLoading)
              SettingsSection(
                title: NotificationsRows.pushPhones.title,
                children: [
                  SettingRow(
                    title: NotificationsRows.loading.title,
                    subtitle: NotificationsRows.loading.subtitle,
                    trailing: SizedBox(
                      width: 18,
                      height: 18,
                      child: SkotiqSpinner(
                          size: 18, color: SkotiqColors.of(context).primary),
                    ),
                  ),
                ],
              )
            else if (pushConfigAsync.hasError)
              SettingsSection(
                title: NotificationsRows.pushPhones.title,
                children: [
                  SettingRow(
                    title: NotificationsRows.couldNotLoadPhone.title,
                    subtitle: userFacingError(pushConfigAsync.error),
                    trailing: SkotiqButton(
                      label: 'Retry',
                      variant: ButtonVariant.secondary,
                      size: ButtonSize.small,
                      onPressed: () =>
                          ref.invalidate(pushNotificationConfigProvider),
                    ),
                  ),
                ],
              ),
            if (pushConfigReady)
              SettingsSection(
                title: NotificationsRows.pushPhones.title,
                // What a linked client says in place of these rows.
                standsInFor: const [
                  NotificationsRows.setImagingComputer,
                  NotificationsRows.sharedEveryPhone,
                ],
                children: [
                  if (pushReadOnly)
                    SettingRow(
                      title: NotificationsRows.sharedEveryPhone.title,
                      subtitle: NotificationsRows.sharedEveryPhone.subtitle,
                      trailing: const AdminOnlyNotice(
                        text: 'Which events reach every phone is changed on '
                            'the imaging computer, or link with admin access.',
                      ),
                    ),
                  SettingRow(
                    title: NotificationsRows.pushPhones.title,
                    subtitle: isRemoteController
                        ? 'Send these events to phones paired with the '
                            'imaging computer. Each one can be turned off '
                            'here.'
                        : 'Send these events to phones paired with this '
                            'computer. Each one can be turned off here.',
                    trailing: SettingsSwitch(
                      value: pushConfig.enabled,
                      enabled: !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setEnabled(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.sequenceCompleted.title,
                    subtitle: NotificationsRows.sequenceCompleted.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifySequenceCompleted,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifySequenceCompleted(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.sequenceFailed.title,
                    subtitle: NotificationsRows.sequenceFailed.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifySequenceFailed,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifySequenceFailed(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.meridianFlipWhenMount.title,
                    subtitle: NotificationsRows.meridianFlipWhenMount.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifyMeridianFlip,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifyMeridianFlip(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.weatherUnsafe.title,
                    subtitle: NotificationsRows.weatherUnsafe.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifyWeatherUnsafe,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifyWeatherUnsafe(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.guidingLost.title,
                    subtitle: NotificationsRows.guidingLost.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifyGuidingLost,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifyGuidingLost(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.exposureFailed.title,
                    subtitle: NotificationsRows.exposureFailed.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifyExposureFailed,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifyExposureFailed(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.autofocusFailed.title,
                    subtitle: NotificationsRows.autofocusFailed.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifyAutofocusFailed,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifyAutofocusFailed(value);
                      },
                    ),
                  ),
                  SettingRow(
                    title: NotificationsRows.equipmentDisconnected.title,
                    subtitle: NotificationsRows.equipmentDisconnected.subtitle,
                    trailing: SettingsSwitch(
                      value: pushConfig.notifyEquipmentDisconnected,
                      enabled: pushConfig.enabled && !pushReadOnly,
                      onChanged: (value) {
                        return ref
                            .read(pushNotificationConfigProvider.notifier)
                            .setNotifyEquipmentDisconnected(value);
                      },
                    ),
                  ),
                  // Sent by the imaging host's broadcaster, from here or
                  // from a linked client.
                  SettingRow(
                    title: NotificationsRows.sendTest.title,
                    subtitle: NotificationsRows.sendTest.subtitle,
                    trailing: SkotiqButton(
                      label: 'Send test',
                      variant: ButtonVariant.secondary,
                      size: ButtonSize.small,
                      isLoading: _activeTest == _NotificationTest.push,
                      onPressed: (pushConfig.enabled &&
                              !pushReadOnly &&
                              _activeTest == null)
                          ? _testPushToMobile
                          : null,
                    ),
                  ),
                ],
              ),
            // The per-event routing matrix and every transport's credentials,
            // on the same page so there is one place for every transport.
            const NotificationRoutingSettings(),
          ],
        );
      },
    );
  }
}

enum _NotificationTest { push }

/// The phone alert rows the imaging computer sets for every phone.
const _pushEventRows = [
  NotificationsRows.sequenceCompleted,
  NotificationsRows.sequenceFailed,
  NotificationsRows.meridianFlipWhenMount,
  NotificationsRows.weatherUnsafe,
  NotificationsRows.guidingLost,
  NotificationsRows.exposureFailed,
  NotificationsRows.autofocusFailed,
  NotificationsRows.equipmentDisconnected,
  NotificationsRows.sendTest,
];
