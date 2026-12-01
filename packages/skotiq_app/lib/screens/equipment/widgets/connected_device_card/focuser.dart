part of '../connected_device_card.dart';

final _coefficientCodec = NumberCodec.of(
  AppSettingDefs.tempCoefficient,
  decimals: 1,
  unit: 'steps/°C',
);
final _backlashCodec = IntCodec.of(AppSettingDefs.afBacklashIn);

extension _FocuserCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _focuserMetrics() {
    final state = ref.watch(focuserStateProvider);
    return [
      _DeviceMetric(
        value: _stepCount(state.position),
        label: 'Position',
      ),
      _DeviceMetric(
        value: state.temperature?.toStringAsFixed(1),
        unit: '°C',
        label: 'Temp',
      ),
      _DeviceMetric(
        value: state.isMoving ? 'Moving' : 'Ready',
        label: 'State',
      ),
    ];
  }

  List<Widget> _focuserActions(SkotiqColors colors) {
    final state = ref.watch(focuserStateProvider);
    final autofocusRunning = ref.watch(
      sessionStateProvider.select((session) => session.isAutofocusing),
    );
    final runRefusal = ref
        .watch(manualCommandRefusalProvider(RigActivity.focuserMove))
        ?.message;
    return [
      _ActionButton(
        label: 'Move to…',
        onTap: state.isAbsolute &&
                !state.isMoving &&
                !autofocusRunning &&
                runRefusal == null
            ? () => _showMoveDialog(context)
            : null,
        tooltip: runRefusal,
        colors: colors,
      ),
    ];
  }

  List<(String, String)> _focuserTelemetry(SkotiqColors colors) {
    final state = ref.watch(focuserStateProvider);
    final reportedMax = state.maxPosition;
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      (
        'Max position',
        reportedMax != null && reportedMax > 0
            ? reportedMax.toString()
            : kReadoutUnknown
      ),
    ];
  }

  void _showMoveDialog(BuildContext context) async {
    final focuserState = ref.read(focuserStateProvider);
    final pageContext = context;
    await showHostBoundDialog<void>(
      context: context,
      ref: ref,
      barrierDismissible: false,
      builder: (dialogContext, host) => GoToPositionDialog<int>(
        title: 'Move focuser',
        submitLabel: 'Move',
        initialPosition: focuserState.position,
        maxPosition: focuserState.maxPosition,
        onSubmit: (position) async {
          await ref.read(deviceServiceProvider).moveFocuserTo(position);
          if (!host.isStale && pageContext.mounted) {
            pageContext.showSuccessSnackBar('Focuser moved to $position');
          }
        },
        onHalt: () async {
          await ref.read(deviceServiceProvider).haltFocuser();
          if (!host.isStale && pageContext.mounted) {
            pageContext.showInfoSnackBar('Focuser halted');
          }
        },
      ),
    );
  }

  void _showFocuserSettingsDialog() async {
    late final AppSettingsState settings;
    try {
      settings = await ref.read(appSettingsProvider.future);
    } catch (e) {
      if (mounted) {
        context.showErrorSnackBar(
            'Could not load focuser settings: ${userFacingError(e)}');
      }
      return;
    }
    if (!mounted) return;

    bool tempComp = settings.tempCompensation;
    var coefficientText = settings.tempCoefficient.toString();
    var backlashText = settings.afBacklashIn.toString();
    // Bumped when a measured figure is adopted, so the field's key changes and
    // it rebuilds showing the new `initialValue`. A controller would be the
    // obvious alternative, but nothing here outlives the dialog's exit
    // transition to dispose it on. The field MUST follow the adopted number:
    // writing the setting while the input still showed the old one would be
    // exactly the silent replacement this feature exists to avoid.
    var backlashFieldGeneration = 0;
    final pageContext = context;
    bool isSaving = false;
    String? errorText;

    await showHostBoundDialog(
        context: context,
        ref: ref,
        builder: (ctx, host) {
          return StatefulBuilder(builder: (context, setState) {
            final colors = SkotiqColors.of(context);
            return SkotiqDialog(
              title: 'Focuser configuration',
              icon: LucideIcons.focus,
              width: 400,
              actions: [
                SkotiqButton(
                  onPressed: isSaving ? null : () => Navigator.pop(context),
                  label: 'Cancel',
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                ),
                SkotiqButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          if (isSaving) return;
                          final coefficient =
                              _coefficientCodec.parse(coefficientText);
                          final backlash = _backlashCodec.parse(backlashText);
                          // A number out of range is refused, not clamped:
                          // the note says what the bound is.
                          final refused = !coefficient.isOk
                              ? 'Temperature coefficient: '
                                  '${coefficient.invalid}'
                              : !backlash.isOk
                                  ? 'Backlash: ${backlash.invalid}'
                                  : coefficient.note != null
                                      ? 'Temperature coefficient: '
                                          '${coefficient.note}'
                                      : backlash.note != null
                                          ? 'Backlash: ${backlash.note}'
                                          : null;
                          if (refused != null) {
                            setState(() => errorText = refused);
                            return;
                          }
                          setState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            final notifier = ref.read(
                              appSettingsProvider.notifier,
                            );
                            await notifier.setFocuserCompensationConfig(
                              tempCompensation: tempComp,
                              tempCoefficient: coefficient.value!,
                              backlashIn: backlash.value!,
                            );
                            if (!context.mounted || host.isStale) return;
                            Navigator.pop(context);
                            if (pageContext.mounted) {
                              pageContext.showSuccessSnackBar(
                                  'Focuser settings updated');
                            }
                          } catch (e) {
                            if (!context.mounted || host.isStale) return;
                            setState(() {
                              isSaving = false;
                              errorText =
                                  'Failed to save: ${userFacingError(e)}';
                            });
                          }
                        },
                  label: isSaving ? 'Saving...' : 'Save',
                  variant: ButtonVariant.primary,
                  size: ButtonSize.small,
                ),
              ],
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Temperature compensation',
                          style: SkotiqTypography.body
                              .copyWith(color: colors.textPrimary),
                        ),
                      ),
                      Switch(
                        value: tempComp,
                        onChanged: isSaving
                            ? null
                            : (val) {
                                setState(() {
                                  tempComp = val;
                                });
                              },
                        activeThumbColor: colors.primary,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    initialValue: coefficientText,
                    onChanged: (value) => coefficientText = value,
                    enabled: !isSaving,
                    keyboardType: const TextInputType.numberWithOptions(
                        decimal: true, signed: true),
                    style: SkotiqTypography.body
                        .copyWith(color: colors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Temperature coefficient (steps/°C)',
                      labelStyle: SkotiqTypography.bodySm
                          .copyWith(color: colors.textMuted),
                      enabledBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.primary),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    key: ValueKey<int>(backlashFieldGeneration),
                    initialValue: backlashText,
                    onChanged: (value) => backlashText = value,
                    enabled: !isSaving,
                    keyboardType: TextInputType.number,
                    style: SkotiqTypography.body
                        .copyWith(color: colors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Backlash Compensation '
                          '(${_backlashCodec.min} - ${_backlashCodec.max} steps)',
                      labelStyle: SkotiqTypography.bodySm
                          .copyWith(color: colors.textMuted),
                      enabledBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.primary),
                      ),
                    ),
                  ),
                  const SizedBox(height: SkotiqTokens.spaceSm),
                  // Where the number in force came from, and the way to
                  // measure a new one. Same widget as the Equipment settings
                  // card, so the two surfaces cannot disagree about which
                  // value is active.
                  EffectiveBacklashReadout(
                    onUseMeasured: isSaving
                        ? null
                        : (steps) => setState(() {
                              backlashText = '$steps';
                              backlashFieldGeneration++;
                            }),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      style:
                          SkotiqTypography.bodySm.copyWith(color: colors.error),
                    ),
                  ],
                ],
              ),
            );
          });
        });
  }
}
