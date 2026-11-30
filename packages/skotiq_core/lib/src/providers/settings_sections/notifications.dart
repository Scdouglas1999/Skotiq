// Settings > Notifications: the master switch, Skotiq's own alert families
// and the alert sound. Where alerts go and with which credentials is the
// notification router's (`notification_router_provider.dart`).
part of '../settings_provider.dart';

extension NotificationSettingsSection on AppSettingsNotifier {
  Future<void> setNotificationsEnabled(bool value) =>
      _set(AppSettingDefs.notificationsEnabled, value);

  Future<void> setNotifyOnSequenceComplete(bool value) =>
      _set(AppSettingDefs.notifyOnSequenceComplete, value);

  Future<void> setNotifyOnError(bool value) =>
      _set(AppSettingDefs.notifyOnError, value);

  Future<void> setNotifyOnMeridianFlip(bool value) =>
      _set(AppSettingDefs.notifyOnMeridianFlip, value);

  Future<void> setSoundEnabled(bool value) =>
      _set(AppSettingDefs.soundEnabled, value);
}
