part of '../connected_device_card.dart';

extension _MountCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _mountMetrics() {
    final state = ref.watch(mountStateProvider);
    return [
      // Hours + minutes, degrees + arcminutes. A padded-colon sexagesimal
      // with seconds is one field too wide for a 378 px panel, and a cut-off
      // coordinate reads as a different one; the seconds live on Imaging's
      // mount tab.
      _DeviceMetric(
        value: state.ra != null ? CoordinateFormat.raCompact(state.ra!) : null,
        label: 'RA',
      ),
      _DeviceMetric(
        value:
            state.dec != null ? CoordinateFormat.decCompact(state.dec!) : null,
        label: 'Dec',
      ),
      _DeviceMetric(
        value: state.isHoming
            ? 'Homing'
            : state.isSlewing
                ? 'Slewing'
                : state.isParked
                    ? 'Parked'
                    : state.isTracking
                        ? 'Tracking'
                        : state.isAtHome
                            ? 'At home'
                            : state.homeUnconfirmed
                                ? 'Home (unconfirmed)'
                                : 'Idle',
        label: 'State',
      ),
    ];
  }

  List<Widget> _mountActions(SkotiqColors colors) {
    final state = ref.watch(mountStateProvider);
    final capabilities = ref.watch(
      equipmentMountCapabilitiesProvider(state.deviceId ?? ''),
    );
    final connected =
        state.connectionState == DeviceConnectionState.connected &&
            state.deviceId != null &&
            state.deviceId!.isNotEmpty;
    final canPark = gateCapability<MountCapabilities>(
      capabilities,
      (caps) => state.isParked ? caps.canUnpark : caps.canPark,
    );
    final canSetTracking = gateCapability<MountCapabilities>(
      capabilities,
      (caps) => caps.canSetTracking,
    );
    final canFindHome = gateCapability<MountCapabilities>(
      capabilities,
      (caps) => caps.canFindHome,
    );
    final canFlip = gateCapability<MountCapabilities>(
      capabilities,
      (caps) =>
          caps.isEquatorial &&
          caps.canGetSideOfPier &&
          (caps.canSlew || caps.canSlewAsync),
    );
    final flipInProgress = ref.watch(isFlipInProgressProvider);
    final inputs = ref.watch(nightActionInputsProvider);
    final flipRefusal = manualActionDisabledReason(inputs, ManualActionId.flip);
    final runOwns = mountCommandRunRefusal(inputs)?.resolve(context.l10n);
    final homeBlockedReason = MountCommandService.homeUnavailableReason(
      mountState: state,
      isConnected: connected,
      canFindHome: canFindHome,
    );
    // Home sits next to Park: both put the mount somewhere known, and
    // keeping them together keeps the difference in view — Home leaves
    // the mount unparked and commandable.
    return [
      _ActionButton(
        label: state.isParked ? 'Unpark' : 'Park',
        onTap: connected &&
                canPark &&
                !state.isSlewing &&
                !state.isHoming &&
                !flipInProgress &&
                !_mountCommandInFlight
            ? _handleTogglePark
            : null,
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: 'Home',
        tooltip: homeBlockedReason ??
            runOwns ??
            'Send the mount to its home position. It stays unparked.',
        onTap: homeBlockedReason == null &&
                runOwns == null &&
                !flipInProgress &&
                !_mountCommandInFlight
            ? _handleFindHome
            : null,
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: state.isTracking ? 'Stop Tracking' : 'Track',
        tooltip: runOwns,
        onTap: connected &&
                runOwns == null &&
                canSetTracking &&
                !state.isSlewing &&
                !state.isHoming &&
                !flipInProgress &&
                !_mountCommandInFlight
            ? () => _handleToggleTracking(state.isTracking)
            : null,
        colors: colors,
      ),
      const SizedBox(width: 8),
      _ActionButton(
        label: 'Flip',
        onTap: connected &&
                canFlip &&
                state.isTracking &&
                !state.isParked &&
                !state.isSlewing &&
                state.ra != null &&
                state.dec != null &&
                flipRefusal == null &&
                !_mountCommandInFlight
            ? _handleManualMeridianFlip
            : null,
        colors: colors,
      ),
    ];
  }

  List<(String, String)> _mountTelemetry(SkotiqColors colors) {
    final state = ref.watch(mountStateProvider);
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      ('RA', state.ra?.toStringAsFixed(4) ?? kReadoutUnknown),
      ('Dec', state.dec?.toStringAsFixed(4) ?? kReadoutUnknown),
      (
        'Altitude',
        state.altitude != null
            ? state.altitude!.toStringAsFixed(2)
            : kReadoutUnknown
      ),
      (
        'Azimuth',
        state.azimuth != null
            ? state.azimuth!.toStringAsFixed(2)
            : kReadoutUnknown
      ),
      ('Side of pier', state.sideOfPier.label ?? 'Unknown'),
      (
        'Tracking rate',
        state.trackingRate?.name.toUpperCase() ?? kReadoutUnknown,
      ),
    ];
  }

  Future<void> _handleTogglePark() async {
    final command = _beginMountCommand();
    if (command == null) return;
    final mountService = ref.read(mountCommandServiceProvider);
    try {
      final result = await mountService.togglePark();
      if (mounted && command.isCurrent) {
        context.showCommandActionResult(result);
      }
    } finally {
      _finishCommand(command);
    }
  }

  Future<void> _handleFindHome() async {
    final command = _beginMountCommand();
    if (command == null) return;
    final mountService = ref.read(mountCommandServiceProvider);
    try {
      final result = await mountService.findHome();
      if (mounted && command.isCurrent) {
        context.showCommandActionResult(result);
      }
    } finally {
      _finishCommand(command);
    }
  }

  Future<void> _handleToggleTracking(bool currentlyTracking) async {
    final command = _beginMountCommand();
    if (command == null) return;
    final mountService = ref.read(mountCommandServiceProvider);
    try {
      final result = await mountService.setTracking(!currentlyTracking);
      if (mounted && command.isCurrent) {
        context.showCommandActionResult(result);
      }
    } finally {
      _finishCommand(command);
    }
  }

  /// Manually trigger a meridian flip now (outside the sequencer's automatic
  /// watchdog). Flips and re-points to the mount's current sky position. The
  /// manual path a remote operator needs when stalled at the meridian.
  Future<void> _handleManualMeridianFlip() async {
    final command = _beginMountCommand();
    if (command == null) return;
    try {
      final outcome = await confirmAndFlipNow(context, ref);
      if (outcome == null || !mounted || command.isStale) return;
      final error = outcome.error;
      if (error != null) {
        context.showErrorSnackBar(error.resolve(context.l10n));
      } else if (outcome.runRequest) {
        context.showInfoSnackBar(
          'Flip requested: the sequence flips at its next safe point',
        );
      } else {
        context.showSuccessSnackBar('Meridian flip completed');
      }
    } finally {
      _finishCommand(command);
    }
  }

  /// The mount's meridian flips are the run's: every run arms its own flip
  /// trigger from Settings > Sequencer > Meridian flip, so this dialog holds
  /// no flip settings of its own and points there.
  void _showMountSettingsDialog() async {
    final pageContext = context;
    await showHostBoundDialog(
      context: context,
      ref: ref,
      builder: (ctx, _) {
        final colors = SkotiqColors.of(ctx);
        return SkotiqDialog(
          title: 'Mount configuration',
          icon: LucideIcons.compass,
          width: 400,
          actions: [
            SkotiqButton(
              onPressed: () => Navigator.pop(ctx),
              label: 'Close',
              variant: ButtonVariant.ghost,
              size: ButtonSize.small,
            ),
            SkotiqButton(
              onPressed: () {
                Navigator.pop(ctx);
                if (pageContext.mounted) {
                  openMeridianFlipSettings(pageContext);
                }
              },
              label: 'Open meridian flip settings',
              variant: ButtonVariant.primary,
              size: ButtonSize.small,
            ),
          ],
          child: Text(
            kMeridianFlipSettingsPointer,
            style: SkotiqTypography.body.copyWith(color: colors.textSecondary),
          ),
        );
      },
    );
  }
}
