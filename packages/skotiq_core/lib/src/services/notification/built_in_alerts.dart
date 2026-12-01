import '../../settings/app_settings_state.g.dart';

/// The families of built-in alert Skotiq raises itself. Three of them have an
/// on/off switch in Settings → Notifications ("Built-in event alerts").
enum NotificationEvent { sequenceComplete, error, meridianFlip, custom }

/// Whether the Settings → Notifications switch of [event]'s family is on.
///
/// `notifyOnMeridianFlip` is seeded **false**, unlike its two siblings: the
/// settings row says flip alerts are off until the operator turns them on.
bool builtInAlertOn(NotificationEvent event, AppSettingsState settings) =>
    switch (event) {
      NotificationEvent.sequenceComplete => settings.notifyOnSequenceComplete,
      NotificationEvent.error => settings.notifyOnError,
      NotificationEvent.meridianFlip => settings.notifyOnMeridianFlip,
      NotificationEvent.custom => true,
    };
