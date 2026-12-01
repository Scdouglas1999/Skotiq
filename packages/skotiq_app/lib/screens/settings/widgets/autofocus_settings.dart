import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../widgets/device_lists.dart';
import 'settings_widgets.dart';
part 'autofocus_settings/filter_settings_row.dart';
part 'autofocus_settings/filter_settings_mobile_card.dart';

part 'autofocus_settings/filter_settings_builders.dart';

/// What a failed autofocus does, stated where its one remaining setting
/// lives. There is no failure action to choose: a failed autofocus never
/// parks the mount or ends the run (owner decision 2026-10-06).
const String kAfFailureToleranceSubtitle =
    'A failed autofocus never parks or ends the run: the focuser goes back '
    'where it was, you get a notification, and imaging continues. Frames '
    'within this multiple of your good HFR are reported as usable. '
    '0 = don\u2019t judge the frames';

class AutofocusSettingsPage extends ConsumerStatefulWidget {
  const AutofocusSettingsPage({
    super.key,
  });

  @override
  ConsumerState<AutofocusSettingsPage> createState() =>
      _AutofocusSettingsState();
}

typedef _AfField<T> = SettingField<AppSettingsState, T>;

AppSettingsNotifier _afNotifier(WidgetRef ref) =>
    ref.read(appSettingsProvider.notifier);

_AfField<int> _afInt({
  required String title,
  required int Function(AppSettingsState s) read,
  required FutureOr<void> Function(AppSettingsNotifier n, int v) write,
  required int min,
  required int max,
  String unit = '',
}) =>
    _AfField<int>(
      label: title,
      read: read,
      write: (ref, value) => write(_afNotifier(ref), value),
      codec: IntCodec(min: min, max: max, unit: unit),
    );

_AfField<double> _afNumber({
  required String title,
  required double Function(AppSettingsState s) read,
  required FutureOr<void> Function(AppSettingsNotifier n, double v) write,
  required double min,
  required double max,
  required int decimals,
  String unit = '',
}) =>
    _AfField<double>(
      label: title,
      read: read,
      write: (ref, value) => write(_afNotifier(ref), value),
      codec: NumberCodec(min: min, max: max, decimals: decimals, unit: unit),
    );

_AfField<bool> _afToggle({
  required String title,
  required bool Function(AppSettingsState s) read,
  required FutureOr<void> Function(AppSettingsNotifier n, bool v) write,
}) =>
    _AfField<bool>(
      label: title,
      read: read,
      write: (ref, value) => write(_afNotifier(ref), value),
    );

_AfField<String> _afChoice({
  required String title,
  required String Function(AppSettingsState s) read,
  required FutureOr<void> Function(AppSettingsNotifier n, String v) write,
  required List<String> choices,
}) =>
    _AfField<String>(
      label: title,
      read: read,
      write: (ref, value) => write(_afNotifier(ref), value),
      choices: choices,
      choiceLabel: (value) => value,
    );

/// One row of the Behavior group: the setting plus how the row presents it.
/// The desktop two-column layout and the phone list are both built from
/// [_afBehaviorRows], so a bound or a label exists once.
class _AfRow<T> {
  const _AfRow(
    this.icon,
    this.field, {
    this.subtitle,
    this.rightColumn = false,
    this.width,
  });

  final IconData icon;
  final _AfField<T> field;
  final String? subtitle;

  /// Which of the two desktop columns the row sits in.
  final bool rightColumn;

  final double? width;

  Widget control(AppSettingsState settings) =>
      SettingsField<AppSettingsState, T>(
        field: field,
        state: settings,
        width: width,
      );
}

/// The Behavior rows, in phone order. Desktop keeps this order within each
/// column.
final List<_AfRow<Object?>> _afBehaviorRows = [
  _AfRow<bool>(
    LucideIcons.filter,
    _afToggle(
      title: AutofocusRows.useFilterOffsets.title,
      read: (s) => s.useFilterFocusOffsets,
      write: (n, v) => n.setUseFilterFocusOffsets(v),
    ),
    subtitle: AutofocusRows.useFilterOffsets.subtitle,
  ),
  _AfRow<int>(
    LucideIcons.arrowUpDown,
    _afInt(
      title: AutofocusRows.initialOffsetSteps.title,
      read: (s) => s.afInitialOffsetSteps,
      write: (n, v) => n.setAfInitialOffsetSteps(v),
      min: 1,
      max: 20,
    ),
    subtitle: AutofocusRows.initialOffsetSteps.subtitle,
  ),
  _AfRow<String>(
    LucideIcons.activity,
    _afChoice(
      title: AutofocusRows.autofocusMethod.title,
      read: (s) => s.afMethod,
      write: (n, v) => n.setAfMethod(v),
      choices: const ['Star HFR'],
    ),
  ),
  _AfRow<String>(
    LucideIcons.trendingUp,
    _afChoice(
      title: AutofocusRows.curveFittingStrategy.title,
      read: (s) => s.afCurveFitting,
      write: (n, v) => n.setAfCurveFitting(v),
      choices: AutofocusSettings.curveFittingOptions,
    ),
    width: 150,
  ),
  _AfRow<int>(
    LucideIcons.moveVertical,
    _afInt(
      title: AutofocusRows.stepSize.title,
      read: (s) => s.afStepSize,
      write: (n, v) => n.setAfStepSize(v),
      min: 1,
      max: 10000,
    ),
    subtitle: AutofocusRows.stepSize.subtitle,
    rightColumn: true,
  ),
  _AfRow<double>(
    LucideIcons.timer,
    _afNumber(
      title: AutofocusRows.exposureTime.title,
      read: (s) => s.afExposureTime,
      write: (n, v) => n.setAfExposureTime(v),
      min: 0.1,
      max: 300,
      decimals: 1,
      unit: 's',
    ),
    subtitle: AutofocusRows.exposureTime.subtitle,
    rightColumn: true,
  ),
  _AfRow<bool>(
    LucideIcons.pause,
    _afToggle(
      title: AutofocusRows.disableGuidingDuringAf.title,
      read: (s) => s.afDisableGuidingDuringAf,
      write: (n, v) => n.setAfDisableGuidingDuringAf(v),
    ),
    subtitle: AutofocusRows.disableGuidingDuringAf.subtitle,
    rightColumn: true,
  ),
  _AfRow<int>(
    LucideIcons.repeat,
    _afInt(
      title: AutofocusRows.numberAttempts.title,
      read: (s) => s.afNumberOfAttempts,
      write: (n, v) => n.setAfNumberOfAttempts(v),
      min: 1,
      max: 10,
    ),
    subtitle: AutofocusRows.numberAttempts.subtitle,
  ),
  _AfRow<int>(
    LucideIcons.sparkles,
    _afInt(
      title: AutofocusRows.useBrightestNStars.title,
      read: (s) => s.afUseBrightestNStars,
      write: (n, v) => n.setAfUseBrightestNStars(v),
      min: 0,
      max: 500,
    ),
    subtitle: AutofocusRows.useBrightestNStars.subtitle,
  ),
  _AfRow<double>(
    LucideIcons.maximize2,
    _afNumber(
      title: AutofocusRows.outerCropRatio.title,
      read: (s) => s.afOuterCropRatio,
      write: (n, v) => n.setAfOuterCropRatio(v),
      min: 0.01,
      max: 1.0,
      decimals: 2,
    ),
    subtitle: AutofocusRows.outerCropRatio.subtitle,
  ),
  _AfRow<double>(
    LucideIcons.minimize2,
    _afNumber(
      title: AutofocusRows.innerCropRatio.title,
      read: (s) => s.afInnerCropRatio,
      write: (n, v) => n.setAfInnerCropRatio(v),
      min: 0.0,
      max: 1.0,
      decimals: 2,
    ),
    subtitle: AutofocusRows.innerCropRatio.subtitle,
    rightColumn: true,
  ),
  _AfRow<int>(
    LucideIcons.grid,
    _afInt(
      title: AutofocusRows.binning.title,
      read: (s) => s.afBinning,
      write: (n, v) => n.setAfBinning(v),
      min: 1,
      max: 4,
    ),
  ),
  _AfRow<double>(
    LucideIcons.checkCircle,
    _afNumber(
      title: AutofocusRows.r2Threshold.title,
      read: (s) => s.afRSquaredThreshold,
      write: (n, v) => n.setAfRSquaredThreshold(v),
      min: 0.0,
      max: 1.0,
      decimals: 2,
    ),
    subtitle: AutofocusRows.r2Threshold.subtitle,
  ),
  _AfRow<double>(
    LucideIcons.alertTriangle,
    _afNumber(
      title: AutofocusRows.hfrToleranceFailure.title,
      read: (s) => s.afFailureHfrToleranceRatio,
      write: (n, v) => n.setAfFailureHfrToleranceRatio(v),
      min: 0.0,
      max: 10.0,
      decimals: 2,
      unit: '\u00D7',
    ),
    subtitle: kAfFailureToleranceSubtitle,
  ),
  _AfRow<int>(
    LucideIcons.clock,
    _afInt(
      title: AutofocusRows.focuserSettleTime.title,
      read: (s) => s.afFocuserSettleTimeMs,
      write: (n, v) => n.setAfFocuserSettleTimeMs(v),
      min: 0,
      max: 10000,
      unit: 'ms',
    ),
    subtitle: AutofocusRows.focuserSettleTime.subtitle,
    rightColumn: true,
  ),
  _AfRow<int>(
    LucideIcons.layers,
    _afInt(
      title: AutofocusRows.exposuresPerPoint.title,
      read: (s) => s.afExposuresPerPoint,
      write: (n, v) => n.setAfExposuresPerPoint(v),
      min: 1,
      max: 20,
    ),
    subtitle: AutofocusRows.exposuresPerPoint.subtitle,
    rightColumn: true,
  ),
  _AfRow<String>(
    LucideIcons.arrowLeftRight,
    _afChoice(
      title: AutofocusRows.backlashCompensation.title,
      read: (s) => s.afBacklashCompMethod,
      write: (n, v) => n.setAfBacklashCompMethod(v),
      choices: const ['None', 'Overshoot', 'Absolute'],
    ),
    rightColumn: true,
    width: 150,
  ),
  _AfRow<int>(
    LucideIcons.arrowLeft,
    _AfField<int>(
      label: 'Backlash IN',
      read: (s) => s.afBacklashIn,
      write: (ref, v) => _afNotifier(ref).setAfBacklashIn(v),
      codec: IntCodec.of(AppSettingDefs.afBacklashIn),
    ),
    rightColumn: true,
  ),
  _AfRow<int>(
    LucideIcons.arrowRight,
    _AfField<int>(
      label: 'Backlash OUT',
      read: (s) => s.afBacklashOut,
      write: (ref, v) => _afNotifier(ref).setAfBacklashOut(v),
      codec: IntCodec.of(AppSettingDefs.afBacklashOut),
    ),
    rightColumn: true,
  ),
];

class _AutofocusSettingsState extends ConsumerState<AutofocusSettingsPage> {
  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(appSettingsProvider);
    final filterWheelState = ref.watch(filterWheelStateProvider);

    return settingsAsync.when(
      loading: () => const SettingsLoadingState(),
      error: (error, stack) => SettingsErrorState(
        error: error,
        onRetry: () => ref.invalidate(appSettingsProvider),
      ),
      data: (settings) {
        final notifier = ref.read(appSettingsProvider.notifier);

        return SettingsPage(
          title: AutofocusRows.autofocus.title,
          description:
              'Configure autofocus behavior, curve fitting, and per-filter settings',
          children: [
            SettingsSection(
              // Not 'Autofocus': the merged page already bands this pane
              // AUTOFOCUS, and an eyebrow repeating it printed the word twice
              // in a row once section labels became uppercase.
              title: AutofocusRows.behavior.title,
              children: [
                if (!SettingsFormScope.narrowOf(context))
                  _buildDesktopTwoColumnLayout(settings)
                else
                  for (final row in _afBehaviorRows)
                    SettingRow(
                      title: row.field.label,
                      subtitle: row.subtitle,
                      trailing: row.control(settings),
                    ),
              ],
            ),
            _buildFilterSettingsSection(settings, notifier, filterWheelState),
          ],
        );
      },
    );
  }

  Widget _buildDesktopTwoColumnLayout(AppSettingsState settings) {
    Widget column({required bool right}) {
      final rows = [
        for (final row in _afBehaviorRows)
          if (row.rightColumn == right) row,
      ];
      return Expanded(
        child: Column(
          children: [
            for (final row in rows)
              _buildAfSettingRow(
                icon: row.icon,
                title: row.field.label,
                subtitle: row.subtitle,
                trailing: row.control(settings),
                isLast: identical(row, rows.last),
              ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          column(right: false),
          const SizedBox(width: 24),
          column(right: true),
        ],
      ),
    );
  }

  /// Helper to build a compact setting row for the two-column desktop layout.
  Widget _buildAfSettingRow({
    required IconData icon,
    required String title,
    String? subtitle,
    required Widget trailing,
    bool isLast = false,
  }) {
    return SettingsSearchTarget(
      title: title,
      subtitle: subtitle,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          border: isLast
              ? null
              : Border(
                  bottom: BorderSide(
                    color:
                        SkotiqColors.of(context).border.withValues(alpha: 0.3),
                  ),
                ),
        ),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: SkotiqColors.of(context).well,
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusButton),
              ),
              child: Icon(icon,
                  size: 14, color: SkotiqColors.of(context).textSecondary),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: SkotiqTypography.labelSm
                        .copyWith(color: SkotiqColors.of(context).textPrimary),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      style: SkotiqTypography.captionSm.copyWith(
                        color: SkotiqColors.of(context).textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            // Flexible, not fixed: this page lays its rows out in TWO columns, so
            // each row gets about half the 880 px reading column (06 §Settings)
            // — 411 px — and a fixed-width dropdown beside a 32 px icon and a
            // label overflowed it. The control gives way after the label now.
            Flexible(
              child: Align(alignment: Alignment.centerRight, child: trailing),
            ),
          ],
        ),
      ),
    );
  }
}

/// A single row in the filter settings table (desktop).
