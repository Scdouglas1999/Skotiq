part of '../connected_device_card.dart';

extension _CameraCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _cameraMetrics() {
    final state = ref.watch(cameraStateProvider);
    return [
      _DeviceMetric(
        value: state.temperature?.toStringAsFixed(1),
        unit: '°C',
        label: 'Sensor',
      ),
      if (_cameraCanCool(state.deviceId))
        _DeviceMetric(
          value: state.coolerPower?.toStringAsFixed(0),
          unit: '%',
          label: 'Cooler',
        ),
      _DeviceMetric(
        value: state.isExposing ? 'Exposing' : 'Idle',
        label: 'State',
      ),
    ];
  }

  List<Widget> _cameraActions(SkotiqColors colors) {
    final state = ref.watch(cameraStateProvider);
    // A camera without a cooler (a DSLR or mirrorless body, most guide
    // cameras) gets no cooling buttons.
    if (!_cameraCanCool(state.deviceId)) return const [];
    final coolTo = ref.watch(cameraCoolToTargetProvider);
    return [
      _ActionButton(
        label: 'Cool to ${formatCelsius(coolTo, decimals: 0)}',
        onTap: _deviceCommandInFlight ? null : () => _handleCoolCamera(coolTo),
        onLongPress: _deviceCommandInFlight
            ? null
            : () => _showCoolingTempDialog(coolTo),
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: state.isWarming ? 'Cancel warm-up' : 'Warm up',
        // A run controls the cooler; the host refuses a hand warm-up
        // until it stops, so the button does not offer one.
        onTap: _deviceCommandInFlight ||
                (!state.isWarming &&
                    ref.watch(sequenceExecutionStateProvider).ownsHardware)
            ? null
            : state.isWarming
                ? _handleCancelWarm
                : _handleWarmCamera,
        colors: colors,
      ),
    ];
  }

  List<(String, String)> _cameraTelemetry(SkotiqColors colors) {
    final state = ref.watch(cameraStateProvider);
    final canCool = _cameraCanCool(state.deviceId);
    final canSetOffset = gateCapability<CameraCapabilities>(
      ref.watch(equipmentCameraCapabilitiesProvider(state.deviceId ?? '')),
      (caps) => caps.canSetOffset,
      loadingDefault: true,
    );
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      (
        ref.watch(cameraSensitivityProvider).label,
        state.gain?.toString() ?? kReadoutUnknown,
      ),
      if (canSetOffset) ('Offset', state.offset?.toString() ?? kReadoutUnknown),
      ('Binning', state.binning ?? kReadoutUnknown),
      if (canCool) ...[
        (
          'Cooling',
          switch (state.coolerOn) {
            true => 'Active',
            false => 'Off',
            null => 'Not reported',
          },
        ),
        ('Target temp', formatCelsius(state.targetTemp)),
      ],
    ];
  }

  Future<void> _handleCoolCamera(double targetTemp) async {
    final command = _beginDeviceCommand();
    if (command == null) return;
    final deviceService = ref.read(deviceServiceProvider);
    final deviceId = ref.read(cameraStateProvider).deviceId;
    try {
      final sent = await deviceService.coolCamera(targetTemp);
      if (mounted && _isCurrentDevice(command, deviceId)) {
        context.showSuccessSnackBar(
            'Cooling to ${formatCelsius(sent, decimals: 0)}');
      }
    } catch (e) {
      if (mounted && _isCurrentDevice(command, deviceId)) {
        context.showErrorSnackBar(
            'Failed to start cooling: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  /// Set the camera's cooling setpoint and start cooling to it. The dialog
  /// stays open until the driver confirms; a failure keeps the typed value
  /// for a retry.
  Future<void> _showCoolingTempDialog(double currentTemp) async {
    var targetText = currentTemp.isFinite ? currentTemp.toStringAsFixed(0) : '';
    final cameraId = ref.read(cameraStateProvider).deviceId;
    final range = coolerSetpointRange(
      cameraId == null
          ? null
          : ref.read(equipmentCameraCapabilitiesProvider(cameraId)).valueOrNull,
    );
    final pageContext = context;
    bool isSaving = false;
    String? errorText;

    await showHostBoundDialog<void>(
      context: context,
      ref: ref,
      builder: (ctx, host) {
        return StatefulBuilder(builder: (context, setState) {
          final colors = SkotiqColors.of(context);
          return SkotiqDialog(
            title: 'Set cooling target',
            icon: LucideIcons.thermometer,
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
                        final temp = double.tryParse(targetText.trim());
                        if (temp == null || !temp.isFinite) {
                          setState(() =>
                              errorText = 'Enter a finite target temperature.');
                          return;
                        }
                        setState(() {
                          errorText = null;
                          isSaving = true;
                        });
                        try {
                          final sent = await ref
                              .read(deviceServiceProvider)
                              .coolCamera(temp);
                          if (!context.mounted || host.isStale) return;
                          Navigator.pop(context);
                          if (pageContext.mounted) {
                            pageContext.showSuccessSnackBar(
                                'Cooling to ${formatCelsius(sent, decimals: 0)}');
                          }
                        } catch (e) {
                          if (!context.mounted || host.isStale) return;
                          setState(() {
                            isSaving = false;
                            errorText =
                                'Failed to start cooling: ${userFacingError(e)}';
                          });
                        }
                      },
                label: isSaving ? 'Setting...' : 'Set',
                variant: ButtonVariant.primary,
                size: ButtonSize.small,
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  initialValue: targetText,
                  onChanged: (value) => targetText = value,
                  enabled: !isSaving,
                  keyboardType: const TextInputType.numberWithOptions(
                      decimal: true, signed: true),
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: 'Target temperature (°C)',
                    labelStyle: SkotiqTypography.bodySm
                        .copyWith(color: colors.textMuted),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: colors.primary),
                    ),
                  ),
                  style:
                      SkotiqTypography.body.copyWith(color: colors.textPrimary),
                ),
                if (range != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'The cooler takes ${formatCelsius(range.min, decimals: 0)} '
                    'to ${formatCelsius(range.max, decimals: 0)}.',
                    style: SkotiqTypography.bodySm
                        .copyWith(color: colors.textSecondary),
                  ),
                ],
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
      },
    );
  }

  Future<void> _handleWarmCamera() async {
    final command = _beginDeviceCommand();
    if (command == null) return;
    final deviceService = ref.read(deviceServiceProvider);
    final deviceId = ref.read(cameraStateProvider).deviceId;
    try {
      final outcome = await deviceService.warmCamera();
      if (mounted && _isCurrentDevice(command, deviceId)) {
        final message = warmupOutcomeMessage(outcome);
        if (message != null) context.showSuccessSnackBar(message);
      }
    } catch (e) {
      if (mounted && _isCurrentDevice(command, deviceId)) {
        context.showErrorSnackBar('Failed to warm up: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  void _handleCancelWarm() {
    final deviceService = ref.read(deviceServiceProvider);
    deviceService.cancelWarmCamera();
    if (mounted) {
      context.showSuccessSnackBar(
          'Warm-up canceled; the cooler goes back to its previous set-point');
    }
  }

  /// Whether the camera at [deviceId] has a cooler Skotiq can drive; false
  /// while its capabilities are unknown.
  bool _cameraCanCool(String? deviceId) => gateCapability<CameraCapabilities>(
        ref.watch(equipmentCameraCapabilitiesProvider(deviceId ?? '')),
        (caps) => caps.canSetCooler,
      );
}
