// The Weather screen must not claim the sky is being watched when it is not.
//
// The provider reports `safe` when nothing was evaluated (there is no verdict
// to act on), so the copy has to be derived from the monitoring/armed flags
// instead of from the status alone.
//
// These test the copy decisions directly. The flags they consume are covered by
// skotiq_core/test/providers/weather_safety_monitoring_disclosure_test.dart;
// together the two cover settings -> flags -> rendered words. A full
// WeatherScreen pump is deliberately NOT used: that screen owns a live map
// (network tiles) and a 5-minute evaluation timer, which makes it slow and
// flaky for what is a pure text decision.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/weather/weather_screen.dart';
import 'package:skotiq_app/utils/safety_fail_mode_labels.dart';
import 'package:skotiq_core/models.dart';

final _now = DateTime(2026, 7, 29, 22, 0);

void main() {
  group('weatherNoDataRuleText', () {
    test('fail-closed says the mount parks and the run ends', () {
      expect(
        weatherNoDataRuleText(
          monitoring: true,
          failMode: SafetyFailMode.failClosed,
        ),
        contains('mount parks and the run ends'),
      );
    });

    test('settings still loading read as the fail-closed default', () {
      expect(
        weatherNoDataRuleText(monitoring: true, failMode: null),
        weatherNoDataRuleText(
          monitoring: true,
          failMode: SafetyFailMode.failClosed,
        ),
      );
    });

    test('with safety off nothing parks for missing data', () {
      expect(
        weatherNoDataRuleText(
          monitoring: false,
          failMode: SafetyFailMode.failClosed,
        ),
        contains('never stops a run'),
      );
    });

    test('the Weather screen states the settings pages\' no-data rule', () {
      for (final mode in SafetyFailMode.values) {
        expect(
          weatherNoDataRuleText(monitoring: true, failMode: mode),
          mode.noDataConsequence,
          reason: '$mode',
        );
      }
    });

    test('warn only counts missing data as safe and warns', () {
      expect(
        SafetyFailMode.warnOnly.noDataConsequence,
        'With Warn Only, missing data counts as safe: imaging goes on and a '
        'warning is shown.',
      );
    });

    test('the permissive modes say imaging goes on', () {
      for (final mode in [SafetyFailMode.failOpen, SafetyFailMode.warnOnly]) {
        expect(
          weatherNoDataRuleText(monitoring: true, failMode: mode),
          contains('imaging goes on'),
        );
      }
    });
  });

  group('weatherSafetyStatusText', () {
    test('says conditions are not checked when weather safety is off', () {
      final text = weatherSafetyStatusText(
        // The provider hands the UI `safe` here purely because it has no
        // verdict to give — the case that must not read as a green all-clear.
        status: WeatherSafetyStatus.safe,
        monitoring: false,
        now: _now,
      );

      expect(text, contains('not being checked'));
      expect(text, isNot(contains('safe for imaging')));
    });

    test('monitoring off wins over any status the provider reports', () {
      for (final status in WeatherSafetyStatus.values) {
        expect(
          weatherSafetyStatusText(
            status: status,
            monitoring: false,
            now: _now,
          ),
          contains('not being checked'),
          reason: '$status must not be dressed up as a monitored verdict',
        );
      }
    });

    test('reports the real verdict while monitoring', () {
      expect(
        weatherSafetyStatusText(
          status: WeatherSafetyStatus.safe,
          monitoring: true,
          now: _now,
        ),
        'Conditions safe for imaging',
      );
      expect(
        weatherSafetyStatusText(
          status: WeatherSafetyStatus.unsafe,
          monitoring: true,
          now: _now,
        ),
        'Unsafe conditions detected',
      );
    });

    test('a snooze discloses that safety is unknown', () {
      final now = DateTime(2026, 7, 29, 22, 0);
      final text = weatherSafetyStatusText(
        status: WeatherSafetyStatus.snoozed,
        monitoring: true,
        snoozeUntil: now.add(const Duration(minutes: 15)),
        now: now,
      );

      expect(text, contains('15 more minutes'));
      expect(text, contains('safety unknown'));
    });
  });

  group('weatherPolicyArmedLabel', () {
    test('only says Enabled when the policy would actually fire', () {
      expect(
        weatherPolicyArmedLabel(armed: true, toggledOn: true, monitoring: true),
        'Enabled',
      );
    });

    test('a toggle held back by safety being off says so', () {
      // The reported defect: "Auto-Park: Enabled" in green while the composed
      // gate (master switch AND Sequencer policy AND this toggle) was false.
      // "On (safety off)" that replaced it read as both on and off.
      expect(
        weatherPolicyArmedLabel(
          armed: false,
          toggledOn: true,
          monitoring: false,
        ),
        'Off while safety is off',
      );
    });

    test('a toggle held back while safety is on does not blame safety', () {
      expect(
        weatherPolicyArmedLabel(
          armed: false,
          toggledOn: true,
          monitoring: true,
        ),
        'Will not fire',
      );
    });

    test('a toggle that is off is Disabled', () {
      expect(
        weatherPolicyArmedLabel(
          armed: false,
          toggledOn: false,
          monitoring: false,
        ),
        'Disabled',
      );
    });
  });

  test('weather safety off with a safety monitor says the monitor still guards',
      () {
    expect(
      weatherSafetyStatusText(
        status: WeatherSafetyStatus.safe,
        monitoring: false,
        safetyMonitor: true,
        now: _now,
      ),
      contains('safety monitor still stops a run'),
    );
  });
}
