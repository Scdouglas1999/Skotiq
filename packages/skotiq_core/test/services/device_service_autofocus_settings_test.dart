import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/imaging/autofocus_request.dart';
import 'package:skotiq_core/src/backend/disconnected_backend.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/models/equipment/equipment_models.dart';
import 'package:skotiq_core/src/models/imaging/imaging_models.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/equipment_provider.dart';
import 'package:skotiq_core/src/providers/profiles_provider.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';
import 'package:skotiq_core/src/providers/device_service_providers.dart';
import 'package:skotiq_core/src/database/database.dart' as db;
import 'package:skotiq_core/src/providers/predictive_af_service_providers.dart';
import 'package:skotiq_core/src/services/predictive_af_service.dart';

void main() {
  test(
    'autofocus applies active-filter overrides and restores designated filter',
    () async {
      final backend = _AutofocusCaptureBackend();
      final settings = AppSettingsState(
        useFilterFocusOffsets: false,
        afExposureTime: 4,
        afBinning: 1,
        afAutofocusFilterName: 'L',
        afFilterSettingsJson: AutofocusSettings.encodeFilterSettingsJson({
          'R': const FilterAutofocusConfig(
            afExposureTime: 7.5,
            afFilterName: 'L',
            binning: 2,
            gain: 110,
            offset: 25,
          ),
        }),
      );
      final container = _buildContainer(backend, settings);
      addTearDown(container.dispose);
      await container.read(appSettingsProvider.future);
      _seedConnectedEquipment(container);

      final result = await container.read(deviceServiceProvider).runAutofocus();

      expect(result.bestPosition, 12345);
      expect(backend.events, ['filter:0', 'autofocus', 'filter:1']);
      expect(backend.exposureTime, 7.5);
      expect(backend.binning, 2);
      expect(backend.gain, 110);
      expect(backend.offset, 25);
      expect(container.read(filterWheelStateProvider).currentFilterName, 'R');
    },
  );

  test(
    'a manual autofocus trains the model of the filter it measured through',
    () async {
      final database = db.SkotiqDatabase.forTesting(NativeDatabase.memory());
      final service = PredictiveAfService(database);
      addTearDown(() async {
        await service.dispose();
        await database.close();
      });
      final backend = _AutofocusCaptureBackend();
      final container = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _TestBackendNotifier(ref, backend),
          ),
          appSettingsProvider.overrideWith(
            () => _FixedSettingsNotifier(
              const AppSettingsState(
                useFilterFocusOffsets: false,
                afAutofocusFilterName: 'L',
              ),
            ),
          ),
          activeEquipmentProfileProvider.overrideWithValue(null),
          predictiveAfServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(container.dispose);
      await container.read(appSettingsProvider.future);
      _seedConnectedEquipment(container);
      container.read(focuserStateProvider.notifier).updateTemperature(8.5);

      await container.read(deviceServiceProvider).runAutofocus();

      final measured = await service.getModel(
        equipmentProfileId: null,
        filterName: 'L',
      );
      final imaging = await service.getModel(
        equipmentProfileId: null,
        filterName: 'R',
      );
      expect(measured?.samples.single.focusPosition, 12345);
      expect(imaging, isNull);
    },
  );

  test(
    'missing configured autofocus filter fails before hardware starts',
    () async {
      final backend = _AutofocusCaptureBackend();
      final container = _buildContainer(
        backend,
        const AppSettingsState(
          useFilterFocusOffsets: false,
          afAutofocusFilterName: 'Missing',
        ),
      );
      addTearDown(container.dispose);
      await container.read(appSettingsProvider.future);
      _seedConnectedEquipment(container);

      await expectLater(
        container.read(deviceServiceProvider).runAutofocus(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('not present in the connected wheel'),
          ),
        ),
      );
      expect(backend.events, isEmpty);
    },
  );

  test(
    'manual autofocus runs with the operator\'s failure HFR tolerance',
    () async {
      final backend = _AutofocusCaptureBackend();
      final container = _buildContainer(
        backend,
        const AppSettingsState(
          useFilterFocusOffsets: false,
          afFailureHfrToleranceRatio: 2.4,
        ),
      );
      addTearDown(container.dispose);
      await container.read(appSettingsProvider.future);
      _seedConnectedEquipment(container);

      await container.read(deviceServiceProvider).runAutofocus();

      expect(backend.request?.failureHfrToleranceRatio, 2.4);
    },
  );

  group('the request a manual run sends', () {
    test('comes from the saved settings', () async {
      final backend = _AutofocusCaptureBackend();
      final container = _buildContainer(
        backend,
        const AppSettingsState(useFilterFocusOffsets: false),
      );
      addTearDown(container.dispose);
      await container.read(appSettingsProvider.future);
      _seedConnectedEquipment(container);
      await container.read(deviceServiceProvider).runAutofocus();
      expect(backend.request!.toWireJson(), {
        'deviceId': 'focuser-1',
        'cameraId': 'camera-1',
        'exposureTime': 4.0,
        'stepSize': 50,
        'stepsOut': 4,
        'method': 'Star HFR',
        'binning': 1,
        'curveFitting': 'Hyperbolic',
        'numberOfAttempts': 1,
        'exposuresPerPoint': 1,
        'rSquaredThreshold': 0.7,
        'outerCropRatio': 1.0,
        'innerCropRatio': 0.0,
        'useBrightestNStars': 10,
        'focuserSettleTimeMs': 500,
        'backlashCompMethod': 'Overshoot',
        'backlashIn': 0,
        'backlashOut': 0,
        'failureHfrToleranceRatio': 1.6,
      });
    });

    test('is not sent before the settings load', () async {
      final backend = _AutofocusCaptureBackend();
      final container = _buildUnloadedContainer(backend);
      addTearDown(container.dispose);
      _seedConnectedEquipment(container);
      await expectLater(
        container.read(deviceServiceProvider).runAutofocus(),
        throwsA(isA<Exception>()),
      );
      expect(backend.request, isNull);
    });
  });

  test('moving filter-wheel sentinel has no current filter name', () {
    const state = FilterWheelState(
      currentPosition: -1,
      filterNames: ['L', 'R'],
    );
    expect(state.currentFilterName, isNull);
  });
}

ProviderContainer _buildContainer(
  SkotiqBackend backend,
  AppSettingsState settings,
) {
  return ProviderContainer(
    overrides: [
      backendProvider.overrideWith((ref) => _TestBackendNotifier(ref, backend)),
      appSettingsProvider.overrideWith(() => _FixedSettingsNotifier(settings)),
      activeEquipmentProfileProvider.overrideWithValue(null),
    ],
  );
}

void _seedConnectedEquipment(ProviderContainer container) {
  container
      .read(cameraStateProvider.notifier)
      .setConnecting('camera-1', 'Camera');
  container.read(cameraStateProvider.notifier).setConnected();

  container
      .read(focuserStateProvider.notifier)
      .setConnecting('focuser-1', 'Focuser');
  container.read(focuserStateProvider.notifier).setConnected();
  container.read(focuserStateProvider.notifier).updatePosition(12000);

  container
      .read(filterWheelStateProvider.notifier)
      .setConnecting('wheel-1', 'Wheel');
  container
      .read(filterWheelStateProvider.notifier)
      .setConnected(filterNames: ['L', 'R']);
  container.read(filterWheelStateProvider.notifier).updatePosition(1);
}

ProviderContainer _buildUnloadedContainer(SkotiqBackend backend) {
  return ProviderContainer(
    overrides: [
      backendProvider.overrideWith((ref) => _TestBackendNotifier(ref, backend)),
      appSettingsProvider.overrideWith(_UnloadedSettingsNotifier.new),
      activeEquipmentProfileProvider.overrideWithValue(null),
    ],
  );
}

/// Settings that are still being read from the database.
class _UnloadedSettingsNotifier extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() => Completer<AppSettingsState>().future;
}

class _FixedSettingsNotifier extends AppSettingsNotifier {
  _FixedSettingsNotifier(this.settings);

  final AppSettingsState settings;

  @override
  Future<AppSettingsState> build() async => settings;
}

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

class _AutofocusCaptureBackend extends DisconnectedBackend {
  final List<String> events = [];
  int filterPosition = 1;
  double? exposureTime;
  int? stepSize;
  int? binning;
  int? gain;
  int? offset;
  String? curveFitting;
  int? numberOfAttempts;
  AutofocusRequest? request;

  @override
  Future<void> filterWheelSetPosition(String deviceId, int position) async {
    events.add('filter:$position');
    filterPosition = position;
  }

  @override
  Future<FilterWheelStatus> getFilterWheelStatus(String deviceId) async {
    return FilterWheelStatus(
      connected: true,
      position: filterPosition,
      moving: false,
      filterCount: 2,
      filterNames: const ['L', 'R'],
    );
  }

  @override
  Future<AutofocusResult> autofocusStart(AutofocusRequest request) async {
    events.add('autofocus');
    this.request = request;
    exposureTime = request.exposureTime;
    stepSize = request.stepSize;
    binning = request.binning;
    gain = request.gain;
    offset = request.offset;
    curveFitting = request.curveFitting;
    numberOfAttempts = request.numberOfAttempts;
    return const AutofocusResult(
      bestPosition: 12345,
      bestHfr: 1.8,
      focusData: [],
      method: 'Hyperbolic',
      timestamp: 1,
      curveFitQuality: 0.95,
      backlashApplied: true,
    );
  }
}
