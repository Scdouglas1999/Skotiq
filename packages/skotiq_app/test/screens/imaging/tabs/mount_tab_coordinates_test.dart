import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/tabs/mount_tab.dart';
import 'package:skotiq_app/widgets/mount/mount_jog.dart';
import 'package:skotiq_app/widgets/slew_dropdown_button.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/harness.dart';

const _mountId = 'simulator:mount:0';

class _ConnectedMountNotifier extends MountStateNotifier {
  _ConnectedMountNotifier(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = const MountState(
      connectionState: DeviceConnectionState.connected,
      deviceId: _mountId,
      deviceName: 'Simulated Mount',
      isParked: false,
      isTracking: true,
    );
  }
}

List<Override> _connectedOverrides(MountCapabilities caps) => [
      mountStateProvider.overrideWith(_ConnectedMountNotifier.new),
      equipmentMountCapabilitiesProvider(_mountId)
          .overrideWith((ref) async => caps),
      mountCapabilitiesProvider(_mountId).overrideWith((ref) async => caps),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('coordinate edits immediately rebuild the slew payload',
      (tester) async {
    await pumpAppScreen(tester, const MountTab());

    expect(find.byType(SlewDropdownButton), findsNothing);

    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'RA'),
      '05:30:00',
    );
    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'Dec'),
      '-20:15:00',
    );
    await tester.pump();

    final slew = tester.widget<SlewDropdownButton>(
      find.byType(SlewDropdownButton),
    );
    expect(slew.ra, closeTo(5.5, 1e-9));
    expect(slew.dec, closeTo(-20.25, 1e-9));

    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'RA'),
      'not coordinates',
    );
    await tester.pump();

    expect(find.byType(SlewDropdownButton), findsNothing);
  });

  testWidgets(
      'Slew is the same small split button with and without a target, '
      'disabled without one', (tester) async {
    await pumpAppScreen(tester, const MountTab());

    SkotiqSplitButton<SlewMode> split() =>
        tester.widget<SkotiqSplitButton<SlewMode>>(
            find.byType(SkotiqSplitButton<SlewMode>));
    expect(split().size, ButtonSize.small);
    expect(split().onPressed, isNull);
    expect(split().onSelected, isNull);

    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'RA'),
      '05:30:00',
    );
    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'Dec'),
      '-20:15:00',
    );
    await tester.pump();
    expect(split().size, ButtonSize.small);
  });

  testWidgets('Sync is disabled while the mount is disconnected',
      (tester) async {
    await pumpAppScreen(tester, const MountTab());

    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'RA'),
      '5.5',
    );
    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'Dec'),
      '-20.25',
    );
    await tester.pump();

    final sync = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Sync'),
    );
    expect(sync.onPressed, isNull);
  });

  testWidgets('the move pad is disabled while disconnected and says why',
      (tester) async {
    await pumpAppScreen(tester, const MountTab());

    expect(find.byKey(mountJogDisabledVeilKey), findsOneWidget);
    final east = tester.widget<Tooltip>(find.byKey(mountJogButtonKey('east')));
    expect(east.message, isNot(contains('Hold to')));
  });

  testWidgets('the move pad lists the rates the mount reports', (tester) async {
    await pumpAppScreen(
      tester,
      const MountTab(),
      extraOverrides: _connectedOverrides(
        const MountCapabilities(
          canMoveAxis: true,
          moveRates: [MountMoveRate(minDegS: 0, maxDegS: 4)],
        ),
      ),
    );

    expect(find.byKey(mountJogRateKey), findsOneWidget);
    expect(find.text('4×  ·  0.017°/s', findRichText: true), findsOneWidget);
  });

  testWidgets('GoTo is disabled when the connected mount cannot slew',
      (tester) async {
    await pumpAppScreen(
      tester,
      const MountTab(),
      extraOverrides: _connectedOverrides(
        const MountCapabilities(canSync: true, canPulseGuide: true),
      ),
    );

    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'RA'),
      '05:30:00',
    );
    await tester.enterText(
      find.widgetWithText(SkotiqTextField, 'Dec'),
      '-20:15:00',
    );
    await tester.pump();

    final slew = tester.widget<SlewDropdownButton>(
      find.byType(SlewDropdownButton),
    );
    expect(slew.isEnabled, isFalse);
  });

  testWidgets('guide pulses keep to the mount capability window',
      (tester) async {
    await pumpAppScreen(
      tester,
      const MountTab(),
      extraOverrides: _connectedOverrides(
        const MountCapabilities(
          canSlew: true,
          canSync: true,
          canPulseGuide: true,
          minPulseGuideMs: 750,
          maxPulseGuideMs: 900,
        ),
      ),
    );

    expect(find.textContaining('750 ms while held'), findsOneWidget);
    expect(find.byKey(mountJogRateKey), findsNothing);
  });

  const referenceSizes = <(String, Size)>[
    ('small phone portrait', Size(360, 640)),
    ('small phone landscape', Size(640, 360)),
    ('modern phone portrait', Size(390, 844)),
    ('modern phone landscape', Size(844, 390)),
    ('large phone portrait', Size(430, 932)),
    ('large phone landscape', Size(932, 430)),
  ];
  for (final (label, size) in referenceSizes) {
    testWidgets('Mount tab has no overflow at $label', (tester) async {
      await pumpAppScreen(
        tester,
        const MountTab(),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Mount status'), findsOneWidget);
      expect(find.text('Go to & sync'), findsOneWidget);
    });
  }
}
