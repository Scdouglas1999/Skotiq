import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/focus_temperature_fit.dart';
import '../services/predictive_af_service.dart';
import '../services/temperature_focus_model.dart';
import 'autofocus_progress_provider.dart';
import 'equipment/filter_wheel_state_provider.dart';
import 'focus_model_profile_data_provider.dart';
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
/// Read again after every autofocus, which may have added an outcome.
final temperatureFocusModelProvider =
    FutureProvider.autoDispose<TemperatureFocusModel?>((ref) async {
      final compensation = ref.watch(temperatureCompensationProvider);
      final profile = ref.watch(activeEquipmentProfileProvider);
      if (compensation == null || profile == null) return null;
      final filterName = ref.watch(
        filterWheelStateProvider.select((s) => s.currentFilterName),
      );
      ref.watch(autofocusOverlayProvider.select((s) => s.result));

      final profileData = await ref.watch(
        focusProfileDataProvider(profile.id.toString()).future,
      );
      final models = filterName == null
          ? const <FilterFocusModel>[]
          : (await ref
                    .watch(predictiveAfSettingsControllerProvider)
                    .load(equipmentProfileId: profile.id))
                .models;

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
