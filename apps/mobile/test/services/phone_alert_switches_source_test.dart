// The phone's own alerts read the host's Settings → Notifications, never the
// phone's own settings store, which no screen edits.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart' show PushNotificationConfig;
import 'package:skotiq_core/settings.dart' show AppSettingsState;
import 'package:skotiq_mobile/services/mobile_sequence_hooks.dart';
import 'package:skotiq_remote_protocol/wire_models.dart'
    show DevicePushPreferences;

void main() {
  test('before the host store is read, the phone store silences nothing', () {
    expect(
      phoneAlertAllowed(
        NotificationCategory.equipmentDisconnected,
        readsHostStore: false,
        pushConfig: const PushNotificationConfig(),
      ),
      isTrue,
    );
    expect(
      phoneAlertAllowed(
        NotificationCategory.meridianFlipPerformed,
        readsHostStore: false,
        settings: const AppSettingsState(notifyOnMeridianFlip: false),
      ),
      isTrue,
    );
  });

  test('the host store silences what its rows turn off', () {
    expect(
      phoneAlertAllowed(
        NotificationCategory.equipmentDisconnected,
        readsHostStore: true,
        pushConfig: const PushNotificationConfig(),
      ),
      isFalse,
    );
    expect(
      phoneAlertAllowed(
        NotificationCategory.meridianFlipPerformed,
        readsHostStore: true,
        settings: const AppSettingsState(notifyOnMeridianFlip: false),
      ),
      isFalse,
    );
  });
  test("the host's row for this phone mutes its own alerts too", () {
    const muted = DevicePushPreferences(muteGuidingLost: true);
    expect(
      phoneAlertAllowed(
        NotificationCategory.guidingLost,
        readsHostStore: true,
        device: muted,
      ),
      isFalse,
    );
    expect(
      phoneAlertAllowed(
        NotificationCategory.weatherUnsafe,
        readsHostStore: true,
        device: muted,
      ),
      isTrue,
    );
    expect(
      phoneAlertAllowed(
        NotificationCategory.weatherUnsafe,
        readsHostStore: true,
        device: const DevicePushPreferences(enabled: false),
      ),
      isFalse,
    );
  });

  test("the host's socket and LAN pushes obey this phone's row", () {
    const muted = DevicePushPreferences(muteWeatherUnsafe: true);
    expect(phonePushAllowed('weatherUnsafe', muted), isFalse);
    expect(phonePushAllowed('guidingLost', muted), isTrue);
    expect(phonePushAllowed('weatherUnsafe', null), isTrue);
    expect(
      phonePushAllowed(null, const DevicePushPreferences(enabled: false)),
      isFalse,
    );
  });
}
