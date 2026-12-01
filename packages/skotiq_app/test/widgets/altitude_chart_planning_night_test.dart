// The altitude chart plots the night the Planner ranks and the sequence
// builder schedules (`planningNight`), and marks that night's dark window.
// A chart on its own night rule kept plotting last night for an hour or more
// after the planners had moved on to the coming one, and drew no dark window
// on a summer night that never reaches astronomical dark.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/widgets/altitude_chart.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/providers.dart'
    show
        AppSettingsNotifier,
        ClockTimeOfDay,
        appSettingsProvider,
        clockProvider;
import 'package:skotiq_core/services.dart' show PlanningNight, planningNight;
import 'package:skotiq_core/settings.dart' show AppSettingsState;
import 'package:skotiq_ui/skotiq_ui.dart';

typedef _Site = ({double latitude, double longitude});

Future<SkotiqChart> _chartAt(
  WidgetTester tester,
  _Site site,
  DateTime now,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appSettingsProvider.overrideWith(
          () => _SiteSettings(site.latitude, site.longitude),
        ),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 360,
              child: AltitudeChart(
                raHours: 5.5878,
                decDegrees: -5.3897,
                compact: true,
                nowOverride: () => now,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return tester.widget<SkotiqChart>(find.byType(SkotiqChart));
}

class _SiteSettings extends AppSettingsNotifier {
  _SiteSettings(this.latitude, this.longitude);
  final double latitude;
  final double longitude;

  @override
  Future<AppSettingsState> build() async =>
      AppSettingsState(latitude: latitude, longitude: longitude);
}

PlanningNight _night(_Site site, DateTime now) => planningNight(
      now: now,
      latitudeDeg: site.latitude,
      longitudeDeg: site.longitude,
    )!;

/// The plotted window's first instant, read off the chart's time axis.
String _plotStart(WidgetTester tester, SkotiqChart chart) => chart.x.format!(0);

String _hm(WidgetTester tester, DateTime at) {
  final element = tester.element(find.byType(AltitudeChart));
  return ProviderScope.containerOf(element).read(clockProvider).hm(at);
}

/// The vertical rules that are not the Now line, as plotted minutes.
List<double> _darkRules(SkotiqChart chart) => [
      for (final rule in chart.rules)
        if (rule.vertical && rule.label == null) rule.value,
    ];

void main() {
  const newYork = (latitude: 40.7128, longitude: -74.0060);

  testWidgets('after astronomical dawn the chart plots the coming night', (
    tester,
  ) async {
    final lastNight = _night(newYork, DateTime.utc(2026, 11, 21, 5));
    // Half an hour after astronomical dawn, before sunrise.
    final now = lastNight.end.add(const Duration(minutes: 30));
    final tonight = _night(newYork, now);
    expect(tonight.start.isAfter(now), isTrue,
        reason: 'the planners have moved on to the coming night');

    final chart = await _chartAt(tester, newYork, now);

    // The night under way has had its dark; "now" is not on tonight's plot.
    expect(chart.rules.where((rule) => rule.label == 'Now'), isEmpty);
    expect(
      chart.x.max,
      tonight.twilight.sunrise!
          .add(const Duration(hours: 1))
          .difference(
            tonight.twilight.sunset!.subtract(const Duration(hours: 1)),
          )
          .inMinutes,
    );
    expect(
      _plotStart(tester, chart),
      _hm(
        tester,
        tonight.twilight.sunset!.subtract(const Duration(hours: 1)),
      ),
    );
  });

  testWidgets(
      'the dark-window lines are the planning window, nautical when '
      'the night never reaches astronomical dark', (tester) async {
    const north = (latitude: 50.0, longitude: -3.0);
    final now = DateTime.utc(2026, 6, 20, 12);
    final night = _night(north, now);
    expect(night.twilight.astronomicalDusk, isNull);
    expect(night.start, night.twilight.nauticalDusk);

    final chart = await _chartAt(tester, north, now);
    final plotStart = night.twilight.sunset!.subtract(const Duration(hours: 1));

    expect(_darkRules(chart), [
      closeTo(night.start.difference(plotStart).inMinutes, 1),
      closeTo(night.end.difference(plotStart).inMinutes, 1),
    ]);
  });
}
