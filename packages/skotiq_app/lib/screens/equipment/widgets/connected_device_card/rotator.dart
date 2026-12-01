part of '../connected_device_card.dart';

extension _RotatorCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _rotatorMetrics() {
    final state = ref.watch(rotatorStateProvider);
    return [
      _DeviceMetric(
        value: state.position?.toStringAsFixed(1),
        unit: '°',
        label: 'Angle',
      ),
      _DeviceMetric(
        value: state.isMoving ? 'Moving' : 'Ready',
        label: 'State',
      ),
    ];
  }

  List<Widget> _rotatorActions(SkotiqColors colors) {
    // Keep the rotator's capability future warm so the "Rotate To Angle"
    // dialog observes the resolved min/maxAngleDeg window (it reads them
    // synchronously on open). capabilityRefreshOnConnectProvider only
    // invalidates on the connect edge; without an active watcher the
    // FutureProvider would be cold and the dialog would fall back to a
    // full 0..360 turn even on a bounded rotator.
    final state = ref.watch(rotatorStateProvider);
    final capabilities = ref.watch(
      equipmentRotatorCapabilitiesProvider(state.deviceId ?? ''),
    );
    final canMoveAbsolute = gateCapability<RotatorCapabilities>(
      capabilities,
      (caps) => caps.canMoveAbsolute,
    );
    final capabilitiesError = capabilities.whenOrNull(
      error: (error, _) => userFacingError(error),
    );
    final runRefusal = ref
        .watch(manualCommandRefusalProvider(RigActivity.rotatorMove))
        ?.message;
    return [
      _ActionButton(
        label: 'Rotate to…',
        onTap: state.connectionState == DeviceConnectionState.connected &&
                !state.isMoving &&
                canMoveAbsolute &&
                runRefusal == null
            ? () => _showRotateDialog(context)
            : null,
        tooltip: runRefusal ??
            (capabilitiesError == null
                ? null
                : "Could not read the rotator's capabilities: "
                    '$capabilitiesError'),
        colors: colors,
      ),
    ];
  }

  List<(String, String)> _rotatorTelemetry(SkotiqColors colors) {
    final state = ref.watch(rotatorStateProvider);
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      (
        'Mechanical Position',
        state.mechanicalPosition != null
            ? state.mechanicalPosition!.toStringAsFixed(2)
            : kReadoutUnknown
      ),
      ('Reversed', state.isReversed ? 'Yes' : 'No'),
    ];
  }

  void _showRotateDialog(BuildContext context) async {
    final rotatorState = ref.read(rotatorStateProvider);
    RotatorCapabilities? caps;
    String? capsError;
    final rotatorId = rotatorState.deviceId;
    if (rotatorId != null && rotatorId.isNotEmpty) {
      try {
        caps = await ref.read(
          equipmentRotatorCapabilitiesProvider(rotatorId).future,
        );
      } catch (e) {
        capsError = userFacingError(e);
      }
    }
    if (!context.mounted) return;
    final range = rotatorAngleRange(caps);
    final pageContext = context;
    await showHostBoundDialog<void>(
      context: context,
      ref: ref,
      barrierDismissible: false,
      builder: (dialogContext, host) => GoToPositionDialog<double>(
        title: 'Rotate to angle',
        fieldLabel: 'Angle',
        submitLabel: 'Rotate',
        busyLabel: 'Rotating...',
        unit: 'degrees',
        initialPosition: rotatorState.position,
        minPosition: range.min,
        maxPosition: range.max,
        notice: capsError == null
            ? null
            : "Could not read the rotator's range ($capsError). Angles "
                '${range.min.toStringAsFixed(0)} to '
                '${range.max.toStringAsFixed(0)} degrees are allowed.',
        onSubmit: (angle) async {
          await ref.read(deviceServiceProvider).moveRotatorTo(angle);
          if (!host.isStale && pageContext.mounted) {
            pageContext.showSuccessSnackBar(
              'Rotated to ${angle.toStringAsFixed(1)} degrees',
            );
          }
        },
        onHalt: caps?.canHalt == true
            ? () async {
                await ref.read(deviceServiceProvider).haltRotator();
                if (!host.isStale && pageContext.mounted) {
                  pageContext.showInfoSnackBar('Rotator halted');
                }
              }
            : null,
      ),
    );
  }

  void _showRotatorSettingsDialog() async {
    final rotatorState = ref.read(rotatorStateProvider);
    final originalReversed = rotatorState.isReversed;
    bool reversed = rotatorState.isReversed;
    bool isSaving = false;
    final pageContext = context;

    // Only expose the reverse toggle when the driver advertises reverse support
    // (IRotatorV3 CanReverse / Alpaca canreverse). Await the capability query:
    // reading valueOrNull synchronously disabled a supported rotator whenever
    // the dialog was opened before the async probe happened to finish.
    var canReverse = false;
    final deviceId = rotatorState.deviceId;
    if (deviceId != null && deviceId.isNotEmpty) {
      try {
        final caps = await ref.read(
          equipmentRotatorCapabilitiesProvider(deviceId).future,
        );
        canReverse = caps?.canReverse ?? false;
      } catch (_) {
        canReverse = false;
      }
    }
    if (!mounted) return;

    await showHostBoundDialog(
        context: context,
        ref: ref,
        builder: (ctx, host) {
          return StatefulBuilder(builder: (context, setState) {
            final colors = SkotiqColors.of(context);
            return SkotiqDialog(
              title: 'Rotator configuration',
              icon: LucideIcons.rotateCw,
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
                          if (reversed == originalReversed) {
                            Navigator.pop(context);
                            return;
                          }
                          setState(() => isSaving = true);
                          try {
                            await ref
                                .read(deviceServiceProvider)
                                .setRotatorReversed(reversed);
                            if (!context.mounted || host.isStale) return;
                            Navigator.pop(context);
                            if (pageContext.mounted) {
                              pageContext.showSuccessSnackBar(
                                'Rotator settings updated',
                              );
                            }
                          } catch (e) {
                            if (!context.mounted || host.isStale) return;
                            setState(() => isSaving = false);
                            context.showErrorSnackBar(
                              'Failed to set reverse direction: ${userFacingError(e)}',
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
                      Text('Reverse direction',
                          style: SkotiqTypography.body
                              .copyWith(color: colors.textPrimary)),
                      Switch(
                        value: reversed,
                        onChanged: canReverse && !isSaving
                            ? (val) => setState(() => reversed = val)
                            : null,
                        activeThumbColor: colors.primary,
                      ),
                    ],
                  ),
                  if (!canReverse) ...[
                    const SizedBox(height: 8),
                    Text(
                      'This rotator does not report reverse-direction support.',
                      style: SkotiqTypography.bodySm
                          .copyWith(color: colors.textMuted),
                    ),
                  ],
                ],
              ),
            );
          });
        });
  }
}
