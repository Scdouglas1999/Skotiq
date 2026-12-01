import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import '../../../utils/snackbar_helper.dart';
import 'focus_model_curve_card.dart';
import '../../equipment/focuser_backlash/focuser_backlash_offer.dart';
import 'focuser_controls.dart';
import '../../../widgets/device_lists.dart';
import '../../../widgets/go_to_position_dialog.dart';
import 'panel_widgets.dart';

/// Gap between the step-size segments.
const double _stepChipGap = SkotiqTokens.spaceXs;

class FocusPanel extends ConsumerStatefulWidget {
  final SkotiqColors colors;

  const FocusPanel({super.key, required this.colors});

  @override
  ConsumerState<FocusPanel> createState() => _FocusPanelState();
}

class _FocusPanelState extends ConsumerState<FocusPanel> {
  // UI-only transient state (doesn't need to persist)
  bool _isRunningAutofocus = false;
  bool _isOfferingCalibration = false;
  ProviderSubscription<DeviceService>? _serviceSubscription;

  @override
  void initState() {
    super.initState();
    _serviceSubscription = ref.listenManual<DeviceService>(
      deviceServiceProvider,
      (previous, next) {
        if (previous == null || identical(previous, next)) return;
        if ((_isRunningAutofocus || _isOfferingCalibration) && mounted) {
          setState(() {
            _isRunningAutofocus = false;
            _isOfferingCalibration = false;
          });
        }
      },
    );
  }

  @override
  void dispose() {
    _serviceSubscription?.close();
    super.dispose();
  }

  void _showGoToPositionDialog() {
    final focuserState = ref.read(focuserStateProvider);
    showDialog<void>(
      context: context,
      builder: (_) => GoToPositionDialog<int>(
        initialPosition: focuserState.position ?? 0,
        // Null when the driver hasn't reported a travel limit; the dialog must
        // validate against the real max only when it is actually known rather
        // than fabricating a ceiling.
        maxPosition: focuserState.maxPosition,
        onSubmit: (position) =>
            ref.read(deviceServiceProvider).moveFocuserTo(position),
        // Awaited hardware stop, invoked when the user aborts a move that is
        // already in flight so the dialog never walks away from a driving
        // focuser.
        onHalt: () => ref.read(deviceServiceProvider).haltFocuser(),
      ),
    );
  }

  Future<void> _runAutofocus() async {
    final service = ref.read(deviceServiceProvider);
    if (_isOfferingCalibration ||
        _isRunningAutofocus ||
        service.isAutofocusRunning) {
      return;
    }
    setState(() => _isOfferingCalibration = true);
    try {
      final result = await runAutofocusWithOffer(
        context,
        ref,
        service,
        onStarted: () {
          if (!_isCurrentService(service)) return;
          setState(() {
            _isOfferingCalibration = false;
            _isRunningAutofocus = true;
          });
        },
      );
      if (mounted && _isCurrentService(service)) {
        context.showSuccessSnackBar(
            'Autofocus complete! Position: ${result.bestPosition}, HFR: ${result.bestHfr.toStringAsFixed(2)}');
      }
    } on AutofocusCancelledException {
      if (mounted && _isCurrentService(service)) {
        context.showInfoSnackBar('Autofocus canceled');
      }
    } catch (e) {
      if (mounted && _isCurrentService(service)) {
        context.showErrorSnackBar('Autofocus failed: ${userFacingError(e)}');
      }
    } finally {
      if (_isCurrentService(service)) {
        setState(() {
          _isOfferingCalibration = false;
          _isRunningAutofocus = false;
        });
      }
    }
  }

  bool _isCurrentService(DeviceService service) =>
      mounted && identical(ref.read(deviceServiceProvider), service);

  @override
  Widget build(BuildContext context) {
    final focuserState = ref.watch(focuserStateProvider);
    final cameraState = ref.watch(cameraStateProvider);
    final sessionState = ref.watch(sessionStateProvider);
    final focusSettings = ref.watch(focusSettingsProvider);
    final isConnected =
        focuserState.connectionState == DeviceConnectionState.connected;
    final currentPosition = focuserState.position ?? 0;
    final rawMaxPosition = focuserState.maxPosition;
    // A driver may not report a travel ceiling (null) or may report a bogus
    // negative one; treat both as "unknown" and show an honest marker rather
    // than inventing a limit the hardware never claimed.
    final hasKnownMax = rawMaxPosition != null && rawMaxPosition > 0;
    final positionSuffix = !isConnected
        ? ''
        : hasKnownMax
            ? ' / $rawMaxPosition'
            : ' / —';
    final temperature = focuserState.temperature;
    final isMoving = focuserState.isMoving;
    final autofocusRunning = sessionState.isAutofocusing || _isRunningAutofocus;
    final moveRefusal = ref
        .watch(manualCommandRefusalProvider(RigActivity.focuserMove))
        ?.message;
    final cameraConnected =
        cameraState.connectionState == DeviceConnectionState.connected;
    // Null until the persisted autofocus settings have loaded. The Curve fit
    // row renders disabled with an explicit "still loading" note in that
    // window rather than showing an empty control that looks like a broken or
    // unset choice.
    final curveFitting =
        ref.watch(appSettingsProvider).valueOrNull?.afCurveFitting;

    return SingleChildScrollView(
      // The SidePanel already pads its content by 16 (05 §15).
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isConnected)
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 16),
              decoration: SkotiqDecorations.emphasisSurface(
                widget.colors.warning,
                borderRadius: BorderRadius.circular(SkotiqTokens.radiusInline8),
              ),
              child: Row(
                children: [
                  Icon(LucideIcons.alertCircle,
                      size: 16, color: widget.colors.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'No focuser connected',
                      style: SkotiqTypography.caption
                          .copyWith(color: widget.colors.warning),
                    ),
                  ),
                ],
              ),
            ),

          PanelSection(
            title: 'Manual focus',
            colors: widget.colors,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Position',
                        style: SkotiqTypography.caption
                            .copyWith(color: widget.colors.textSecondary)),
                    Row(
                      children: [
                        Text(
                          // A disconnected focuser has no position, and that
                          // is an em dash, not '---'.
                          isConnected ? '$currentPosition' : '\u2014',
                          style: SkotiqTypography.readoutSm.copyWith(
                            color: isConnected
                                ? widget.colors.textPrimary
                                : widget.colors.textMuted,
                          ),
                        ),
                        Text(
                          positionSuffix,
                          style: SkotiqTypography.caption.copyWith(
                            color: widget.colors.textMuted,
                          ),
                        ),
                        if (isMoving)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: SizedBox(
                              width: 12,
                              height: 12,
                              child: SkotiqSpinner(
                                  size: 12, color: widget.colors.primary),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                if (temperature != null)
                  Padding(
                    padding: const EdgeInsets.only(top: SkotiqTokens.spaceXs),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Temperature',
                            style: SkotiqTypography.caption
                                .copyWith(color: widget.colors.textSecondary)),
                        Text(
                          formatCelsius(temperature),
                          style: SkotiqTypography.caption
                              .copyWith(color: widget.colors.textPrimary),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: SkotiqTokens.spaceMd),

                const FocuserControls(compact: true),
                const SizedBox(height: SkotiqTokens.spaceMd),

                // Step size: one row of equal segments, label and control
                // on the same flex split as the Autofocus rows below so the
                // tab reads as one column of labels. A Wrap here put 500 alone
                // on a second line at the side panel's width.
                Row(
                  children: [
                    Expanded(
                      flex: SkotiqTokens.panelRowLabelFlex,
                      child: Text(
                        'Step size',
                        style: SkotiqTypography.caption
                            .copyWith(color: widget.colors.textSecondary),
                      ),
                    ),
                    Expanded(
                      flex: SkotiqTokens.panelRowControlFlex,
                      child: _StepSizeSegments(
                        steps: focuserJogSteps(
                          ref
                              .watch(connectedFocuserCapabilitiesProvider)
                              ?.maxIncrement,
                        ),
                        selected: focusSettings.stepSize,
                        colors: widget.colors,
                        onSelected: (step) => ref
                            .read(focusSettingsProvider.notifier)
                            .update(focusSettings.copyWith(stepSize: step)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SkotiqTokens.spaceMd),

                // Secondary: Run Autofocus is this tab's one primary action.
                SizedBox(
                  width: double.infinity,
                  child: SmallButton(
                    label: 'Go To Position...',
                    icon: SkotiqIcons.move,
                    isOutline: true,
                    colors: widget.colors,
                    isEnabled: isConnected &&
                        focuserState.isAbsolute &&
                        !isMoving &&
                        !autofocusRunning &&
                        moveRefusal == null,
                    onTap: _showGoToPositionDialog,
                  ),
                ),
                if (isConnected && moveRefusal != null)
                  Padding(
                    padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
                    child: Text(
                      moveRefusal,
                      style: SkotiqTypography.caption
                          .copyWith(color: widget.colors.textMuted),
                    ),
                  ),
                if (isConnected && !focuserState.isAbsolute)
                  Padding(
                    padding: const EdgeInsets.only(top: SkotiqTokens.spaceSm),
                    child: Text(
                      'Absolute positioning is not supported by this focuser.',
                      style: SkotiqTypography.caption
                          .copyWith(color: widget.colors.textMuted),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: SidePanel.sectionGap),

          PanelSection(
            title: 'Autofocus',
            colors: widget.colors,
            child: Column(
              children: [
                // Curve fit is the control that actually decides how the sweep
                // is solved, and it is owned by the persisted autofocus
                // settings: `_runAutofocus` always resolves the fit from
                // `AppSettings.afCurveFitting` (see autofocus_controls.dart),
                // and the FFI backend maps THAT value — not the Dart `method`
                // field — onto the native curve enum.
                //
                // `focusSettings.method` is the star METRIC, seeded from
                // `afMethod`, whose only legal value is 'Star HFR'; binding
                // this row to it would render blank and change nothing about
                // the run. Bound to the real setting, with the same vocabulary
                // the Settings screen uses, and edits are written through so
                // the choice survives a restart.
                DropdownRow(
                  label: 'Curve fit',
                  value: curveFitting,
                  items: AutofocusSettings.curveFittingOptions,
                  colors: widget.colors,
                  onChanged: curveFitting == null || autofocusRunning
                      ? null
                      : (value) {
                          if (value == null) return;
                          unawaited(
                            ref
                                .read(appSettingsProvider.notifier)
                                .setAfCurveFitting(value),
                          );
                        },
                ),
                if (curveFitting == null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Autofocus settings are still loading.',
                      style: SkotiqTypography.caption
                          .copyWith(color: widget.colors.textMuted),
                    ),
                  ),
                const SizedBox(height: SkotiqTokens.spaceMd),
                InputRowEditable(
                  label: 'Step size',
                  value: '${focusSettings.afStepSize}',
                  suffix: 'steps',
                  colors: widget.colors,
                  onChanged: (value) {
                    final parsed = int.tryParse(value);
                    if (parsed != null && parsed > 0) {
                      ref
                          .read(focusSettingsProvider.notifier)
                          .update(focusSettings.copyWith(afStepSize: parsed));
                    }
                  },
                ),
                const SizedBox(height: SkotiqTokens.spaceMd),
                InputRowEditable(
                  label: 'Steps out',
                  value: '${focusSettings.stepsOut}',
                  colors: widget.colors,
                  onChanged: (value) {
                    final parsed = int.tryParse(value);
                    if (parsed != null && parsed > 0) {
                      ref
                          .read(focusSettingsProvider.notifier)
                          .update(focusSettings.copyWith(stepsOut: parsed));
                    }
                  },
                ),
                const SizedBox(height: SkotiqTokens.spaceMd),
                InputRowEditable(
                  label: 'Exposure',
                  value: focusSettings.exposureTime.toStringAsFixed(1),
                  suffix: 'sec',
                  colors: widget.colors,
                  onChanged: (value) {
                    final parsed = double.tryParse(value);
                    if (parsed != null && parsed > 0) {
                      ref
                          .read(focusSettingsProvider.notifier)
                          .update(focusSettings.copyWith(exposureTime: parsed));
                    }
                  },
                ),
                const SizedBox(height: SkotiqTokens.spaceLg),
                SizedBox(
                  width: double.infinity,
                  child: SmallButton(
                    label: autofocusRunning ? 'Running...' : 'Run Autofocus',
                    icon: autofocusRunning
                        ? SkotiqIcons.loading
                        : SkotiqIcons.focuser,
                    colors: widget.colors,
                    isEnabled: isConnected &&
                        cameraConnected &&
                        !isMoving &&
                        !autofocusRunning &&
                        !_isOfferingCalibration,
                    onTap: _runAutofocus,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: SidePanel.sectionGap),

          // The temperature-compensation model those autofocus runs are
          // building. This tab had no surface for it at all: the only mounted
          // view of the model was the mobile Devices tab, and Settings' focus
          // model page is remote-only, so an operator running autofocus on
          // this very screen could never see the slope/R² their runs produced.
          // FocusModelCurveCard is backend-aware (focusProfileDataProvider), so
          // it is honest here both on the rig and on a paired companion.
          //
          // Deliberately not wrapped in PanelSection: the card draws its own
          // surface + border, and PanelSection would nest a second one.
          Text(
            'Temperature compensation',
            style: SkotiqTypography.caption.copyWith(
                fontWeight: FontWeight.w600, color: widget.colors.textPrimary),
          ),
          const SizedBox(height: SkotiqTokens.spaceMd),
          const FocusModelCurveCard(),
        ],
      ),
    );
  }
}

/// The manual step sizes as one row of equal-width segments.
///
/// Equal widths rather than intrinsic ones so 10 and 500 are the same size of
/// target, and the row always fits the control column without wrapping.
class _StepSizeSegments extends StatelessWidget {
  const _StepSizeSegments({
    required this.steps,
    required this.selected,
    required this.colors,
    required this.onSelected,
  });

  final List<int> steps;
  final int selected;
  final SkotiqColors colors;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          if (i > 0) const SizedBox(width: _stepChipGap),
          Expanded(child: _segment(steps[i])),
        ],
      ],
    );
  }

  Widget _segment(int step) {
    final isSelected = step == selected;
    final radius = BorderRadius.circular(SkotiqTokens.radiusInline4);
    return Semantics(
      button: true,
      selected: isSelected,
      label: 'Step size $step',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => onSelected(step),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: SkotiqTokens.spaceXs),
            alignment: Alignment.center,
            decoration: isSelected
                ? BoxDecoration(
                    color: colors.primary
                        .withValues(alpha: SkotiqTokens.opacityStatusFill),
                    borderRadius: radius,
                    border: Border.all(
                      color: colors.primary
                          .withValues(alpha: SkotiqTokens.opacitySelectedRing),
                    ),
                  )
                : BoxDecoration(
                    color: colors.background,
                    borderRadius: radius,
                    border: Border.all(color: colors.border),
                  ),
            child: Text(
              '$step',
              style: SkotiqTypography.withTabular(SkotiqTypography.caption)
                  .copyWith(
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                color: isSelected ? colors.primary : colors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
