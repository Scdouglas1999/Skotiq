// The page that owns the weather-safety master switch showed neither which
// safety sources are attached nor the fail mode that decides what "no source"
// means — the fail-mode selector lived on the Sequencer page, so the operator
// met the consequence of the shipped default only when a run refused to start.
//
// Asserted against WeatherSafetyPolicyRows, the widget the page renders for
// exactly these two rows: pumping the whole WeatherSafetySettings page hangs
// the flutter_test isolate at HEAD too, so it is not a usable seam.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/widgets/weather_safety_settings.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/harness.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Future<HarnessHandle> _pump(
  WidgetTester tester, {
  SafetySourceReading weather = SafetySourceReading.absent,
  SafetySourceReading monitor = SafetySourceReading.absent,
  String? failMode,
  bool masterEnabled = true,
}) async {
  final database = mockDatabase();
  addTearDown(database.close);
  if (failMode != null) {
    await database.settingsDao.setSetting('safety_fail_mode', failMode);
  }
  final handle = await pumpAppScreen(
    tester,
    WeatherSafetyPolicyRows(masterEnabled: masterEnabled),
    database: database,
    extraOverrides: [
      weatherSafetySourceReadingsProvider.overrideWithValue(
        (weather: weather, monitor: monitor),
      ),
    ],
    settle: false,
  );
  await handle.container.read(appSettingsProvider.future);
  await tester.pump();
  return handle;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a sensorless rig is told so, and what fail-closed does', (
    tester,
  ) async {
    final handle = await _pump(tester);
    addTearDown(handle.container.dispose);

    expect(find.text('Safety sources'), findsOneWidget);
    expect(
      find.textContaining('No weather device or safety monitor is connected'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'With Fail Closed (Park), missing data counts as unsafe: with '
        'auto-park on the mount parks and the run ends; with it off the run '
        'holds until the sky reads safe.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('the fail mode is selectable on this page', (tester) async {
    final handle = await _pump(tester);
    addTearDown(handle.container.dispose);

    expect(find.text('Safety fail mode'), findsOneWidget);
    expect(find.text('Fail Closed (Park)'), findsWidgets);
  });

  testWidgets('a permissive fail mode states its own consequence', (
    tester,
  ) async {
    final handle = await _pump(tester, failMode: 'failOpen');
    addTearDown(handle.container.dispose);

    expect(
      find.textContaining(
        'With Fail Open (Continue), missing data counts as safe',
      ),
      findsOneWidget,
    );
  });

  testWidgets('connected sources are reported by their reading', (
    tester,
  ) async {
    final handle = await _pump(
      tester,
      weather: SafetySourceReading.safe,
      monitor: SafetySourceReading.unknown,
    );
    addTearDown(handle.container.dispose);

    expect(
      find.textContaining(
        'Weather device: reporting safe · Safety monitor: connected, '
        'not reporting',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('No weather device or safety monitor is connected'),
      findsNothing,
    );
  });

  testWidgets('with the master switch off the rows do not read as protection', (
    tester,
  ) async {
    final handle = await _pump(tester, masterEnabled: false);
    addTearDown(handle.container.dispose);

    expect(
      find.textContaining('inactive until "Enable weather safety" is on'),
      findsOneWidget,
    );
  });

  testWidgets(
      'with weather safety off the inactive note follows the '
      'sentence cleanly', (tester) async {
    final handle = await _pump(tester, masterEnabled: false);
    addTearDown(handle.container.dispose);

    expect(
      find.textContaining('reads safe: inactive until "Enable weather safety" '
          'is on'),
      findsOneWidget,
    );
    expect(find.textContaining('.:'), findsNothing);
  });

  testWidgets('unreadable weather settings offer a secondary Retry',
      (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);
    final handle = await pumpAppScreen(
      tester,
      const WeatherSafetySettings(),
      database: database,
      extraOverrides: [
        weatherSettingsDataProvider.overrideWith(
          (ref) => Stream.error(StateError('settings db')),
        ),
      ],
      settle: false,
    );
    addTearDown(handle.container.dispose);
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Could not load weather safety settings.'),
      findsOneWidget,
    );
    // Retry beside an error is secondary.
    expect(
      tester
          .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, 'Retry'))
          .variant,
      ButtonVariant.secondary,
    );
  });
}
