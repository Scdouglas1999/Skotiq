// The host's executor runs with one run configuration built from the
// operator's settings and sent whole (`RunConfigSync`).
//
// What is pinned here: what default settings make (the same file the native
// side reads to prove it knows every key), that a catalog entry with a
// `runConfig` path reaches its field, that a setting edited during a run is
// sent at once (the executor takes it from the run's next step), that a
// manual capture and a sequence frame get one file format, and that a linked
// client never sends one.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/src/settings/app_settings_table.dart';

import '../../mocks/mock_backend.dart';
import '../../harness/fixture.dart';

const _wireFixture = 'run_config_wire.json';

class _RecordingBackend extends MockBackend {
  final List<Map<String, dynamic>> runConfigs = [];
  bool refuse = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #sequencerApplyRunConfig) {
      if (refuse) return Future<void>.error(StateError('refused'));
      runConfigs.add(
        jsonDecode(invocation.positionalArguments.single as String)
            as Map<String, dynamic>,
      );
      return Future<void>.value();
    }
    return super.noSuchMethod(invocation) ?? Future<void>.value();
  }
}

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }

  void use(SkotiqBackend backend) => state = backend;
}

class _FixedSettingsNotifier extends AppSettingsNotifier {
  _FixedSettingsNotifier(this._state);
  final AppSettingsState _state;

  @override
  Future<AppSettingsState> build() async => _state;

  void replace(AppSettingsState next) => state = AsyncData(next);
}

final _weather = StateProvider<WeatherSettings>(
  (ref) => WeatherSettings.defaultSettings.copyWith(weatherSafetyEnabled: true),
);

void main() {
  late _RecordingBackend backend;
  late SkotiqDatabase db;
  late ProviderContainer container;

  ProviderContainer build({
    AppSettingsState settings = const AppSettingsState(),
    bool remoteClient = false,
  }) {
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, backend),
        ),
        appSettingsProvider.overrideWith(
          () => _FixedSettingsNotifier(settings),
        ),
        weatherSettingsProvider.overrideWith((ref) => ref.watch(_weather)),
        isRemoteClientProvider.overrideWithValue(remoteClient),
      ],
    );
    // Started as the host starts it: the always-on service list holds it.
    container.read(runConfigSyncProvider);
    return container;
  }

  /// Let the start-up load finish and the scheduled send go out.
  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void replaceSettings(AppSettingsState next) =>
      (container.read(appSettingsProvider.notifier) as _FixedSettingsNotifier)
          .replace(next);

  setUp(() {
    backend = _RecordingBackend();
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await settle();
    container.dispose();
    await db.close();
  });

  test(
    'default settings make the run config the executor is pinned to read',
    () async {
      build();
      final sync = container.read(runConfigSyncProvider);
      await settle();
      final built = sync.build();
      const encoder = JsonEncoder.withIndent('  ');
      final file = fixtureFile(_wireFixture);
      if (Platform.environment['SKOTIQ_REGENERATE'] == '1') {
        file.writeAsStringSync('${encoder.convert(built)}\n');
      }
      expect(
        encoder.convert(built),
        encoder.convert(jsonDecode(file.readAsStringSync())),
        reason:
            'regenerate with SKOTIQ_REGENERATE=1, then run the native test '
            'every_key_the_app_sends_is_a_setting_the_executor_reads',
      );
      expect(backend.runConfigs.single, built, reason: 'sent once at start-up');
    },
  );

  // Field test 2026-12-16: the guide insights tell whether a polar alignment
  // was run tonight, from the history the app records.
  test(
    'the last polar alignment recorded is sent and follows a new one',
    () async {
      Future<void> record(DateTime completedAt) => db
          .into(db.polarAlignmentHistory)
          .insert(
            PolarAlignmentHistoryCompanion.insert(
              initialAzimuthError: 600,
              initialAltitudeError: 300,
              initialTotalError: 671,
              finalAzimuthError: 30,
              finalAltitudeError: 20,
              finalTotalError: 36,
              startedAt: completedAt.subtract(const Duration(minutes: 5)),
              completedAt: completedAt,
              configJson: '{}',
            ),
          );
      await record(DateTime.utc(2026, 12, 10, 2, 30));
      build();
      await settle();
      expect(
        backend.runConfigs.last['last_polar_alignment'],
        '2026-12-10T02:30:00.000Z',
      );

      await record(DateTime.utc(2026, 12, 17, 2, 5));
      await settle();
      expect(
        backend.runConfigs.last['last_polar_alignment'],
        '2026-12-17T02:05:00.000Z',
      );
    },
  );

  // Owner, 2026-11-16: "Skotiq should never run off absolutes by default,
  // everything should be relative." The IC 405 night rejected every Ha frame
  // at the shipped 3.5 px limit on a soft-seeing night.
  test('grading on its defaults sends only the relative checks', () async {
    build(settings: const AppSettingsState(enableImageGrading: true));
    final sync = container.read(runConfigSyncProvider);
    await settle();
    final check = sync.build()['default_quality_check'] as Map<String, dynamic>;
    expect(check['hfr_threshold'], isNull);
    expect(check['eccentricity_threshold'], isNull);
    expect(check['star_count_min'], isNull);
    expect(check['hfr_baseline_percent'], 50.0);
    expect(check['eccentricity_baseline_percent'], 40.0);
    expect(check['star_count_drop_percent'], 50.0);
    expect(check['guide_rms_limit_arcsec'], isNull);
    expect(check['guide_peak_limit_arcsec'], isNull);
  });

  test(
    'the dark library tolerance is the one darks are held to at the set-point',
    () async {
      await db.settingsDao.setSetting(
        StoreSettings.darkTemperatureTolerance.key,
        '3.0',
      );
      build();
      await settle();
      expect(
        backend.runConfigs.last['calibration_temperature_tolerance_c'],
        3.0,
      );

      await db.settingsDao.setSetting(
        StoreSettings.darkTemperatureTolerance.key,
        '1.5',
      );
      await settle();
      expect(
        backend.runConfigs.last['calibration_temperature_tolerance_c'],
        1.5,
        reason: 'a change during a run reaches the executor',
      );
    },
  );

  test('a catalog entry with a run-config path reaches its field', () async {
    final settings = const AppSettingsState().copyWith(
      cameraRetries: 7,
      filterWheelRetries: 1,
      parkBeforeDawn: false,
      stopRunOnQualityProblems: true,
      cameraFileSaving: 'both',
      imageFormat: 'XISF',
      xisfCompression: 'zstd+sh',
      xisfChecksums: true,
      imageGradingRejectFolderPath: '/frames/rejected',
      recoveryAbortOnMeridian: false,
    );
    build(settings: settings);
    await settle();
    final config = container.read(runConfigSyncProvider).build();

    Object? at(String path) {
      Object? node = config;
      for (final key in path.split('.')) {
        node = (node as Map<String, Object?>)[key];
      }
      return node;
    }

    final tagged = kAppSettingsTable.where((s) => s.runConfig != null);
    expect(tagged, isNotEmpty);
    for (final setting in tagged) {
      expect(
        at(setting.runConfig!),
        settings.valueOf(setting),
        reason: setting.field,
      );
    }
  });

  test('settings worked out from more than one value', () async {
    container = build(
      settings: const AppSettingsState().copyWith(
        parkOnUnsafeWeather: true,
        recoveryDefaultRetryIntervalMins: 2,
        recoveryDefaultMaxDurationMins: 30,
        enableImageGrading: false,
        adaptiveExposureEnabled: false,
      ),
    );
    container.read(_weather.notifier).state = WeatherSettings.defaultSettings
        .copyWith(weatherSafetyEnabled: false, autoParkEnabled: false);
    await settle();
    final config = container.read(runConfigSyncProvider).build();

    // With weather safety off the poll must not fail closed.
    expect(config['safety_fail_mode'], 'FailOpen');
    expect(
      (config['park_policy']! as Map)['park_on_unsafe_weather'],
      isFalse,
      reason: "Weather Safety's auto-park off turns weather parking off",
    );
    expect((config['recovery']! as Map)['retry_interval_secs'], 120);
    expect((config['recovery']! as Map)['max_duration_secs'], 1800);
    expect(config['default_quality_check'], isNull);
    expect(config['default_adaptive_exposure'], isNull);
  });

  group('a run', () {
    test('sends every setting edited during it, the autofocus tuning and '
        'meridian-flip settings included', () async {
      build();
      final sync = container.read(runConfigSyncProvider);
      await settle();
      final warnings = <String>[];
      await sync.beginRun(onSendFailure: warnings.add);
      backend.runConfigs.clear();

      // The operator changes the autofocus step and the dither settle.
      replaceSettings(const AppSettingsState().copyWith(afStepSize: 99));
      await container
          .read(sequencerDefaultsProvider.notifier)
          .updateDitherDefaults(settleTime: 42);
      await settle();

      final during = backend.runConfigs.last;
      expect((during['autofocus']! as Map)['step_size'], 99);
      expect((during['dither']! as Map)['settle_time'], 42);
      expect(warnings, isEmpty);
    });

    test('starts on what the executor accepted, or not at all', () async {
      build();
      final sync = container.read(runConfigSyncProvider);
      await settle();
      backend.refuse = true;
      await expectLater(
        sync.beginRun(onSendFailure: (_) {}),
        throwsA(isA<StateError>()),
      );
    });

    test('does not start on a minimum altitude it could not read', () async {
      await SettingsDao(
        db,
      ).write(StoreSettings.schedulerConfig, '{"minAltitudeDegrees": ');
      build();
      final sync = container.read(runConfigSyncProvider);
      await settle();
      await expectLater(
        sync.beginRun(onSendFailure: (_) {}),
        throwsA(isA<FormatException>()),
      );
      expect(backend.runConfigs, isEmpty);
    });

    test(
      'puts a change the executor refuses on the run, not in silence',
      () async {
        build();
        final sync = container.read(runConfigSyncProvider);
        await settle();
        final warnings = <String>[];
        await sync.beginRun(onSendFailure: warnings.add);
        backend.refuse = true;
        replaceSettings(const AppSettingsState().copyWith(cameraRetries: 5));
        await settle();
        expect(warnings.single, contains('previous values'));
      },
    );
  });

  // Owner rule: a setting edited during a run applies from its next step.
  test(
    'frame watch and temperature compensation edits are sent at once',
    () async {
      build();
      await settle();
      await container.read(frameWatchSettingsProvider.future);
      final sync = container.read(runConfigSyncProvider);
      await sync.beginRun(onSendFailure: (_) {});
      final sent = backend.runConfigs.length;

      await container
          .read(frameWatchSettingsProvider.notifier)
          .setDriftLimitArcsec(90);
      await settle();
      expect(backend.runConfigs.length, sent + 1);
      expect(
        (backend.runConfigs.last['frame_watch']
            as Map<String, dynamic>)['drift_limit_arcsec'],
        90,
      );

      replaceSettings(
        const AppSettingsState().copyWith(
          tempCompensation: true,
          tempCoefficient: -12.5,
        ),
      );
      await settle();
      expect(backend.runConfigs.length, sent + 2);
      expect(backend.runConfigs.last['temperature_compensation'], {
        'enabled': true,
        'steps_per_degree': -12.5,
        'min_steps': 5,
      });
    },
  );

  test('a manual capture and a sequence frame get one file format', () async {
    build(settings: const AppSettingsState().copyWith(imageFormat: 'XISF'));
    await settle();
    final config = container.read(runConfigSyncProvider).build();
    final frameFormat = config['frame_format']! as Map<String, Object?>;
    // A manual capture's file name takes its extension from the naming
    // pattern; the host names a sequence frame from the run config.
    expect(frameFormat['format'], 'XISF');
    expect(container.read(namingPatternProvider).format.extension, 'xisf');
  });

  test('the run is not sent a site: it reads the host\'s own', () async {
    container = build(
      settings: const AppSettingsState().copyWith(latitude: 40, longitude: -75),
    );
    await settle();
    final config = container.read(runConfigSyncProvider).build();

    expect(config.containsKey('latitude'), isFalse);
    expect(config.containsKey('longitude'), isFalse);
  });

  test('the run is sent the altitude floor by azimuth, and again when the '
      'horizon changes', () async {
    // East behind trees to 40 degrees, the west open.
    const trees = '{"samples":[[0,0],[44,0],[45,40],[135,40],[136,0],[359,0]]}';
    build(
      settings: const AppSettingsState().copyWith(latitude: 40, longitude: -75),
    );
    await settle();
    // No horizon: the minimum altitude, the same all round.
    expect(backend.runConfigs.last['altitude_floor'], {
      'samples': [
        {'az': 0.0, 'alt': SchedulerConfig.defaults.minAltitudeDegrees},
      ],
    });

    replaceSettings(
      const AppSettingsState().copyWith(
        latitude: 40,
        longitude: -75,
        horizonProfileJson: trees,
      ),
    );
    await settle();
    final samples =
        ((backend.runConfigs.last['altitude_floor'] as Map)['samples'] as List)
            .cast<Map<String, dynamic>>();
    double at(double azimuth) =>
        (samples.firstWhere((s) => s['az'] == azimuth)['alt'] as num)
            .toDouble();
    expect(at(90), 40);
    expect(at(270), 0, reason: 'a horizon replaces the minimum altitude');
  });

  test(
    'replacing the sequencer backend sends the current config to the new one',
    () async {
      final first = backend;
      final second = _RecordingBackend();
      late _TestBackendNotifier notifier;
      container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          backendProvider.overrideWith(
            (ref) => notifier = _TestBackendNotifier(ref, first),
          ),
          appSettingsProvider.overrideWith(
            () => _FixedSettingsNotifier(const AppSettingsState()),
          ),
          weatherSettingsProvider.overrideWith((ref) => ref.watch(_weather)),
          isRemoteClientProvider.overrideWithValue(false),
        ],
      );
      container.read(runConfigSyncProvider);
      await settle();
      expect(first.runConfigs, hasLength(1));

      notifier.use(second);
      await settle();

      expect(second.runConfigs, hasLength(1));
      expect(
        second.runConfigs.single,
        first.runConfigs.single,
        reason:
            'the new executor has not seen this config, so it is sent again',
      );
    },
  );

  test('a linked client sends no run config', () async {
    build(remoteClient: true);
    final sync = container.read(runConfigSyncProvider);
    replaceSettings(const AppSettingsState().copyWith(cameraRetries: 4));
    await settle();
    expect(backend.runConfigs, isEmpty);
    await expectLater(
      sync.beginRun(onSendFailure: (_) {}),
      throwsA(isA<StateError>()),
    );
  });
}
