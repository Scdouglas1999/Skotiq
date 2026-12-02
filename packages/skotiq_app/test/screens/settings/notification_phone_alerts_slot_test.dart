// On the phone, Settings > Notifications shows the switches the linked host
// keeps for this phone first; elsewhere the slot is empty.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/widgets/notification_settings.dart';
import 'package:skotiq_app/services/phone_alert_settings_slot.dart';

import '../../harness/harness.dart';

Future<void> _pump(WidgetTester tester, {Widget? phoneAlerts}) async {
  await pumpAppScreen(
    tester,
    const NotificationSettings(),
    settle: false,
    extraOverrides: [
      if (phoneAlerts != null)
        phoneAlertSettingsSectionProvider.overrideWithValue(phoneAlerts),
    ],
  );
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets('the phone shows its own alert switches on the page',
      (tester) async {
    await _pump(
      tester,
      phoneAlerts: const Text('Alerts on this phone', key: Key('phone-alerts')),
    );
    expect(find.byKey(const Key('phone-alerts')), findsOneWidget);
  });

  testWidgets('elsewhere the page shows no phone section', (tester) async {
    await _pump(tester);
    expect(find.text('Alerts on this phone'), findsNothing);
  });
}
