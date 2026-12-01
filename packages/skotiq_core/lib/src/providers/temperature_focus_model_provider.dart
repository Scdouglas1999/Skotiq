import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/bridge_event_codec.dart';
import '../backend/bridge_events.dart' show EquipmentEvent_PropertyChanged;
import '../backend/remote_host.dart';
import '../backend/roles/diagnostics_backend.dart';
import '../services/focus_temperature_fit.dart';
import '../services/predictive_af_service.dart';
import '../services/temperature_focus_model.dart';
import 'autofocus_progress_provider.dart';
import 'backend_provider.dart';
import 'equipment/filter_wheel_state_provider.dart';
import 'equipment/focuser_state_provider.dart';
import 'focus_model_profile_data_provider.dart';
import 'logging_service_provider.dart';
import 'predictive_af_service_providers.dart';
import 'profiles_provider.dart' show activeEquipmentProfileProvider;
import 'settings_provider.dart';

/// The compensation both compensators apply, once the settings have loaded.
final temperatureCompensationProvider = Provider<TemperatureCompensation?>((
  ref,
) {
  final settings = ref.watch(appSettingsProvider).valueOrNull;
  return settings == null ? null : TemperatureCompensation.of(settings);
});

/// The temperature focus model of the active equipment profile and the
/// filter on the wheel, from the imaging host's autofocus outcomes and
/// manual points. Null until the settings have loaded or with no profile.
///
/// Read again after every recorded outcome and every autofocus result, which
/// on a linked client is how a host's new outcome shows.
final temperatureFocusModelProvider =
    FutureProvider.autoDispose<TemperatureFocusModel?>((ref) async {
      final compensation = ref.watch(temperatureCompensationProvider);
      final profile = ref.watch(activeEquipmentProfileProvider);
      if (compensation == null || profile == null) return null;
      final filterName = ref.watch(
        filterWheelStateProvider.select((s) => s.currentFilterName),
      );
      ref.watch(autofocusOutcomesRecordedProvider);
      ref.watch(autofocusOverlayProvider.select((s) => s.result));
      final autofocusModels = ref.watch(predictiveAfSettingsControllerProvider);
      final manualPoints = ref.watch(
        focusProfileDataProvider(profile.id.toString()).future,
      );

      final profileData = await manualPoints;
      final models = filterName == null
          ? const <FilterFocusModel>[]
          : (await autofocusModels.load(equipmentProfileId: profile.id)).models;

      return TemperatureFocusModel.fit(
        filterName: filterName,
        compensation: compensation,
        autofocus: [
          for (final model in models)
            if (model.filterName == filterName)
              for (final s in model.samples)
                (
                  temperatureCelsius: s.temperatureCelsius,
                  focusPosition: s.focusPosition,
                  hfr: s.hfr,
                ),
        ],
        manual: <FocusSample>[
          for (final p in profileData?.dataPoints ?? const [])
            if (p.filterName == filterName)
              (
                temperatureCelsius: p.temperatureCelsius,
                focusPosition: p.focusPosition,
                hfr: p.hfr,
              ),
        ],
      );
    });

/// A focus a run's autofocus found, as its `AutofocusFinished` event reports
/// it. Null for any other outcome, for a sweep outside a run (the one who
/// started it records it), or without the filter it was measured through.
({String filterName, int position, double hfr, double? temperatureCelsius})?
runAutofocusOutcome(String value) {
  final Object? decoded;
  try {
    decoded = jsonDecode(value);
  } on FormatException {
    return null;
  }
  if (decoded case {
    'status': 'Success',
    'in_run': true,
    'result':
        {
          'best_position': final int position,
          'best_hfr': final num hfr,
          'filter_name': final String filterName,
        } &&
        final Map<String, dynamic> result,
  }) {
    return (
      filterName: filterName,
      position: position,
      hfr: hfr.toDouble(),
      temperatureCelsius: (result['temperature_celsius'] as num?)?.toDouble(),
    );
  }
  return null;
}

/// Records every focus a run's autofocus finds into its filter's autofocus
/// model, as the autofocus panel records the sweeps it runs, so unattended
/// nights train the temperature focus model too.
final runAutofocusOutcomeRecorderProvider = Provider<void>((ref) {
  StreamSubscription<Object?>? subscription;
  void bind(DiagnosticsBackend backend) {
    unawaited(subscription?.cancel());
    subscription = backend.eventStream.listen((event) {
      if (equipmentEventOf(event) case EquipmentEvent_PropertyChanged(
        property: 'AutofocusFinished',
        :final value,
      )) {
        final outcome = runAutofocusOutcome(value);
        if (outcome != null) unawaited(_record(ref, outcome));
      }
    });
  }

  bind(ref.read(diagnosticsBackendProvider));
  ref.listen<DiagnosticsBackend>(diagnosticsBackendProvider, (_, next) {
    bind(next);
  });
  ref.onDispose(() => unawaited(subscription?.cancel()));
});

Future<void> _record(
  Ref ref,
  ({String filterName, int position, double hfr, double? temperatureCelsius})
  outcome,
) async {
  // A linked window's backend is another machine's rig; that host records
  // its own outcomes.
  if (ref.read(backendProvider).hostPlace.isLinked) return;
  final logger = ref.read(loggingServiceProvider);
  final temperature =
      outcome.temperatureCelsius ?? ref.read(focuserStateProvider).temperature;
  if (temperature == null) {
    logger.info(
      'A run autofocus on "${outcome.filterName}" found focus at '
      '${outcome.position} with no focuser temperature; not recorded.',
      source: 'TemperatureFocusModel',
    );
    return;
  }
  try {
    await ref
        .read(predictiveAfServiceProvider)
        .recordAutofocusOutcome(
          equipmentProfileId: ref.read(activeEquipmentProfileProvider)?.id,
          filterName: outcome.filterName,
          temperatureCelsius: temperature,
          focusPosition: outcome.position,
          hfr: outcome.hfr,
        );
    ref.read(autofocusOutcomesRecordedProvider.notifier).state++;
  } catch (e) {
    logger.warning(
      'A run autofocus on "${outcome.filterName}" could not be recorded: $e',
      source: 'TemperatureFocusModel',
    );
  }
}
