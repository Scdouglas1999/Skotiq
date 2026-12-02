// The phone's own category switches move onto the host's alert row once.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_mobile/services/device_alert_switches.dart';
import 'package:skotiq_remote_protocol/wire_models.dart'
    show DevicePushPreferences;

void main() {
  test(
    'a switch the phone turned off becomes a host mute, then is gone',
    () async {
      SharedPreferences.setMockInitialValues({
        'mobile.notify.guiding': false,
        'mobile.notify.safety': true,
        'mobile.notify.meridianFlip': false,
      });
      final prefs = await SharedPreferences.getInstance();
      var host = const DevicePushPreferences(muteAutofocusFailed: true);
      final written = <DevicePushPreferences>[];
      DeviceAlertSwitches switches() => DeviceAlertSwitches(
        prefs: prefs,
        read: () async => host,
        write: (row) async {
          written.add(row);
          return host = row;
        },
      );

      final row = await switches().load();
      expect(row.muteGuidingLost, isTrue);
      expect(row.muteAutofocusFailed, isTrue);
      expect(row.muteWeatherUnsafe, isFalse);
      expect(written, hasLength(1));
      expect(
        prefs.getKeys().where((k) => k.startsWith('mobile.notify.')),
        isEmpty,
      );

      await switches().load();
      expect(written, hasLength(1));
    },
  );

  test(
    'a host that cannot be reached leaves the switches for next time',
    () async {
      SharedPreferences.setMockInitialValues({'mobile.notify.guiding': false});
      final prefs = await SharedPreferences.getInstance();
      await expectLater(
        DeviceAlertSwitches(
          prefs: prefs,
          read: () async => const DevicePushPreferences(),
          write: (_) async => throw StateError('offline'),
        ).load(),
        throwsStateError,
      );
      expect(prefs.getBool('mobile.notify.guiding'), isFalse);
    },
  );
}
