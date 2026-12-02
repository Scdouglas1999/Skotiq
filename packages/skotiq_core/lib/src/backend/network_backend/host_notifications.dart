part of '../network_backend.dart';

/// Notification delivery configured on a linked imaging host.
class HostNotifications extends _HostDomain {
  HostNotifications(super.link);

  /// The push notifications the host sends this client.
  Stream<Map<String, dynamic>> get pushNotificationStream =>
      _link.pushNotificationStream;

  /// Replace the host's Home Assistant discovery and broker configuration.
  ///
  /// Omitting [replacementPassword] preserves the write-only host secret;
  /// passing an empty string explicitly clears it.
  Future<HomeAssistantHostSettings> updateHomeAssistantHostSettings({
    required HomeAssistantDiscoveryConfig config,
    required MqttTransportConfig broker,
    String? replacementPassword,
    bool replacePassword = false,
  }) async {
    final response = await _post(
      ProfileApi.updateHomeAssistantSettings,
      body: {
        'config': config.toJson(),
        'broker': broker.copyWith(clearPassword: true).toJson(),
        if (replacePassword) 'password': replacementPassword ?? '',
      },
    );
    return HomeAssistantHostSettings.fromJson(response);
  }

  /// Each notification transport the host keeps, without its secrets.
  Future<Map<NotificationTransportKind, HostTransportConfig>>
  getNotificationTransports() async {
    final response = await _get(ProfileApi.getNotificationTransports);
    return HostTransportConfig.listFromJson(response);
  }

  /// Replace the host's [kind] config. [config] is its JSON without the
  /// secrets; [secrets] holds only the secrets that change, keyed by keyring
  /// field (an empty value clears one). A secret left out stays as it is.
  Future<HostTransportConfig> updateNotificationTransport(
    NotificationTransportKind kind, {
    required Map<String, dynamic> config,
    required Map<String, String> secrets,
  }) async {
    final response = await _post(
      ProfileApi.updateNotificationTransport,
      path: {'kind': kind.storageKey},
      body: NotificationTransportUpdate(
        config: config,
        secrets: secrets,
      ).toJson(),
    );
    return HostTransportConfig.fromJson(response);
  }

  /// Have the host send a test message through its [kind] transport.
  Future<NotificationResult> testNotificationTransport(
    NotificationTransportKind kind,
  ) async {
    final response = await _post(
      ProfileApi.testNotificationTransport,
      path: {'kind': kind.storageKey},
      maxAttempts: 1,
    );
    return notificationResultFromJson(response);
  }

  /// The per-device alert switches the host keeps for this client's paired
  /// [deviceId]: the cellular pushes it sends and this phone's own alerts both
  /// obey them. A device with no row reads as every alert on.
  Future<DevicePushPreferences> getDevicePushPreferences(
    String deviceId,
  ) async {
    final response = await _get(
      PushApi.getPreferences,
      query: {'deviceId': deviceId},
    );
    return DevicePushPreferencesBody.fromJson(response).preferences;
  }

  /// Replace the per-device alert switches the host keeps for [deviceId].
  Future<DevicePushPreferences> updateDevicePushPreferences(
    String deviceId,
    DevicePushPreferences preferences,
  ) async {
    final response = await _put(
      PushApi.putPreferences,
      body: DevicePushPreferencesBody(
        deviceId: deviceId,
        preferences: preferences,
      ).toJson(),
    );
    return DevicePushPreferencesBody.fromJson(response).preferences;
  }

  /// Have the host send a test push to the phones paired with it.
  Future<NotificationResult> sendTestPush() async {
    final response = await _post(PushApi.sendTest, maxAttempts: 1);
    return notificationResultFromJson(response);
  }

  /// GET /api/push/targets — whether a critical alert could actually reach a
  /// phone right now (registered push tokens + a configured delivery channel).
  ///
  /// Counts and a verdict only; the host never returns token values.
  Future<PushDeliveryTargets> getPushDeliveryTargets() async {
    final response = await _get(PushApi.getTargets);
    return PushDeliveryTargets.fromJson(response);
  }
}
