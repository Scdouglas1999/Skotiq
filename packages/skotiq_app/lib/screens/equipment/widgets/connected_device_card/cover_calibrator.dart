part of '../connected_device_card.dart';

extension _CoverCalibratorCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _coverCalibratorMetrics() {
    final state = ref.watch(coverCalibratorStateProvider);
    final capabilities = ref.watch(
      equipmentCoverCalibratorCapabilitiesProvider(state.deviceId ?? ''),
    );
    final snapshot = capabilities.valueOrNull;
    if (snapshot == null) {
      return [
        _DeviceMetric(
          value: capabilities.hasError ? 'Unavailable' : null,
          label: 'Capabilities',
        ),
      ];
    }
    return [
      if (snapshot.coverPresent)
        _DeviceMetric(
          value: _coverStatusLabel(
            snapshot.coverStatus ?? CoverStatus.unknown,
          ),
          label: 'Cover',
        ),
      if (snapshot.calibratorPresent) ...[
        _DeviceMetric(
          value: _calibratorStatusLabel(snapshot.calibratorStatus),
          label: 'Light',
        ),
        _DeviceMetric(
          // Brightness is a driver reading. A calibrator that reports no
          // brightness, or no brightness scale, must read "—" — showing
          // "0/0" or "0/100" claims the panel is measurably dark when the
          // truth is that nothing was measured.
          value: _calibratorBrightnessLevel(snapshot),
          unit: _calibratorBrightnessScale(snapshot),
          label: 'Brightness',
        ),
      ],
      if (!snapshot.coverPresent && !snapshot.calibratorPresent)
        _DeviceMetric(
          value: 'None reported',
          label: 'Capabilities',
        ),
    ];
  }

  List<Widget> _coverCalibratorActions(SkotiqColors colors) {
    final state = ref.watch(coverCalibratorStateProvider);
    final capabilities = ref.watch(
      equipmentCoverCalibratorCapabilitiesProvider(state.deviceId ?? ''),
    );
    final snapshot = capabilities.valueOrNull;
    if (snapshot == null) return [];
    final connected = state.connectionState == DeviceConnectionState.connected;
    final coverStatus = snapshot.coverStatus;
    final coverCanMove =
        coverStatus == CoverStatus.open || coverStatus == CoverStatus.closed;
    final calibratorStatus = snapshot.calibratorStatus;
    final calibratorCanToggle = calibratorStatus == CalibratorStatus.off ||
        calibratorStatus == CalibratorStatus.ready ||
        calibratorStatus == CalibratorStatus.notReady;
    final calibratorOn = calibratorStatus == CalibratorStatus.ready ||
        calibratorStatus == CalibratorStatus.notReady;
    return [
      if (snapshot.coverPresent)
        _ActionButton(
          label: switch (coverStatus) {
            CoverStatus.open => 'Close cover',
            CoverStatus.closed => 'Open cover',
            CoverStatus.moving => 'Cover Moving',
            _ => 'Cover unavailable',
          },
          onTap: connected && coverCanMove && !_coverCalibratorCommandInFlight
              ? () => _handleCoverToggle(coverStatus == CoverStatus.open)
              : null,
          colors: colors,
        ),
      if (snapshot.coverPresent && snapshot.calibratorPresent)
        const SizedBox(width: 8),
      if (snapshot.calibratorPresent)
        _ActionButton(
          label: calibratorOn ? 'Light off' : 'Light on',
          onTap: connected &&
                  calibratorCanToggle &&
                  (calibratorOn || snapshot.maxBrightness > 0) &&
                  !_coverCalibratorCommandInFlight
              ? () => _handleCalibratorToggle(
                    isOn: calibratorOn,
                    brightness: snapshot.brightness,
                    maxBrightness: snapshot.maxBrightness,
                  )
              : null,
          colors: colors,
        ),
    ];
  }

  List<(String, String)> _coverCalibratorTelemetry(SkotiqColors colors) {
    final state = ref.watch(coverCalibratorStateProvider);
    final capabilities = ref.watch(
      equipmentCoverCalibratorCapabilitiesProvider(state.deviceId ?? ''),
    );
    final snapshot = capabilities.valueOrNull;
    if (snapshot == null) {
      return [
        ('Device id', state.deviceId ?? 'Unknown'),
        ('Capabilities', capabilities.hasError ? 'Unavailable' : 'Loading...'),
      ];
    }
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      if (snapshot.coverPresent)
        (
          'Cover Status',
          _coverStatusLabel(
            snapshot.coverStatus ?? CoverStatus.unknown,
          )
        ),
      if (snapshot.calibratorPresent) ...[
        ('Calibrator', _calibratorStatusLabel(snapshot.calibratorStatus)),
        (
          'Brightness',
          '${snapshot.brightness ?? 0} / '
              '${snapshot.maxBrightness}'
        ),
      ],
      if (!snapshot.coverPresent && !snapshot.calibratorPresent)
        ('Capabilities', 'No cover or calibrator reported'),
    ];
  }

  /// Re-read the cover/calibrator after a command so the card shows what the
  /// device now reports; the host's poll and the runtime channel keep it
  /// current after that.
  void _refreshCoverCalibrator(String deviceId) {
    unawaited(
      refreshCoverCalibratorSnapshot(
        ProviderScope.containerOf(context, listen: false),
        deviceId,
      ).catchError((Object _) {
        return null;
      }),
    );
  }

  bool _isCurrentCoverCalibrator(
    AsyncScope<SkotiqBackend> command,
    String deviceId,
  ) =>
      command.isCurrent &&
      ref.read(coverCalibratorStateProvider).deviceId == deviceId;

  Future<void> _handleCoverToggle(bool isOpen) async {
    final coverState = ref.read(coverCalibratorStateProvider);
    final deviceId = coverState.deviceId;
    if (deviceId == null ||
        coverState.connectionState != DeviceConnectionState.connected) {
      return;
    }
    final command = _beginCoverCalibratorCommand();
    if (command == null) return;
    try {
      if (isOpen) {
        await command.value.coverClose(deviceId);
      } else {
        await command.value.coverOpen(deviceId);
      }
      if (mounted && _isCurrentCoverCalibrator(command, deviceId)) {
        ref
            .read(coverCalibratorStateProvider.notifier)
            .updateCoverStatus(CoverStatus.moving);
        _refreshCoverCalibrator(deviceId);
        context.showSuccessSnackBar(isOpen ? 'Closing cover' : 'Opening cover');
      }
    } catch (e) {
      if (mounted && command.isCurrent) {
        context
            .showErrorSnackBar('Cover operation failed: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  Future<void> _handleCalibratorToggle({
    required bool isOn,
    required int? brightness,
    required int maxBrightness,
  }) async {
    final state = ref.read(coverCalibratorStateProvider);
    final deviceId = state.deviceId;
    if (deviceId == null ||
        state.connectionState != DeviceConnectionState.connected) {
      return;
    }
    final command = _beginCoverCalibratorCommand();
    if (command == null) return;
    try {
      if (isOn) {
        await command.value.calibratorOff(deviceId);
        if (mounted && _isCurrentCoverCalibrator(command, deviceId)) {
          ref
              .read(coverCalibratorStateProvider.notifier)
              .updateCalibratorStatus(CalibratorStatus.off);
          _refreshCoverCalibrator(deviceId);
          context.showSuccessSnackBar('Calibrator light off');
        }
      } else {
        if (maxBrightness <= 0) {
          throw StateError('The driver did not report a usable brightness');
        }
        final target = brightness != null && brightness > 0
            ? brightness.clamp(1, maxBrightness).toInt()
            : maxBrightness > 0
                ? (maxBrightness / 2).round().clamp(1, maxBrightness).toInt()
                : 1;
        await command.value.calibratorOn(deviceId, target);
        if (mounted && _isCurrentCoverCalibrator(command, deviceId)) {
          final notifier = ref.read(coverCalibratorStateProvider.notifier);
          notifier.updateBrightness(target);
          notifier.updateCalibratorStatus(CalibratorStatus.notReady);
          _refreshCoverCalibrator(deviceId);
          context.showSuccessSnackBar(
            'Calibrator light requested at brightness $target',
          );
        }
      }
    } catch (e) {
      if (mounted && command.isCurrent) {
        context.showErrorSnackBar(
            'Calibrator operation failed: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  void _showCoverCalibratorSettingsDialog() async {
    final state = ref.read(coverCalibratorStateProvider);
    final deviceId = state.deviceId;
    if (deviceId == null ||
        state.connectionState != DeviceConnectionState.connected) {
      if (mounted) {
        context.showErrorSnackBar('Calibrator is not connected');
      }
      return;
    }
    CoverCalibratorCapabilitySnapshot? capabilities;
    try {
      capabilities = await ref.read(
        equipmentCoverCalibratorCapabilitiesProvider(deviceId).future,
      );
    } catch (e) {
      if (mounted) {
        context.showErrorSnackBar(
            'Could not read calibrator capabilities: ${userFacingError(e)}');
      }
      return;
    }
    if (!mounted ||
        ref.read(coverCalibratorStateProvider).deviceId != deviceId) {
      return;
    }
    if (capabilities == null ||
        !capabilities.calibratorPresent ||
        capabilities.maxBrightness <= 0) {
      context.showErrorSnackBar(
        'This device does not report a controllable calibrator light.',
      );
      return;
    }
    final maxBrightness = capabilities.maxBrightness;
    final currentBrightness = capabilities.brightness ?? 0;
    var brightnessText = (currentBrightness > 0
            ? currentBrightness
            : (maxBrightness / 2).round().clamp(1, maxBrightness))
        .toString();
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
              title: 'Calibrator configuration',
              icon: LucideIcons.lamp,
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
                          final target = int.tryParse(brightnessText.trim());
                          if (target == null) {
                            setState(() => errorText =
                                'Brightness must be a whole number.');
                            return;
                          }
                          if (target < 0 || target > maxBrightness) {
                            setState(() =>
                                errorText = 'Brightness must be between 0 and '
                                    '$maxBrightness.');
                            return;
                          }
                          setState(() {
                            errorText = null;
                            isSaving = true;
                          });
                          try {
                            // Awaited here so the dialog stays open and busy
                            // until the driver confirms; only then does it
                            // close. A failure keeps the typed value on screen
                            // and re-enables Save for a retry.
                            await _applyCalibratorBrightness(target);
                            if (!context.mounted || host.isStale) return;
                            Navigator.pop(context);
                            if (pageContext.mounted) {
                              pageContext.showSuccessSnackBar(
                                  'Calibrator brightness updated to $target');
                            }
                          } catch (e) {
                            if (!context.mounted || host.isStale) return;
                            setState(() {
                              isSaving = false;
                              errorText =
                                  'Failed to set brightness: ${userFacingError(e)}';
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
                  Text('Calibrator Brightness (0 - $maxBrightness):',
                      style: SkotiqTypography.bodySm
                          .copyWith(color: colors.textSecondary)),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: brightnessText,
                    onChanged: (value) => brightnessText = value,
                    enabled: !isSaving,
                    keyboardType: TextInputType.number,
                    style: SkotiqTypography.body
                        .copyWith(color: colors.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'Brightness',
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
            );
          });
        });
  }

  /// Apply a calibrator brightness to the hardware and mirror it into state.
  ///
  /// Throws on any failure (missing device id or a backend error) so the
  /// caller — the awaited calibrator dialog — can keep the dialog open, show
  /// the failure inline, and offer a retry. It deliberately shows NO snackbar
  /// of its own: the dialog owns the single success/failure surface.
  Future<void> _applyCalibratorBrightness(int brightness) async {
    final deviceId = ref.read(coverCalibratorStateProvider).deviceId;
    if (deviceId == null || deviceId.isEmpty) {
      throw StateError('Calibrator is not connected');
    }
    final capabilities = await ref.read(
      equipmentCoverCalibratorCapabilitiesProvider(deviceId).future,
    );
    if (capabilities == null || !capabilities.calibratorPresent) {
      throw StateError('This device has no controllable calibrator light');
    }
    if (brightness < 0 || brightness > capabilities.maxBrightness) {
      throw RangeError.range(
        brightness,
        0,
        capabilities.maxBrightness,
        'brightness',
      );
    }
    final backend = ref.read(backendProvider);
    await backend.calibratorOn(deviceId, brightness);
    if (!mounted ||
        ref.backendScopeOver(backend).isStale ||
        ref.read(coverCalibratorStateProvider).deviceId != deviceId) {
      return;
    }
    final notifier = ref.read(coverCalibratorStateProvider.notifier);
    notifier.updateBrightness(brightness);
    notifier.updateCalibratorStatus(CalibratorStatus.notReady);
    _refreshCoverCalibrator(deviceId);
  }

  String _coverStatusLabel(CoverStatus status) {
    switch (status) {
      case CoverStatus.open:
        return 'Open';
      case CoverStatus.closed:
        return 'Closed';
      case CoverStatus.moving:
        return 'Moving';
      case CoverStatus.notPresent:
        return 'Not present';
      case CoverStatus.unknown:
        return 'Unknown';
      case CoverStatus.error:
        return 'Error';
    }
  }

  String _calibratorStatusLabel(CalibratorStatus? status) {
    return switch (status) {
      CalibratorStatus.ready => 'ON',
      CalibratorStatus.notReady => 'WARMING',
      CalibratorStatus.off => 'OFF',
      CalibratorStatus.notPresent => 'NONE',
      CalibratorStatus.error => 'ERROR',
      CalibratorStatus.unknown || null => 'UNKNOWN',
    };
  }

  /// The calibrator's brightness LEVEL, or null when the driver reported none.
  ///
  /// `maxBrightness` arrives as 0 when neither the host payload nor the native
  /// capability probe carries a brightness scale, and `brightness` is null when
  /// the level itself is unreported. Either way there is no reading to show, so
  /// the readout renders the em dash rather than a fabricated "0/0".
  String? _calibratorBrightnessLevel(
      CoverCalibratorCapabilitySnapshot snapshot) {
    final isPowered = snapshot.calibratorStatus == CalibratorStatus.ready ||
        snapshot.calibratorStatus == CalibratorStatus.notReady;
    if (!isPowered) return null;
    final level = snapshot.brightness;
    if (level == null || snapshot.maxBrightness <= 0) return null;
    return '$level';
  }

  /// The `/max` half of the brightness reading, attached to the level as its
  /// unit. Null whenever the level itself is unknown.
  String? _calibratorBrightnessScale(
      CoverCalibratorCapabilitySnapshot snapshot) {
    if (_calibratorBrightnessLevel(snapshot) == null) return null;
    return '/${snapshot.maxBrightness}';
  }
}
