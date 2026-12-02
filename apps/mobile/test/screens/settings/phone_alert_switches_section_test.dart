// Every switch the host keeps for this phone is shown on the phone, and a
// mute (one the phone's old switches became included) can be undone there.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart'
    show SettingsSwitch;
import 'package:skotiq_core/models.dart' show NotificationCategory;
import 'package:skotiq_mobile/screens/settings/phone_alert_switches_section.dart';
import 'package:skotiq_mobile/services/device_alert_switches.dart';
import 'package:skotiq_mobile/services/mobile_sequence_hooks.dart';
import 'package:skotiq_remote_protocol/wire_models.dart'
    show DevicePushPreferences, DevicePushPreferencesBody;
import 'package:skotiq_ui/skotiq_ui.dart';

/// The host's row for this phone, as the host's routes keep it.
class _HostRow {
  _HostRow([this.row = DevicePushPreferences.allEnabled]);

  DevicePushPreferences row;
  final writes = <DevicePushPreferences>[];
  Object? readFails;
  Object? writeFails;
  Completer<void>? readGate;

  DeviceAlertRowLink get link => (
    read: () async {
      await readGate?.future;
      if (readFails case final error?) throw error;
      return row;
    },
    write: (next) async {
      if (writeFails case final error?) throw error;
      writes.add(next);
      return row = next;
    },
  );
}

void main() {
  late ProviderContainer container;

  Future<void> pumpSection(
    WidgetTester tester,
    DeviceAlertRowLink? link, {
    bool settle = true,
  }) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      overrides: [deviceAlertRowLinkProvider.overrideWithValue(link)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SingleChildScrollView(child: PhoneAlertSwitchesSection()),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  bool switchOn(WidgetTester tester, String key) => tester
      .widget<SkotiqSwitch>(
        find.descendant(
          of: find.byKey(phoneAlertSwitchKey(key)),
          matching: find.byType(SkotiqSwitch),
        ),
      )
      .value;

  Future<void> toggle(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(phoneAlertSwitchKey(key)));
    await tester.pump(SettingsSwitch.writeDelay);
    await tester.pumpAndSettle();
  }

  DevicePushPreferences? held() =>
      container.read(deviceAlertRowProvider)?.valueOrNull;

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('every field of the host row has a switch', (tester) async {
    await pumpSection(tester, _HostRow().link);

    final fields = DevicePushPreferencesBody(
      deviceId: 'phone',
      preferences: DevicePushPreferences.allEnabled,
    ).toJson().keys.where((k) => k != 'deviceId');
    for (final field in fields) {
      expect(
        find.byKey(phoneAlertSwitchKey(field)),
        findsOneWidget,
        reason: '$field has no switch',
      );
      expect(switchOn(tester, field), isTrue, reason: field);
    }
  });

  testWidgets('a mute moved from the phone is shown and undone here', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'mobile.notify.safety': false});
    final host = _HostRow();
    await pumpSection(tester, host.link);

    expect(host.row.muteWeatherUnsafe, isTrue);
    expect(switchOn(tester, 'muteWeatherUnsafe'), isFalse);
    expect(phonePushAllowed('weatherUnsafe', held()), isFalse);
    expect(
      phoneAlertAllowed(
        NotificationCategory.weatherUnsafe,
        readsHostStore: true,
        device: held(),
      ),
      isFalse,
    );

    await toggle(tester, 'muteWeatherUnsafe');

    expect(host.writes.last.muteWeatherUnsafe, isFalse);
    expect(host.row.muteWeatherUnsafe, isFalse);
    expect(switchOn(tester, 'muteWeatherUnsafe'), isTrue);
    expect(phonePushAllowed('weatherUnsafe', held()), isTrue);
    expect(
      phoneAlertAllowed(
        NotificationCategory.weatherUnsafe,
        readsHostStore: true,
        device: held(),
      ),
      isTrue,
    );
  });

  testWidgets('turning one alert off mutes only that alert', (tester) async {
    final host = _HostRow();
    await pumpSection(tester, host.link);

    await toggle(tester, 'muteGuidingLost');

    expect(host.row.muteGuidingLost, isTrue);
    expect(phonePushAllowed('guidingLost', held()), isFalse);
    expect(phonePushAllowed('autofocusFailed', held()), isTrue);

    await toggle(tester, 'enabled');
    expect(host.row.enabled, isFalse);
    expect(phonePushAllowed('autofocusFailed', held()), isFalse);
  });

  testWidgets('a change the host refuses leaves the row as it was', (
    tester,
  ) async {
    final host = _HostRow()..writeFails = StateError('host refused');
    await pumpSection(tester, host.link);

    await toggle(tester, 'muteGuidingLost');

    expect(host.writes, isEmpty);
    expect(held()!.muteGuidingLost, isFalse);
    expect(switchOn(tester, 'muteGuidingLost'), isTrue);
  });

  testWidgets('while the row is read no switch is shown', (tester) async {
    final host = _HostRow(const DevicePushPreferences(muteGuidingLost: true))
      ..readGate = Completer<void>();
    await pumpSection(tester, host.link, settle: false);

    expect(
      find.text("Reading this phone's switches from the host"),
      findsOneWidget,
    );
    expect(find.byType(SettingsSwitch), findsNothing);

    host.readGate!.complete();
    await tester.pumpAndSettle();
    expect(switchOn(tester, 'muteGuidingLost'), isFalse);
  });

  testWidgets('a host that cannot be reached is said, then retried', (
    tester,
  ) async {
    final host = _HostRow()..readFails = StateError('host unreachable');
    await pumpSection(tester, host.link);

    expect(
      find.text("Could not read this phone's switches from the host"),
      findsOneWidget,
    );
    expect(find.byType(SettingsSwitch), findsNothing);

    host.readFails = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsSwitch), findsNWidgets(6));
  });

  testWidgets('without a linked host there is nothing to switch', (
    tester,
  ) async {
    await pumpSection(tester, null);

    expect(find.text('Not linked to a host'), findsOneWidget);
    expect(find.byType(SettingsSwitch), findsNothing);
  });
}
