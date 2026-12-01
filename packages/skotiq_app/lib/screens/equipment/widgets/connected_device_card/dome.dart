part of '../connected_device_card.dart';

extension _DomeCard on _ConnectedDeviceCardState {
  /// Dome commands go through the shared device command path, which re-reads
  /// the dome after each one so the card reflects it at once (the readouts
  /// otherwise move only on the 5 s poll), the same for a command a linked
  /// client sends.
  DeviceCommands get _deviceCommands => ref.read(deviceCommandsProvider);

  List<_DeviceMetric> _domeMetrics() {
    final state = ref.watch(domeStateProvider);
    // A dome that cannot turn (a roll-off roof) has no azimuth; its
    // driver's status carries 0 in that place.
    final hasAzimuth = gateCapability<DomeCapabilities>(
      ref.watch(equipmentDomeCapabilitiesProvider(state.deviceId ?? '')),
      (caps) => caps.canSetAzimuth,
      loadingDefault: true,
    );
    return [
      _DeviceMetric(
        value: hasAzimuth ? state.azimuth?.toStringAsFixed(1) : null,
        unit: '°',
        label: 'Azimuth',
      ),
      _DeviceMetric(
        value: _shutterStatusLabel(state.shutterStatus),
        label: 'Shutter',
      ),
      _DeviceMetric(
        value: state.isSlewing
            ? 'Slewing'
            : state.isParked
                ? 'Parked'
                : state.isSlaved
                    ? 'Slaved'
                    : 'Idle',
        label: 'State',
      ),
    ];
  }

  List<Widget> _domeActions(SkotiqColors colors) {
    final state = ref.watch(domeStateProvider);
    final capabilities = ref.watch(
      equipmentDomeCapabilitiesProvider(state.deviceId ?? ''),
    );
    final connected =
        state.connectionState == DeviceConnectionState.connected &&
            state.deviceId != null &&
            state.deviceId!.isNotEmpty;
    final canSetShutter = gateCapability<DomeCapabilities>(
      capabilities,
      (caps) => caps.canSetShutter,
    );
    final canPark = gateCapability<DomeCapabilities>(
      capabilities,
      (caps) => caps.canPark,
    );
    final canSetAzimuth = gateCapability<DomeCapabilities>(
      capabilities,
      (caps) => caps.canSetAzimuth,
    );
    final canFindHome = gateCapability<DomeCapabilities>(
      capabilities,
      (caps) => caps.canFindHome,
    );
    final canAbort = gateCapability<DomeCapabilities>(
      capabilities,
      (caps) => caps.canAbort,
    );
    final shutterMoving = state.shutterStatus == ShutterStatus.opening ||
        state.shutterStatus == ShutterStatus.closing;
    return [
      _ActionButton(
        label: state.shutterStatus == ShutterStatus.open
            ? 'Close shutter'
            : 'Open shutter',
        onTap: connected &&
                canSetShutter &&
                !shutterMoving &&
                !_domeCommandInFlight
            ? () => _handleDomeShutter(state.shutterStatus)
            : null,
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: state.isParked ? 'Parked' : 'Park',
        onTap: connected &&
                canPark &&
                !state.isParked &&
                !state.isSlewing &&
                !_domeCommandInFlight
            ? _handleDomePark
            : null,
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: 'Slew…',
        onTap: connected &&
                canSetAzimuth &&
                !state.isSlewing &&
                !_domeCommandInFlight
            ? () => _showDomeSlewDialog(context)
            : null,
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: 'Home',
        onTap: connected &&
                canFindHome &&
                !state.isSlewing &&
                !_domeCommandInFlight
            ? _handleDomeHome
            : null,
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: 'Halt',
        onTap: connected && canAbort && state.isSlewing && !_domeCommandInFlight
            ? _handleDomeHalt
            : null,
        colors: colors,
      ),
    ];
  }

  List<(String, String)> _domeTelemetry(SkotiqColors colors) {
    final state = ref.watch(domeStateProvider);
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      (
        'Azimuth',
        state.azimuth != null
            ? '${state.azimuth!.toStringAsFixed(2)}\u00B0'
            : kReadoutUnknown
      ),
      ('Shutter', _shutterStatusLabel(state.shutterStatus)),
      ('Parked', state.isParked ? 'Yes' : 'No'),
      ('At Home', state.isAtHome ? 'Yes' : 'No'),
      ('Slaved', state.isSlaved ? 'Yes' : 'No'),
    ];
  }

  bool _isCurrentDome(AsyncScope<SkotiqBackend> command, String deviceId) =>
      command.isCurrent && ref.read(domeStateProvider).deviceId == deviceId;

  Future<void> _handleDomeShutter(ShutterStatus currentStatus) async {
    final domeState = ref.read(domeStateProvider);
    final deviceId = domeState.deviceId;
    if (deviceId == null) return;
    final command = _beginDomeCommand();
    if (command == null) return;
    try {
      if (currentStatus == ShutterStatus.open) {
        await _deviceCommands.domeCloseShutter(deviceId);
      } else {
        await _deviceCommands.domeOpenShutter(deviceId);
      }
      if (mounted && _isCurrentDome(command, deviceId)) {
        // Report what we actually know. The command was accepted; whether the
        // shutter is moving is only knowable from the telemetry read above, so
        // when that read leaves the state unknown we say "sent", not "opening".
        final observed = ref.read(domeStateProvider).shutterStatus;
        final closing = currentStatus == ShutterStatus.open;
        final verb = closing ? 'Close' : 'Open';
        context.showSuccessSnackBar(
          observed == ShutterStatus.unknown
              ? '$verb shutter command sent. Dome is not reporting '
                  'shutter state'
              : closing
                  ? 'Closing dome shutter'
                  : 'Opening dome shutter',
        );
      }
    } catch (e) {
      if (mounted && _isCurrentDome(command, deviceId)) {
        context.showErrorSnackBar(
            'Dome shutter operation failed: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  Future<void> _handleDomePark() async {
    final domeState = ref.read(domeStateProvider);
    final deviceId = domeState.deviceId;
    if (deviceId == null || domeState.isParked) return;
    final command = _beginDomeCommand();
    if (command == null) return;
    try {
      await _deviceCommands.domePark(deviceId);
      if (mounted && _isCurrentDome(command, deviceId)) {
        context.showSuccessSnackBar('Parking dome');
      }
    } catch (e) {
      if (mounted && _isCurrentDome(command, deviceId)) {
        context.showErrorSnackBar(
            'Dome park operation failed: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  Future<void> _handleDomeHome() async {
    final domeState = ref.read(domeStateProvider);
    final deviceId = domeState.deviceId;
    if (deviceId == null) return;
    final command = _beginDomeCommand();
    if (command == null) return;
    try {
      await _deviceCommands.domeFindHome(deviceId);
      if (mounted && _isCurrentDome(command, deviceId)) {
        context.showSuccessSnackBar('Homing dome');
      }
    } catch (e) {
      if (mounted && _isCurrentDome(command, deviceId)) {
        context.showErrorSnackBar('Dome home failed: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  Future<void> _handleDomeHalt() async {
    final domeState = ref.read(domeStateProvider);
    final deviceId = domeState.deviceId;
    if (deviceId == null) return;
    final command = _beginDomeCommand();
    if (command == null) return;
    try {
      await _deviceCommands.domeAbortSlew(deviceId);
      if (mounted && _isCurrentDome(command, deviceId)) {
        context.showSuccessSnackBar('Stopping dome');
      }
    } catch (e) {
      if (mounted && _isCurrentDome(command, deviceId)) {
        context.showErrorSnackBar('Dome halt failed: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  void _showDomeSlewDialog(BuildContext context) async {
    final domeState = ref.read(domeStateProvider);
    var azimuthText = domeState.azimuth?.toStringAsFixed(0) ?? '0';
    var isSending = false;
    String? errorText;
    final pageContext = context;

    await showHostBoundDialog<void>(
      context: context,
      ref: ref,
      barrierDismissible: false,
      builder: (dialogContext, host) => StatefulBuilder(
        builder: (dialogContext, setState) {
          final colors = SkotiqColors.of(dialogContext);
          return PopScope(
            canPop: !isSending,
            child: SkotiqDialog(
              title: 'Slew dome to azimuth',
              icon: LucideIcons.navigation,
              width: 400,
              actions: [
                SkotiqButton(
                  onPressed:
                      isSending ? null : () => Navigator.pop(dialogContext),
                  label: 'Cancel',
                  variant: ButtonVariant.ghost,
                  size: ButtonSize.small,
                ),
                SkotiqButton(
                  onPressed: isSending
                      ? null
                      : () async {
                          if (isSending) return;
                          final azimuth = double.tryParse(azimuthText.trim());
                          if (azimuth == null || !azimuth.isFinite) {
                            setState(() => errorText =
                                'Enter a finite azimuth in degrees.');
                            return;
                          }
                          if (azimuth < 0 || azimuth > 360) {
                            setState(() => errorText =
                                'Azimuth must be between 0 and 360 degrees.');
                            return;
                          }
                          final deviceId = domeState.deviceId;
                          if (deviceId == null || deviceId.isEmpty) {
                            setState(() =>
                                errorText = 'No dome is currently connected.');
                            return;
                          }

                          setState(() {
                            errorText = null;
                            isSending = true;
                          });
                          try {
                            await ref
                                .read(deviceCommandsProvider)
                                .domeSlewToAzimuth(deviceId, azimuth);
                            if (!dialogContext.mounted || host.isStale) return;
                            Navigator.pop(dialogContext);
                            if (pageContext.mounted) {
                              pageContext.showSuccessSnackBar(
                                'Dome slew command sent for '
                                '${azimuth.toStringAsFixed(1)} degrees',
                              );
                            }
                          } catch (e) {
                            if (!dialogContext.mounted || host.isStale) return;
                            setState(() {
                              isSending = false;
                              errorText =
                                  'Dome slew failed: ${userFacingError(e)}';
                            });
                          }
                        },
                  label: isSending ? 'Sending...' : 'Slew',
                  variant: ButtonVariant.primary,
                  size: ButtonSize.small,
                ),
              ],
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Enter target azimuth (0 - 360 degrees):',
                    style: SkotiqTypography.bodySm
                        .copyWith(color: colors.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: azimuthText,
                    onChanged: (value) => azimuthText = value,
                    enabled: !isSending,
                    autofocus: true,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    style: SkotiqTypography.body
                        .copyWith(color: colors.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'Azimuth',
                      suffixText: 'degrees',
                      suffixStyle: SkotiqTypography.bodySm
                          .copyWith(color: colors.textMuted),
                      hintStyle: SkotiqTypography.bodySm
                          .copyWith(color: colors.textMuted),
                      enabledBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.primary),
                      ),
                    ),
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
            ),
          );
        },
      ),
    );
  }

  void _showDomeSettingsDialog() async {
    final domeState = ref.read(domeStateProvider);
    final originalSlaved = domeState.isSlaved;
    bool slaved = domeState.isSlaved;
    bool isSaving = false;
    // Capture the State's context up front: the Save handler is async and
    // snackbars must not use the dialog's (popped) context after the await.
    final pageContext = context;

    await showHostBoundDialog(
        context: context,
        ref: ref,
        builder: (ctx, host) {
          return StatefulBuilder(builder: (context, setState) {
            final colors = SkotiqColors.of(context);
            return SkotiqDialog(
              title: 'Dome configuration',
              icon: LucideIcons.home,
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
                          if (slaved == originalSlaved) {
                            Navigator.pop(context);
                            return;
                          }
                          final deviceId = domeState.deviceId;
                          if (deviceId == null || deviceId.isEmpty) {
                            context.showErrorSnackBar('Dome is not connected');
                            return;
                          }
                          setState(() => isSaving = true);
                          try {
                            await ref
                                .read(deviceCommandsProvider)
                                .domeSetSlaved(deviceId, slaved);
                            ref
                                .read(domeStateProvider.notifier)
                                .setSlaved(slaved);
                            if (!context.mounted || host.isStale) return;
                            Navigator.pop(context);
                            if (pageContext.mounted) {
                              pageContext.showSuccessSnackBar(
                                slaved
                                    ? 'Dome slaved to mount'
                                    : 'Dome unslaved',
                              );
                            }
                          } catch (e) {
                            if (!context.mounted || host.isStale) return;
                            setState(() => isSaving = false);
                            context.showErrorSnackBar(
                              'Dome slave failed: ${userFacingError(e)}',
                            );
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
                      Text('Slave to Mount (Follow Mount)',
                          style: SkotiqTypography.body
                              .copyWith(color: colors.textPrimary)),
                      Switch(
                        value: slaved,
                        onChanged: isSaving
                            ? null
                            : (val) => setState(() => slaved = val),
                        activeThumbColor: colors.primary,
                      ),
                    ],
                  ),
                ],
              ),
            );
          });
        });
  }

  String _shutterStatusLabel(ShutterStatus status) {
    switch (status) {
      case ShutterStatus.open:
        return 'Open';
      case ShutterStatus.closed:
        return 'Closed';
      case ShutterStatus.opening:
        return 'Opening';
      case ShutterStatus.closing:
        return 'Closing';
      case ShutterStatus.error:
        return 'Error';
      case ShutterStatus.unknown:
        return 'Unknown';
    }
  }
}
