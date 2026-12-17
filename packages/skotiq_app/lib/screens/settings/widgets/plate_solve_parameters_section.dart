import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart'
    show AppSettingDefs, PlateSolvingRows;

import '../../../widgets/help/field_help_copy.dart';
import 'settings_widgets.dart';

/// Shared "Solve parameters" editor — timeout, search radius, blind-solve, and
/// the centering mount sync.
///
/// Single source of truth for these runtime knobs so the in-shell
/// Settings → Plate Solving section and the dedicated `/settings/plate-solving`
/// screen never diverge. All persist through [AppSettingsNotifier]
/// (`plate_solve_timeout` / `plate_solve_search_radius` / `blind_solve` /
/// `centering_sync_mount`); the desktop solve path honors them via
/// `PlateSolveService.solveWithFallback` and the headless handlers read them
/// directly.
class PlateSolveParametersSection extends ConsumerStatefulWidget {
  const PlateSolveParametersSection({super.key});

  @override
  ConsumerState<PlateSolveParametersSection> createState() =>
      _PlateSolveParametersSectionState();
}

class _PlateSolveParametersSectionState
    extends ConsumerState<PlateSolveParametersSection> {
  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(appSettingsProvider);

    return settingsAsync.when(
      loading: () => SettingsSection(
        title: PlateSolvingRows.solveParameters.title,
        children: [
          SettingRow(
            title: PlateSolvingRows.loading.title,
            subtitle: PlateSolvingRows.loading.subtitle,
            trailing: const SizedBox.shrink(),
          ),
        ],
      ),
      error: (error, _) => SettingsSection(
        title: PlateSolvingRows.solveParameters.title,
        children: [
          SettingRow(
            title: PlateSolvingRows.failedLoadSolveParameters.title,
            subtitle: userFacingError(error),
            trailing: const SizedBox.shrink(),
          ),
        ],
      ),
      data: (settings) {
        final authority = ref.watch(backendProvider);
        return SettingsSection(
          title: PlateSolvingRows.solveParameters.title,
          children: [
            SettingRow(
              title: PlateSolvingRows.timeout.title,
              subtitle: PlateSolvingRows.timeout.subtitle,
              trailing: SettingsNumberInput.of(
                AppSettingDefs.plateSolveTimeout,
                settings: settings,
                authorityKey: authority,
                suffix: 'sec',
              ),
            ),
            SettingRow(
              title: PlateSolvingRows.searchRadius.title,
              helpId: FieldHelpId.plateSolverSearchRadius,
              subtitle: PlateSolvingRows.searchRadius.subtitle,
              trailing: SettingsNumberInput.of(
                AppSettingDefs.plateSolveSearchRadius,
                settings: settings,
                authorityKey: authority,
                suffix: '°',
                decimals: 1,
              ),
            ),
            SettingRow(
              title: PlateSolvingRows.blindSolve.title,
              subtitle: PlateSolvingRows.blindSolve.subtitle,
              trailing: SettingsSwitch(
                value: settings.blindSolve,
                onChanged: (value) {
                  return ref
                      .read(appSettingsProvider.notifier)
                      .setBlindSolve(value);
                },
              ),
            ),
            SettingRow(
              title: PlateSolvingRows.syncMountWhenCentering.title,
              subtitle: PlateSolvingRows.syncMountWhenCentering.subtitle,
              trailing: SettingsSwitch(
                value: settings.centeringSyncMount,
                onChanged: (value) {
                  return ref
                      .read(appSettingsProvider.notifier)
                      .setCenteringSyncMount(value);
                },
              ),
            ),
            SettingRow(
              title: PlateSolvingRows.centeringTolerance.title,
              subtitle: PlateSolvingRows.centeringTolerance.subtitle,
              trailing: SettingsNumberInput.of(
                AppSettingDefs.centeringToleranceArcsec,
                key: const ValueKey('centering-tolerance'),
                settings: settings,
                authorityKey: authority,
                suffix: 'arcsec',
                decimals: 1,
              ),
            ),
            SettingRow(
              title: PlateSolvingRows.centeringCloseEnough.title,
              subtitle: PlateSolvingRows.centeringCloseEnough.subtitle,
              trailing: SettingsNumberInput.of(
                AppSettingDefs.centeringCloseEnoughMultiple,
                key: const ValueKey('centering-close-enough'),
                settings: settings,
                authorityKey: authority,
                suffix: '×',
                decimals: 1,
              ),
            ),
          ],
        );
      },
    );
  }
}
