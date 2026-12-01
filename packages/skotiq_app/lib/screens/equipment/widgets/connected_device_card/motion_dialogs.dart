// ignore_for_file: invalid_use_of_protected_member
// Move, rotate and dome-slew command dialogs.
part of '../connected_device_card.dart';

extension _ConnectedDeviceMotionDialogs on _ConnectedDeviceCardState {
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
        initialPosition: focuserState.position ?? 0,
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
        initialPosition: rotatorState.position ?? 0.0,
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
}
