import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/night_control/data/plan/night_plan_inputs.dart';
import 'package:skotiq_app/services/run_control/run_control.dart';
import 'package:skotiq_app/screens/night_control/data/session/before_you_start_provider.dart';
import 'package:skotiq_app/services/night_actions/night_solver_status.dart';
import 'package:skotiq_app/screens/night_control/data/session/conditions_provider.dart';
import 'package:skotiq_app/screens/night_control/data/session/equipment_summary_provider.dart';
import 'package:skotiq_app/screens/night_control/data/session/guide_series_provider.dart';
import 'package:skotiq_app/services/night_session/night_guide_samples.dart';
import 'package:skotiq_app/screens/night_control/data/session/night_log_provider.dart';
import 'package:skotiq_app/services/night_session/night_session_events.dart';
import 'package:skotiq_app/screens/night_control/data/session/session_stats_provider.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/services/android_alert_permission.dart';
import 'package:skotiq_app/utils/guide_distance.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/bridge_events.dart' as sk_events;

import 'session_test_support.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_ui/skotiq_ui.dart' show MetricGridTone;
import 'package:skotiq_app/services/night_session/night_now.dart';
import 'package:skotiq_app/router/app_routes.dart';

SkotiqEvent _guideStep(DateTime at, Map<String, dynamic> data) => SkotiqEvent(
      timestamp: at.millisecondsSinceEpoch,
      severity: EventSeverity.info,
      category: EventCategory.guiding,
      eventType: 'GuideStep',
      data: data,
    );

/// The image folder of these tests; the Darkroom keeps its pass records in it.
final String _imageOutput =
    Directory.systemTemp.createTempSync('skotiq-session-images-').path;

/// A site near Boston, for the dawn rule.
final AppSettingsState _boston = AppSettingsState(
  latitude: 42.36,
  longitude: -71.06,
  imageOutputPath: _imageOutput,
);

/// The rig of the Ready board: camera, mount and PHD2 connected, PHD2 idle,
/// no weather device, no forecast, solver installed, plenty of disk.
List<Override> _readyRig({
  AppSettingsState? settings,
  Phd2State phd2 = Phd2State.stopped,
}) =>
    <Override>[
      cameraStateProvider.overrideWith(
        (ref) => FixedCamera(
          ref,
          const CameraStateSnapshot(
            connectionState: DeviceConnectionState.connected,
            deviceName: 'ZWO ASI1600MM Pro',
            temperature: -7.4,
            targetTemp: -10,
            coolerOn: true,
          ),
        ),
      ),
      mountStateProvider.overrideWith(
        (ref) => FixedMount(
          ref,
          const MountState(
            connectionState: DeviceConnectionState.connected,
            deviceName: 'EQ6-R',
            sideOfPier: PierSide.west,
            isParked: false,
          ),
        ),
      ),
      guiderStateProvider.overrideWith(
        (ref) => FixedGuider(
          ref,
          const GuiderState(
            connectionState: DeviceConnectionState.connected,
            deviceName: 'PHD2',
          ),
        ),
      ),
      phd2StateProvider.overrideWith((ref) => phd2),
      rigDevicesProvider.overrideWithValue(
        RigDevices([
          for (final type in const [
            DeviceType.camera,
            DeviceType.mount,
            DeviceType.guider,
          ])
            RigDevice(
              type: type,
              assigned: true,
              connected: false,
              sessionOnly: false,
            ),
        ]),
      ),
      appSettingsProvider
          .overrideWith(() => FixedSettings(settings ?? _boston)),
      nightSolverStatusProvider.overrideWithValue(
        const NightSolverStatus(ready: true, name: 'ASTAP'),
      ),
      nightDiskProjectionProvider.overrideWithValue(null),
      nightCaptureFreeBytesProvider.overrideWithValue(639 * (1 << 30)),
      captureFolderMissingProvider.overrideWithValue(false),
      nightSkyNowProvider.overrideWithValue(null),
      nightSafetyReadingProvider.overrideWithValue(
        const NightSafetyReading(monitoring: true, safe: true),
      ),
      clockProvider.overrideWithValue(const SystemClock()),
      // 18:36 in Boston (EDT), whatever zone this machine runs in.
      nightSessionNowProvider
          .overrideWithValue(DateTime.utc(2026, 10, 19, 22, 36)),
    ];

CurrentSky _modelSky(double percent) => CurrentSky(
      model: CloudCoverForecast(
        percent: percent,
        source: 'Open-Meteo',
        validAt: DateTime.utc(2026, 10, 19, 22, 30),
      ),
    );

Future<List<ChecklistItemVm>> _checklist(SessionHarness h) async {
  await h.settle(appSettingsProvider);
  return h.read(nightBeforeYouStartProvider);
}

ChecklistItemVm _item(List<ChecklistItemVm> items, ChecklistItemId id) =>
    items.firstWhere((item) => item.id == id);

void main() {
  group('alerts', () {
    test('a phone that cannot post alerts says so before the run', () async {
      final h = await sessionHarness(
        overrides: [
          ..._readyRig(),
          androidNotificationsAuthorizedProvider.overrideWith((_) => false),
        ],
      );
      final alerts = _item(await _checklist(h), ChecklistItemId.alerts);
      expect(alerts.state, ChecklistItemState.attention);
      expect(alerts.actionLabel, const NightText('nightSessionActionTurnOn'));
    });

    test('with alerts allowed there is no row for them', () async {
      final h = await sessionHarness(overrides: _readyRig());
      final items = await _checklist(h);
      expect(items.any((i) => i.id == ChecklistItemId.alerts), isFalse);
    });
  });

  group('conditions', () {
    test('no weather device and no forecast: no source, nothing shown',
        () async {
      final h = await sessionHarness(overrides: _readyRig());
      final vm = h.read(nightConditionsProvider);
      expect(vm.source, ConditionsSource.none);
      expect(vm.metrics, isEmpty);
    });

    test('a model-only sky says it is a model estimate', () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          nightSkyNowProvider.overrideWithValue(_modelSky(12)),
        ],
      );
      final vm = h.read(nightConditionsProvider);
      expect(vm.source, ConditionsSource.internet);
      expect(vm.metrics.single.label.key, 'nightSessionCloudsNow');
      expect(vm.metrics.single.value, '12%');
      expect(vm.notes.first.key, 'nightSkyModelOnly');
      expect(vm.notes.first.params['source'], 'Open-Meteo');
    });

    test('a station report is shown with its station and a disagreement',
        () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          nightSkyNowProvider.overrideWithValue(
            CurrentSky(
              station: StationSky(
                stationId: 'KOQN',
                stationName: 'Flagstaff',
                distanceKm: 15.4,
                observedAt: DateTime.utc(2026, 11, 16, 17, 15),
                amount: CloudAmount.clear,
                seesUpToFeet: 12000,
              ),
              model: CloudCoverForecast(
                percent: 62,
                source: 'Open-Meteo',
                validAt: DateTime.utc(2026, 11, 16, 17),
              ),
            ),
          ),
        ],
      );
      final vm = h.read(nightConditionsProvider);
      expect(vm.metrics.single.value, '0%');
      expect(vm.notes[0].key, 'nightSkyStation');
      expect(vm.notes[0].params['station'], 'KOQN');
      expect(vm.notes[0].params['distance'], '15');
      expect(vm.notes[1].key, 'nightSkyDisagree');
      expect(vm.notes[1].params, {'station': '0%', 'model': '62%'});
    });

    test('a weather device reports only what it measures', () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          nightSkyNowProvider.overrideWithValue(_modelSky(80)),
          weatherStateProvider.overrideWith(
            (ref) => FixedWeather(
              ref,
              const WeatherState(
                connectionState: DeviceConnectionState.connected,
                humidity: 71,
                dewPoint: 4.1,
                windSpeed: 6 / 3.6,
                temperature: 12,
              ),
            ),
          ),
        ],
      );
      final vm = h.read(nightConditionsProvider);
      expect(vm.source, ConditionsSource.device);
      expect(vm.safe, isTrue);
      expect(
        vm.metrics.map((m) => '${m.label.key} ${m.value}'),
        <String>[
          'nightSessionHumidity 71%',
          'nightSessionDewPoint 4.1 °C',
          'nightSessionWind 6 km/h',
          'nightSessionAmbient 12.0 °C',
        ],
      );
    });
  });

  group('no link to the host', () {
    test('an unreadable host verdict is unknown, not unsafe', () {
      final reading = nightSafetyReadingFrom(
        WeatherSafetyState.initial().copyWith(hostVerdictUnavailable: true),
      );
      expect(reading.hostUnknown, isTrue);
      expect(reading.safe, isNull);
    });

    test('Conditions says unknown, explains why, and offers no override',
        () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          nightSkyNowProvider.overrideWithValue(_modelSky(4)),
          nightSafetyReadingProvider.overrideWithValue(
            const NightSafetyReading(monitoring: true, hostUnknown: true),
          ),
        ],
      );
      final vm = h.read(nightConditionsProvider);
      expect(vm.verdictUnknown, isTrue);
      expect(vm.safe, isNull);
      expect(
        vm.notes.map((n) => n.key),
        ['nightSkyModelOnly', 'nightWeatherHostUnknown'],
      );
      expect(vm.skyOverride, NightSkyOverride.none);
    });
  });

  group('no weather data under a permissive fail mode', () {
    const passedWithoutData = WeatherSafetyState(
      status: WeatherSafetyStatus.safe,
      actions: WeatherSafetyActions.safe,
      currentAlertLevel: AlertLevel.clear,
      dataSource: SafetyDataSource.unavailable,
    );

    test('a verdict no source reported is no data, not safe', () {
      final reading = nightSafetyReadingFrom(passedWithoutData);
      expect(reading.noData, isTrue);
      expect(reading.safe, isNull);
      expect(reading.decidedBy, WeatherDecisionSource.noData);
    });

    test('fail closed with no data stays unsafe', () {
      final reading = nightSafetyReadingFrom(
        passedWithoutData.copyWith(status: WeatherSafetyStatus.unsafe),
      );
      expect(reading.noData, isFalse);
      expect(reading.safe, isFalse);
    });

    test('Conditions says no data', () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          nightSkyNowProvider.overrideWithValue(_modelSky(4)),
          nightSafetyReadingProvider.overrideWithValue(
            nightSafetyReadingFrom(passedWithoutData),
          ),
        ],
      );
      final vm = h.read(nightConditionsProvider);
      expect(vm.noData, isTrue);
      expect(vm.safe, isNull);
      expect(
          vm.notes.map((n) => n.key), contains('nightWeatherDecidedByNoData'));
    });
  });

  group('guide series', () {
    test('pixels, and a sample missing an axis is dropped', () async {
      final h = await sessionHarness();
      final keep = h.container.listen(nightGuideSamplesProvider, (_, __) {});
      addTearDown(keep.close);
      final keepStats = h.container.listen(guideStatsProvider, (_, __) {});
      addTearDown(keepStats.close);
      final t0 = DateTime(2026, 10, 19, 23, 40);
      h.backend
        ..emitEvent(
          _guideStep(t0, <String, dynamic>{
            'RADistanceRaw': 0.3,
            'DECDistanceRaw': -0.4,
          }),
        )
        // PHD2 sent no Dec distance: not a perfect Dec step.
        ..emitEvent(
          _guideStep(t0.add(const Duration(seconds: 2)), <String, dynamic>{
            'RADistanceRaw': 0.5,
          }),
        )
        ..emitEvent(
          _guideStep(t0.add(const Duration(seconds: 4)), <String, dynamic>{
            'RADistanceRaw': -0.3,
            'DECDistanceRaw': 0.4,
          }),
        );
      await Future<void>.delayed(Duration.zero);

      final vm = h.read(nightGuideSeriesProvider);
      final ra = vm.lines.firstWhere((l) => l.id == NightSeriesId.guideRa);
      final dec = vm.lines.firstWhere((l) => l.id == NightSeriesId.guideDec);
      expect(ra.points.map((p) => p.y), <double>[0.3, -0.3]);
      expect(dec.points.map((p) => p.y), <double>[-0.4, 0.4]);
      expect(dec.points.every((p) => p.y != 0), isTrue);
      expect(
          vm.legend.every((m) =>
              m.value!.endsWith(' px') ||
              m.label.key == 'nightSessionGuideSnr'),
          isTrue);
      final total =
          vm.legend.firstWhere((m) => m.label.key == 'nightSessionGuideRms');
      expect(total.value, '0.50 px');
      // No PHD2 frame reported yet: no SNR, rather than SNR 0.
      expect(
        vm.legend.map((m) => m.label.key),
        isNot(contains('nightSessionGuideSnr')),
      );
    });

    test('with the guider\'s pixel scale the chart reads in arcseconds',
        () async {
      final h = await sessionHarness(overrides: [
        guiderStateProvider.overrideWith(
          (ref) => FixedGuider(
            ref,
            const GuiderState(
              connectionState: DeviceConnectionState.connected,
              deviceName: 'PHD2',
              pixelScaleArcsecPerPixel: 2.0,
            ),
          ),
        ),
      ]);
      final keep = h.container.listen(nightGuideSamplesProvider, (_, __) {});
      addTearDown(keep.close);
      final keepStats = h.container.listen(guideStatsProvider, (_, __) {});
      addTearDown(keepStats.close);
      final t0 = DateTime(2026, 10, 19, 23, 40);
      h.backend
        ..emitEvent(
          _guideStep(t0, <String, dynamic>{
            'RADistanceRaw': 0.3,
            'DECDistanceRaw': -0.4,
          }),
        )
        ..emitEvent(
          _guideStep(t0.add(const Duration(seconds: 2)), <String, dynamic>{
            'RADistanceRaw': -0.3,
            'DECDistanceRaw': 0.4,
          }),
        );
      await Future<void>.delayed(Duration.zero);

      final vm = h.read(nightGuideSeriesProvider);
      final ra = vm.lines.firstWhere((l) => l.id == NightSeriesId.guideRa);
      expect(ra.points.map((p) => p.y), <double>[0.6, -0.6]);
      final total =
          vm.legend.firstWhere((m) => m.label.key == 'nightSessionGuideRms');
      expect(total.value, '1.00″');
      expect(vm.legend.any((m) => m.value!.contains('px')), isFalse);
    });

    test('a zero or missing scale is unknown: pixels', () {
      expect(guideDistanceText(0.5, null), '0.50 px');
      final h = ProviderContainer(overrides: [
        guiderStateProvider.overrideWith(
          (ref) => FixedGuider(
            ref,
            const GuiderState(pixelScaleArcsecPerPixel: 0),
          ),
        ),
      ]);
      addTearDown(h.dispose);
      expect(h.read(guideScaleProvider), isNull);
    });

    test('dither marks land on the guiding chart', () async {
      final h = await sessionHarness();
      final keepSamples =
          h.container.listen(nightGuideSamplesProvider, (_, __) {});
      final keepEvents =
          h.container.listen(nightSessionEventsProvider, (_, __) {});
      addTearDown(keepSamples.close);
      addTearDown(keepEvents.close);
      final t0 = DateTime(2026, 10, 19, 23, 40);
      h.backend
        ..emitEvent(
          _guideStep(t0, <String, dynamic>{
            'RADistanceRaw': 0.1,
            'DECDistanceRaw': 0.1,
          }),
        )
        ..emitEvent(
          SkotiqEvent(
            timestamp:
                t0.add(const Duration(seconds: 3)).millisecondsSinceEpoch,
            severity: EventSeverity.info,
            category: EventCategory.guiding,
            eventType: 'DitherStarted',
            data: const <String, dynamic>{'pixels': 1.5},
          ),
        )
        ..emitEvent(
          _guideStep(t0.add(const Duration(seconds: 6)), <String, dynamic>{
            'RADistanceRaw': 0.9,
            'DECDistanceRaw': -0.8,
          }),
        );
      await Future<void>.delayed(Duration.zero);

      final vm = h.read(nightGuideSeriesProvider);
      expect(vm.markers.single.kind, SeriesMarkerKind.dither);
      expect(vm.markers.single.t, t0.add(const Duration(seconds: 3)));
    });

    test('nothing guided yet: empty lines, no legend', () async {
      final h = await sessionHarness();
      final vm = h.read(nightGuideSeriesProvider);
      expect(vm.isEmpty, isTrue);
      expect(vm.legend, isEmpty);
    });
  });

  group('before you start', () {
    test('PHD2 connected but not looping needs a look, with Loop', () async {
      final h = await sessionHarness(overrides: _readyRig());
      final items = await _checklist(h);
      final guider = _item(items, ChecklistItemId.guider);
      expect(guider.state, ChecklistItemState.attention);
      expect(guider.detail!.key, 'nightSessionCheckGuiderIdle');
      expect(guider.actionLabel!.key, 'nightSessionActionLoop');
      // Loop happens in place, not on another screen.
      expect(guider.destination, isNull);
    });

    test('a looping guider is fine', () async {
      final h = await sessionHarness(
        overrides: _readyRig(phd2: Phd2State.looping),
      );
      final items = await _checklist(h);
      expect(_item(items, ChecklistItemId.guider).state, ChecklistItemState.ok);
    });

    test('no weather source needs a look', () async {
      final h = await sessionHarness(overrides: _readyRig());
      final items = await _checklist(h);
      final weather = _item(items, ChecklistItemId.weather);
      expect(weather.state, ChecklistItemState.attention);
      expect(weather.detail!.key, 'nightSessionCheckWeatherNone');
      expect(weather.actionLabel!.key, 'nightSessionActionAdd');
      expect(AppRoutes.locationOf(weather.destination!),
          '/settings?section=weather-safety');
    });

    test('an unsafe weather reading opens Weather settings', () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          weatherStateProvider.overrideWith(
            (ref) => FixedWeather(
              ref,
              const WeatherState(
                connectionState: DeviceConnectionState.connected,
                humidity: 71,
              ),
            ),
          ),
          nightSafetyReadingProvider.overrideWithValue(
            const NightSafetyReading(monitoring: true, safe: false),
          ),
        ],
      );
      final items = await _checklist(h);
      final weather = _item(items, ChecklistItemId.weather);
      expect(weather.state, ChecklistItemState.attention);
      expect(weather.detail!.key, 'nightSessionCheckWeatherUnsafe');
      expect(weather.actionLabel!.key, 'nightSessionActionSettings');
      expect(AppRoutes.locationOf(weather.destination!),
          '/settings?section=weather-safety');
    });

    test('a device with no safety verdict is not ticked as reporting',
        () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          weatherStateProvider.overrideWith(
            (ref) => FixedWeather(
              ref,
              const WeatherState(
                connectionState: DeviceConnectionState.connected,
              ),
            ),
          ),
          nightSafetyReadingProvider.overrideWithValue(
            const NightSafetyReading(monitoring: true, noData: true),
          ),
        ],
      );
      final items = await _checklist(h);
      final weather = _item(items, ChecklistItemId.weather);
      expect(weather.state, ChecklistItemState.attention);
      expect(weather.detail!.key, 'nightWeatherDecidedByNoData');
    });

    // The mount is polled every 2 s and its coordinates move between polls.
    // Neither Overview block shows them, and each recompute costs a frame.
    test('a mount position poll leaves the checklist and equipment rows alone',
        () async {
      final h = await sessionHarness(overrides: _readyRig());
      await _checklist(h);
      h.read(nightEquipmentProvider);
      var told = 0;
      h.container.listen(nightBeforeYouStartProvider, (_, __) => told++);
      h.container.listen(nightEquipmentProvider, (_, __) => told++);

      final mount = h.container.read(mountStateProvider.notifier);
      for (var i = 0; i < 5; i++) {
        mount.updatePosition(5.0 + i / 1000, 41.2, null, null);
        await Future<void>.delayed(Duration.zero);
        h.read(nightBeforeYouStartProvider);
        h.read(nightEquipmentProvider);
      }
      expect(told, 0);

      mount.setTracking(true);
      await Future<void>.delayed(Duration.zero);
      h.read(nightBeforeYouStartProvider);
      h.read(nightEquipmentProvider);
      expect(told, 2, reason: 'tracking is shown on both, so it tells both');
    });

    test('the board order, and the rest of the rig is ready', () async {
      final h = await sessionHarness(overrides: _readyRig());
      final items = await _checklist(h);
      expect(items.map((i) => i.id), <ChecklistItemId>[
        ChecklistItemId.camera,
        ChecklistItemId.mount,
        ChecklistItemId.guider,
        ChecklistItemId.solver,
        ChecklistItemId.disk,
        ChecklistItemId.weather,
        ChecklistItemId.dawn,
      ]);
      final camera = _item(items, ChecklistItemId.camera);
      expect(camera.state, ChecklistItemState.ok);
      expect(camera.detail!.key, 'nightSessionCheckCameraCooling');
      expect(camera.detail!.params, <String, String>{
        'temp': '−7.4',
        'target': '−10',
      });
      expect(
        _item(items, ChecklistItemId.mount).detail!.key,
        'nightSessionCheckMountIdle',
      );
      expect(
        _item(items, ChecklistItemId.disk).detail!.params['free'],
        '639 GiB',
      );
    });

    test('a capture folder the host does not have blocks, with Choose',
        () async {
      final h = await sessionHarness(
        overrides: [
          ..._readyRig(),
          captureFolderMissingProvider.overrideWithValue(true),
        ],
      );
      final disk = _item(await _checklist(h), ChecklistItemId.disk);
      expect(disk.state, ChecklistItemState.blocked);
      expect(disk.detail!.key, 'nightSessionCheckDiskFolderMissing');
      expect(disk.actionLabel!.key, 'nightSessionActionChoose');
    });

    test('a blank capture folder blocks as no folder, with Choose', () async {
      final h = await sessionHarness(
        overrides: _readyRig(
          settings: AppSettingsState(
            latitude: 42.36,
            longitude: -71.06,
            imageOutputPath: '   ',
          ),
        ),
      );
      final disk = _item(await _checklist(h), ChecklistItemId.disk);
      expect(disk.state, ChecklistItemState.blocked);
      expect(disk.detail!.key, 'nightSessionCheckDiskNoFolder');
      expect(disk.actionLabel!.key, 'nightSessionActionChoose');
    });

    test('the dawn row names the park time the rule uses', () async {
      final h = await sessionHarness(overrides: _readyRig());
      final items = await _checklist(h);
      final dawn = _item(items, ChecklistItemId.dawn);
      final expected = nightDawnParkTime(
        now: DateTime.utc(2026, 10, 19, 22, 36),
        latitude: 42.36,
        longitude: -71.06,
      )!;
      final dawnUtc = AstronomyCalculations.twilightTimesNear(
        instant: DateTime.utc(2026, 10, 19, 16),
        latitudeDeg: 42.36,
        longitudeDeg: -71.06,
      ).astronomicalDawn!;
      expect(
        expected.toUtc(),
        dawnUtc.toUtc().subtract(const Duration(minutes: 30)),
      );
      expect(dawn.state, ChecklistItemState.ok);
      expect(dawn.detail!.key, 'nightSessionCheckDawnPark');
      expect(
        dawn.detail!.params['time'],
        ClockFormat.hm((const SystemClock()).wallClockOf(expected)),
      );
    });

    test('no site: no dawn rule, and the site row asks for one', () async {
      final h = await sessionHarness(
        overrides: _readyRig(
          settings: AppSettingsState(imageOutputPath: _imageOutput),
        ),
      );
      final items = await _checklist(h);
      final dawn = _item(items, ChecklistItemId.dawn);
      expect(dawn.state, ChecklistItemState.attention);
      expect(dawn.detail!.key, 'nightSessionCheckDawnNoSite');
      final site = _item(items, ChecklistItemId.site);
      expect(AppRoutes.locationOf(site.destination!),
          '/settings?section=location');
    });

    test('park before dawn off is stated, with the way to turn it on',
        () async {
      final h = await sessionHarness(
        overrides: _readyRig(
          settings: AppSettingsState(
            latitude: 42.36,
            longitude: -71.06,
            imageOutputPath: _imageOutput,
            parkBeforeDawn: false,
          ),
        ),
      );
      final items = await _checklist(h);
      final dawn = _item(items, ChecklistItemId.dawn);
      expect(dawn.detail!.key, 'nightSessionCheckDawnOff');
      expect(dawn.actionLabel?.key, 'nightSessionActionSettings');
      expect(AppRoutes.locationOf(dawn.destination!),
          '/settings?section=sequencer');
    });

    test('no capture folder blocks the run', () async {
      final h = await sessionHarness(
        overrides: _readyRig(
          settings: const AppSettingsState(latitude: 42.36, longitude: -71.06),
        ),
      );
      final items = await _checklist(h);
      final disk = _item(items, ChecklistItemId.disk);
      expect(disk.state, ChecklistItemState.blocked);
      expect(AppRoutes.locationOf(disk.destination!),
          '/settings?section=files-storage');
    });

    test('a disconnected camera blocks the run', () async {
      final h = await sessionHarness(
        overrides: <Override>[
          ..._readyRig(),
          cameraStateProvider.overrideWith(
            (ref) => FixedCamera(ref, const CameraStateSnapshot()),
          ),
        ],
      );
      final items = await _checklist(h);
      final camera = _item(items, ChecklistItemId.camera);
      expect(camera.state, ChecklistItemState.blocked);
      // Connect connects the profile's devices in place; it does not just
      // open Equipment (qa-night N01).
      expect(camera.connectsProfile, isTrue);
      expect(camera.destination, isNull);
    });
  });

  group('equipment', () {
    test('a stopped guider needs a look while a run is live', () async {
      final h = await sessionHarness(overrides: <Override>[
        ..._readyRig(),
        nightRunPhaseProvider.overrideWithValue(NightRunPhase.running),
      ]);
      final guider = h
          .read(nightEquipmentProvider)
          .firstWhere((r) => r.kind == EquipmentKind.guider);
      expect(guider.status, EquipmentStatus.attention);
    });

    test('an idle guider rests between runs; an absent rotator reads none',
        () async {
      final h = await sessionHarness(overrides: _readyRig());
      final rows = h.read(nightEquipmentProvider);
      final guider = rows.firstWhere((r) => r.kind == EquipmentKind.guider);
      // The pre-run checklist asks for a loop instead.
      expect(guider.status, EquipmentStatus.ok);
      expect(guider.details.first.key, 'nightScopeGuideStopped');
      final rotator = rows.firstWhere((r) => r.kind == EquipmentKind.rotator);
      expect(rotator.status, EquipmentStatus.absent);
      expect(rotator.details, isEmpty);
      final camera = rows.firstWhere((r) => r.kind == EquipmentKind.camera);
      final cooling = camera.details.first;
      expect(cooling.key, 'nightScrCoolingTo');
      expect(cooling.params, <String, String>{
        'temp': '−7.4 °C',
        'target': '−10',
      });
      final mount = rows.firstWhere((r) => r.kind == EquipmentKind.mount);
      expect(
        mount.details.map((d) => d.key),
        <String>['nightSessionMountNotTracking', 'nightSessionPierWest'],
      );
    });
  });

  // A parked mount read "needs a look" before every run, although the run
  // unparks it.
  group('a parked mount before a run', () {
    Override parked() => mountStateProvider.overrideWith(
          (ref) => FixedMount(
            ref,
            const MountState(
              connectionState: DeviceConnectionState.connected,
              deviceName: 'EQ6-R',
              isParked: true,
            ),
          ),
        );

    Override plan(SequenceNode step) => nightPlanTreeProvider.overrideWithValue(
          buildNightPlanTree(
            Sequence.create(
              name: 'Run',
              rootNodeId: 'root',
              nodes: {
                'root': InstructionSetNode(
                  id: 'root',
                  name: 'Run',
                  childIds: const ['step', 'light'],
                ),
                'step': step,
                'light': ExposureNode(
                  id: 'light',
                  parentId: 'root',
                  orderIndex: 1,
                ),
              },
            ),
          ),
        );

    Future<ChecklistItemVm> mountRow(List<Override> more) async {
      final h = await sessionHarness(
        overrides: [..._readyRig(), parked(), ...more],
      );
      return _item(await _checklist(h), ChecklistItemId.mount);
    }

    test('no plan loaded: parked is where it rests', () async {
      final row = await mountRow([
        nightPlanTreeProvider.overrideWithValue(null),
      ]);
      expect(row.state, ChecklistItemState.ok);
      expect(row.detail!.key, 'nightSessionCheckMountParked');
    });

    test('a plan with an Unpark step: fine, the run unparks it', () async {
      final row = await mountRow([
        plan(UnparkNode(id: 'step', parentId: 'root', orderIndex: 0)),
      ]);
      expect(row.state, ChecklistItemState.ok);
      expect(row.detail!.key, 'nightSessionCheckMountParkedUnparks');
    });

    test('a plan that slews: fine, a slew unparks first', () async {
      final row = await mountRow([
        plan(SlewNode(id: 'step', parentId: 'root', orderIndex: 0)),
      ]);
      expect(row.state, ChecklistItemState.ok);
      expect(row.detail!.key, 'nightSessionCheckMountParkedUnparks');
    });

    test('a plan that never moves the mount: it would stay parked', () async {
      final row = await mountRow([
        plan(
          DelayNode(id: 'step', parentId: 'root', orderIndex: 0),
        ),
      ]);
      expect(row.state, ChecklistItemState.attention);
      expect(row.detail!.key, 'nightSessionCheckMountParkedStays');
      // Its fix is on the Mount tab.
      expect(row.actionLabel?.key, 'nightSessionActionUnpark');
    });

    test('a disabled Unpark step does not count', () async {
      final row = await mountRow([
        plan(
          UnparkNode(
            id: 'step',
            parentId: 'root',
            orderIndex: 0,
            isEnabled: false,
          ),
        ),
      ]);
      expect(row.state, ChecklistItemState.attention);
    });
  });

  // The rig, Nov 8 2026: the mount's reads all failed and the row kept
  // saying "tracking · pier E · alt 2.5°" as if current.
  group('stale and failed devices', () {
    test(
        'a connected mount whose reads fail leads with how old its values '
        'are', () async {
      final h = await sessionHarness(overrides: [
        ..._readyRig(),
        mountStateProvider.overrideWith(
          (ref) => FixedMount(
            ref,
            const MountState(
              connectionState: DeviceConnectionState.connected,
              deviceId: 'ascom:NYX',
              deviceName: 'NYX-101',
              sideOfPier: PierSide.east,
              isTracking: true,
              isParked: false,
            ),
          ),
        ),
      ]);
      final reads = h.container.read(deviceReadHealthProvider.notifier);
      reads.recordSuccess(DeviceType.mount, 'ascom:NYX');
      for (var i = 0; i < 2; i++) {
        reads.recordFailure(
          DeviceType.mount,
          'ascom:NYX',
          Exception('Failed to get RA: 0x80040401'),
        );
      }
      final mount = h
          .read(nightEquipmentProvider)
          .firstWhere((r) => r.kind == EquipmentKind.mount);
      expect(mount.status, EquipmentStatus.attention);
      expect(mount.details.first.key, 'nightSessionStale');
      expect(mount.details.first.params['reason'], contains('0x80040401'));
      expect(
        mount.details.skip(1).map((d) => d.key),
        <String>['nightSessionMountTracking', 'nightSessionPierEast'],
        reason: 'the last values stay, behind the stale note',
      );
    });

    test('a camera in error says why', () async {
      final h = await sessionHarness(overrides: [
        ..._readyRig(),
        cameraStateProvider.overrideWith(
          (ref) => FixedCamera(
            ref,
            CameraStateSnapshot(
              connectionState: DeviceConnectionState.error,
              deviceName: 'ZWO ASI1600MM-Cool',
              lastError: DeviceError(
                type: DeviceErrorType.connectionFailed,
                message: 'native:zwo:1 is now ZWO ASI178MM',
                timestamp: DateTime.utc(2026, 11, 8),
              ),
            ),
          ),
        ),
      ]);
      final camera = h
          .read(nightEquipmentProvider)
          .firstWhere((r) => r.kind == EquipmentKind.camera);
      expect(camera.status, EquipmentStatus.fault);
      expect(
        camera.details.map((d) => d.literal),
        contains('native:zwo:1 is now ZWO ASI178MM'),
      );
    });
  });

  // SY-24: with the guider held for the flip, a linked client said only
  // "Guider needs a look, not looping".
  group('guider stop reason', () {
    test('a held guider says why on its row', () async {
      final h = await sessionHarness(overrides: [
        ..._readyRig(),
        guidingStopReasonProvider.overrideWith((ref) => 'tracking_limit_hold'),
        nightRunPhaseProvider.overrideWithValue(NightRunPhase.running),
      ]);
      final guider = h
          .read(nightEquipmentProvider)
          .firstWhere((r) => r.kind == EquipmentKind.guider);
      expect(
        guider.details.first.key,
        'nightScopeGuideHeld_tracking_limit_hold',
      );
    });

    test('every reason the guider names has its own words', () {
      final l10n = SkotiqLocalizations(const Locale('en'));
      for (final reason in GuidingStopReason.values) {
        final text = nightGuideStopReason(reason.wire);
        expect(text.key, 'nightScopeGuideHeld_${reason.wire}');
        expect(l10n.text(text.key), reason.text, reason: reason.wire);
      }
    });

    test('a reason the app has no words for is shown as given', () async {
      final h = await sessionHarness(overrides: [
        ..._readyRig(),
        guidingStopReasonProvider.overrideWith((ref) => 'dome_closing'),
        nightRunPhaseProvider.overrideWithValue(NightRunPhase.running),
      ]);
      final guider = h
          .read(nightEquipmentProvider)
          .firstWhere((r) => r.kind == EquipmentKind.guider);
      expect(guider.details.first.key, 'nightScopeGuideHeldOther');
      expect(guider.details.first.params, {'reason': 'dome_closing'});
    });
  });

  group('log', () {
    // Live, the camera reports progress five times a second while a frame
    // exposes, and the in-memory history keeps 100 events: read from it,
    // a dither vanished from the log within a minute while older autofocus
    // and frame rows stayed above it.
    test('a feed row outlives the event history it came through', () async {
      final h = await sessionHarness();
      final keep = h.container.listen(nightLogProvider, (_, __) {});
      addTearDown(keep.close);
      final history = h.container.read(eventHistoryProvider.notifier);
      var ms = kNight.millisecondsSinceEpoch;
      sk_events.SkotiqEvent event(sk_events.EventPayload payload,
              sk_events.EventCategory category) =>
          sk_events.SkotiqEvent(
            eventId: BigInt.from(ms),
            timestamp: ms += 200,
            severity: sk_events.EventSeverity.info,
            category: category,
            payload: payload,
          );
      history.addEvent(event(
        const sk_events.EventPayload.guiding(
          sk_events.GuidingEvent.ditherStarted(pixels: 1.5),
        ),
        sk_events.EventCategory.guiding,
      ));
      for (var i = 0; i < 150; i++) {
        history.addEvent(event(
          const sk_events.EventPayload.imaging(
            sk_events.ImagingEvent.exposureProgress(
              progress: 0.5,
              remainingSecs: 45,
            ),
          ),
          sk_events.EventCategory.imaging,
        ));
      }
      expect(
        h.read(eventHistoryProvider).any(
              (e) => e.payload is sk_events.EventPayload_Guiding,
            ),
        isFalse,
        reason: 'the history has moved on',
      );
      final log = h.read(nightLogProvider);
      expect(log, hasLength(1), reason: 'progress ticks are not log lines');
      expect(log.single.message.literal, startsWith('Dither'));
    });

    // A linked client's log read "Connected · Rotator · sim_rotator_1" where
    // the host's read the rotator's name (qa-pair QP-02).
    test('a device event names the device, not its id', () async {
      final h = await sessionHarness();
      final keep = h.container.listen(nightLogProvider, (_, __) {});
      addTearDown(keep.close);
      final rotator = h.container.read(rotatorStateProvider.notifier);
      rotator.setConnecting('sim_rotator_1', 'Simulated Rotator');
      rotator.setConnected();
      h.container.read(eventHistoryProvider.notifier).addEvent(
            sk_events.SkotiqEvent(
              eventId: BigInt.one,
              timestamp: kNight.millisecondsSinceEpoch,
              severity: sk_events.EventSeverity.info,
              category: sk_events.EventCategory.equipment,
              payload: const sk_events.EventPayload.equipment(
                sk_events.EquipmentEvent.connected(
                  deviceType: 'Rotator',
                  deviceId: 'sim_rotator_1',
                  deviceName: 'Simulated Rotator',
                ),
              ),
            ),
          );
      await Future<void>.delayed(Duration.zero);
      final line = h.read(nightLogProvider).single.message.literal!;
      expect(line, contains('Simulated Rotator'));
      expect(line, isNot(contains('sim_rotator_1')));
    });

    test('a guiding stop with its reason is one line', () async {
      for (final (reason, words) in [
        ('run_stopped', 'because the run was stopped'),
        ('mount_fault', 'the mount moved on its own'),
      ]) {
        final h = await sessionHarness();
        final keep = h.container.listen(nightLogProvider, (_, __) {});
        addTearDown(keep.close);
        sk_events.SkotiqEvent guiding(int id, sk_events.GuidingEvent event) =>
            sk_events.SkotiqEvent(
              eventId: BigInt.from(id),
              timestamp: kNight.millisecondsSinceEpoch + id * 100,
              severity: sk_events.EventSeverity.info,
              category: sk_events.EventCategory.guiding,
              payload: sk_events.EventPayload.guiding(event),
            );
        final history = h.container.read(eventHistoryProvider.notifier);
        history.addEvent(
            guiding(1, sk_events.GuidingEvent.stopReason(reason: reason)));
        history.addEvent(
            guiding(2, const sk_events.GuidingEvent.guidingStopped()));
        await Future<void>.delayed(Duration.zero);
        final lines = [
          for (final entry in h.read(nightLogProvider)) entry.message.literal,
        ];
        expect(
            lines.where((l) => l!.startsWith('Guiding stopped')), hasLength(1),
            reason: '$lines');
        expect(lines.single, contains(words));
      }
    });

    test('a guiding pause does not hide a stop beside it', () async {
      final h = await sessionHarness();
      final keep = h.container.listen(nightLogProvider, (_, __) {});
      addTearDown(keep.close);
      sk_events.SkotiqEvent guiding(int id, sk_events.GuidingEvent event) =>
          sk_events.SkotiqEvent(
            eventId: BigInt.from(id),
            timestamp: kNight.millisecondsSinceEpoch + id * 100,
            severity: sk_events.EventSeverity.info,
            category: sk_events.EventCategory.guiding,
            payload: sk_events.EventPayload.guiding(event),
          );
      final history = h.container.read(eventHistoryProvider.notifier);
      history.addEvent(guiding(
          1, const sk_events.GuidingEvent.stopReason(reason: 'autofocus')));
      history
          .addEvent(guiding(2, const sk_events.GuidingEvent.guidingStopped()));
      await Future<void>.delayed(Duration.zero);
      final lines = [
        for (final entry in h.read(nightLogProvider)) entry.message.literal,
      ];
      expect(lines, contains('Guiding stopped'), reason: '$lines');
    });

    // The log read "Property changed · Filter Wheel · FilterNames" after
    // every connect.
    test('a device property change is not a line of the log', () async {
      final h = await sessionHarness();
      final keep = h.container.listen(nightLogProvider, (_, __) {});
      addTearDown(keep.close);
      sk_events.SkotiqEvent equipment(int id, sk_events.EquipmentEvent event) =>
          sk_events.SkotiqEvent(
            eventId: BigInt.from(id),
            timestamp: kNight.millisecondsSinceEpoch + id,
            severity: sk_events.EventSeverity.info,
            category: sk_events.EventCategory.equipment,
            payload: sk_events.EventPayload.equipment(event),
          );
      final history = h.container.read(eventHistoryProvider.notifier);
      history.addEvent(
        equipment(
          1,
          const sk_events.EquipmentEvent.connected(
            deviceType: 'Filter Wheel',
            deviceId: 'sim_filterwheel_1',
            deviceName: 'Simulated Filter Wheel',
          ),
        ),
      );
      history.addEvent(
        equipment(
          2,
          const sk_events.EquipmentEvent.propertyChanged(
            deviceType: 'Filter Wheel',
            deviceId: 'sim_filterwheel_1',
            property: 'FilterNames',
            value: 'L,R,G,B',
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(h.read(nightLogFeedEventsProvider), hasLength(1));
      final lines = [
        for (final entry in h.read(nightLogProvider)) entry.message.literal!,
      ];
      expect(lines, hasLength(1));
      expect(lines.single, startsWith('Connected'));
    });

    test('past the cap the oldest lines go, the newest stay', () async {
      final h = await sessionHarness();
      for (var i = 0; i < kNightLogMaxEntries + 5; i++) {
        await h.addFrame(minutes: i, hfr: 2.0);
      }
      final log = await h.settle(nightLogProvider);
      expect(log, hasLength(kNightLogMaxEntries));
      expect(log.first.message.params['n'], '${kNightLogMaxEntries + 5}');
      expect(log.last.message.params['n'], '6');
    });

    test('frames carry their number, filter, verdict and HFR', () async {
      final h = await sessionHarness();
      await h.addFrame(minutes: 0, hfr: 2.10);
      await h.addFrame(minutes: 3, hfr: 3.05, accepted: false);
      final log = await h.settle(nightLogProvider);

      expect(log, hasLength(2));
      expect(log.first.message.key, 'nightSessionLogFrameRejected');
      expect(log.first.tone, MetricGridTone.bad);
      expect(log.first.message.params['n'], '2');
      expect(log.last.message.params, <String, String>{
        'n': '1',
        'filter': ' Ha',
        'hfr': ' · HFR 2.10 px',
        'reason': '',
      });
    });
  });
}
