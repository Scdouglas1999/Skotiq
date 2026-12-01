// The palette reaches every setup tool and every Tonight action by the names
// people use for them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/night_control/data/session/setup_steps_provider.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/screens/night_control/setup/night_setup_strip.dart';
import 'package:skotiq_app/screens/shell/command_palette/command_palette.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../harness/harness.dart';

final _l10n = SkotiqLocalizations(const Locale('en'));

/// The row a setup step's target is reached by.
String _rowFor(NightSetupTarget target) => switch (target) {
      NightSetupTab(:final tab) =>
        '${_l10n.text('navTonight')} › ${_l10n.text(tab.labelKey)}',
      NightSetupRoute(:final route) => route.label!.of(_l10n),
      NightSetupConnectProfile() => 'Connect all',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.pump();
  }

  /// Scrolls the results to [row]; the list builds only the rows on screen.
  Future<Finder> listed(WidgetTester tester, String row) async {
    final finder = find.text(row);
    // The last: the query field has a Scrollable of its own.
    final results = find.descendant(
      of: find.byType(CommandPalette),
      matching: find.byType(Scrollable),
    );
    if (finder.evaluate().isEmpty && results.evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(
        finder,
        200,
        scrollable: results.last,
        maxScrolls: 40,
      );
    }
    return finder;
  }

  testWidgets('every setup step is found by its own name', (tester) async {
    await pumpAppScreen(tester, const CommandPalette(),
        size: const Size(1920, 1080));

    final steps = nightSetupSteps(
      NightSetupFacts(
        now: DateTime(2026, 11, 30, 22),
        clock: const FixedOffsetClock(utcOffset: Duration.zero, label: 'UTC'),
        rig: const RigDevices([
          RigDevice(
            type: DeviceType.camera,
            assigned: true,
            connected: false,
            sessionOnly: false,
          ),
        ]),
        hasProfile: true,
        camera: (
          connected: false,
          coolerOn: null,
          warming: false,
          atSetpoint: false,
          temp: null,
          target: 0,
        ),
      ),
    );
    expect(steps.map((s) => s.id), NightSetupStepId.values);

    for (final step in steps) {
      final name = nightSetupStepLabel(_l10n, step.id);
      await search(tester, name);
      expect(
        await listed(tester, _rowFor(step.target)),
        findsWidgets,
        reason: 'typing "$name" must list the row that opens the same tool '
            'as the setup strip',
      );
    }
  });

  testWidgets('tools reached outside the rail are listed', (tester) async {
    await pumpAppScreen(tester, const CommandPalette(),
        size: const Size(1920, 1080));

    for (final (query, row) in <(String, String)>[
      ('flats', 'Flat wizard'),
      ('take flats', 'Flat wizard'),
      ('framing', 'Framing'),
      ('planetarium', 'Planetarium'),
      ('dark library', 'Darkroom › Calibration'),
      ('calibrate guider', 'Tonight › Guide'),
      ('cooler', 'Tonight › Camera'),
      ('unpark', 'Unpark'),
      ('home', 'Home'),
      ('autofocus', 'Autofocus'),
      ('solve & sync', 'Solve & sync'),
      ('meridian flip', 'Flip now'),
      ('tracking', 'Track'),
      ('live stack', 'Start live stack'),
      ('meridian', 'Meridian flip settings'),
    ]) {
      await search(tester, query);
      expect(await listed(tester, row), findsWidgets,
          reason: '"$query" lists "$row"');
    }
  });

  testWidgets('an action that cannot run says why', (tester) async {
    await pumpAppScreen(tester, const CommandPalette(),
        size: const Size(1920, 1080));

    await search(tester, 'unpark');
    expect(find.text('Unpark'), findsOneWidget);
    expect(find.text(_l10n.text('nightActWhyNoMount')), findsOneWidget,
        reason: 'with no mount the row gives the Mount tab\'s own reason');
  });
}
