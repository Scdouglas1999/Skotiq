import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

class _Settings extends AppSettingsNotifier {
  _Settings(this._initial);
  final AppSettingsState _initial;

  @override
  Future<AppSettingsState> build() async => _initial;
}

class _Wheel extends FilterWheelStateNotifier {
  _Wheel(super.ref, int position) {
    setConnecting('wheel-1');
    setConnected(filterNames: const ['L', 'Ha']);
    updatePosition(position);
  }
}

class _History implements FocusHistory {
  _History(this.points);
  final List<FocusHistoryPoint> points;

  @override
  Future<ProfileFocusData?> profileData(String profileId) async =>
      ProfileFocusData(profileId: profileId, dataPoints: points);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Predictive implements PredictiveAfSettingsController {
  _Predictive(this.models);
  final List<FilterFocusModel> models;
  final loadedFor = <int?>[];

  @override
  Future<PredictiveAfSettingsSnapshot> load({int? equipmentProfileId}) async {
    loadedFor.add(equipmentProfileId);
    return PredictiveAfSettingsSnapshot(
      config: const PredictiveAfConfig(),
      models: models,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FilterFocusModel _model(String filter, List<(double, int)> samples) =>
    FilterFocusModel(
      uuid: 'u-$filter',
      equipmentProfileId: 7,
      filterName: filter,
      filterIndex: null,
      slopeStepsPerC: 0,
      focusOffsetRelativeToLum: 0,
      interceptAtReferenceTemp: 0,
      referenceTempCelsius: 0,
      lastTrainedAt: DateTime.utc(2026, 11, 1),
      trainingRunCount: samples.length,
      confidenceScore: 0,
      lastUsedAt: null,
      samples: [
        for (final (t, p) in samples)
          FocusTrainingSample(
            timestampSecs: 0,
            temperatureCelsius: t,
            focusPosition: p,
            hfr: 2.0,
          ),
      ],
      maxTrainingSamples: 50,
      consecutiveBadPredictions: 0,
      accumulatedDriftSteps: 0,
    );

FocusHistoryPoint _point(String? filter, double t, int p) => FocusHistoryPoint(
  timestamp: DateTime.utc(2026, 11, 1),
  temperatureCelsius: t,
  focusPosition: p,
  hfr: 2.0,
  filterName: filter,
);

Future<TemperatureFocusModel?> _read({
  required int wheelPosition,
  required List<FilterFocusModel> autofocus,
  required List<FocusHistoryPoint> manual,
  _Predictive? predictive,
}) async {
  final container = ProviderContainer(
    overrides: [
      appSettingsProvider.overrideWith(
        () => _Settings(
          const AppSettingsState(
            tempCompensation: true,
            tempCoefficient: -12.0,
            tempCompensationMinSteps: 5,
          ),
        ),
      ),
      activeEquipmentProfileProvider.overrideWithValue(
        const EquipmentProfileModel(id: 7, name: 'Rig'),
      ),
      filterWheelStateProvider.overrideWith(
        (ref) => _Wheel(ref, wheelPosition),
      ),
      focusHistoryProvider.overrideWithValue(_History(manual)),
      predictiveAfSettingsControllerProvider.overrideWithValue(
        predictive ?? _Predictive(autofocus),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(appSettingsProvider.future);
  final sub = container.listen(temperatureFocusModelProvider, (_, _) {});
  addTearDown(sub.close);
  return container.read(temperatureFocusModelProvider.future);
}

void main() {
  test(
    'the focuser is moved by the Focuser setting, not the learned line',
    () async {
      final model = await _read(
        wheelPosition: 1,
        autofocus: [
          _model('Ha', [(2.0, 10100), (4.0, 10200), (6.0, 10300)]),
        ],
        manual: const [],
      );

      expect(model!.learned!.slope, closeTo(50, 1e-9));
      expect(model.compensation.stepsPerDegree, -12.0);
      expect(model.compensation.runConfig(), {
        'enabled': true,
        'steps_per_degree': -12.0,
        'min_steps': 5,
      });
    },
  );

  test(
    'the line is fitted from the filter on the wheel: its autofocus outcomes '
    'and its manual points',
    () async {
      final predictive = _Predictive([
        _model('Ha', [(2.0, 10100), (4.0, 10200)]),
        _model('L', [(3.0, 90000), (5.0, 1000), (7.0, 50000)]),
      ]);
      final model = await _read(
        wheelPosition: 1,
        autofocus: const [],
        predictive: predictive,
        manual: [
          _point('Ha', 6.0, 10300),
          _point('L', 8.0, 1),
          _point(null, 9.0, 1),
        ],
      );

      expect(predictive.loadedFor, [7]);
      expect(model!.filterName, 'Ha');
      expect(model.autofocusSamples, 2);
      expect(model.manualPoints, 1);
      expect(model.learned!.points, 3);
      expect(model.learned!.slope, closeTo(50, 1e-9));
    },
  );

  test('fewer than three temperatures fit no line', () async {
    final model = await _read(
      wheelPosition: 0,
      autofocus: [
        _model('L', [(2.0, 10100), (4.0, 10200)]),
      ],
      manual: const [],
    );

    expect(model!.filterName, 'L');
    expect(model.learned, isNull);
    expect(model.compensation.stepsPerDegree, -12.0);
  });
}
