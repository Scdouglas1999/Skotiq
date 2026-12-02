part of '../connected_device_card.dart';

extension _GuiderCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _guiderMetrics() {
    final state = ref.watch(guiderStateProvider);
    final activity = ref.watch(phd2StateProvider);
    final scale = ref.watch(guideScaleProvider);
    final total =
        state.rmsTotal == null ? null : guideDistance(state.rmsTotal!, scale);
    final ra = state.rmsRa == null ? null : guideDistance(state.rmsRa!, scale);
    return [
      _DeviceMetric(
        value: total?.value.toStringAsFixed(2),
        unit: (total ?? guideDistance(0, scale)).unit,
        label: 'RMS total',
      ),
      _DeviceMetric(
        value: ra?.value.toStringAsFixed(2),
        unit: (ra ?? guideDistance(0, scale)).unit,
        label: 'RMS RA',
      ),
      _DeviceMetric(
        value: context.l10n.text(
          guiderStateLabel(activity,
                  cameraLost: ref.watch(guiderLoopingCameraLostProvider))
              .$1,
        ),
        label: 'State',
      ),
    ];
  }

  List<Widget> _guiderActions(SkotiqColors colors) {
    final state = ref.watch(guiderStateProvider);
    return [
      _ActionButton(
        label: state.isGuiding ? 'Stop' : 'Start guiding',
        onTap: state.connectionState == DeviceConnectionState.connected &&
                state.deviceId != null &&
                state.deviceId!.isNotEmpty &&
                !state.isCalibrating &&
                !_deviceCommandInFlight
            ? () => _handleToggleGuiding(state.isGuiding)
            : null,
        colors: colors,
      ),
    ];
  }

  List<(String, String)> _guiderTelemetry(SkotiqColors colors) {
    final state = ref.watch(guiderStateProvider);
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      (
        'RA RMS',
        state.rmsRa != null
            ? guideDistanceText(
                state.rmsRa!,
                ref.watch(guideScaleProvider),
                decimals: 3,
              )
            : kReadoutUnknown
      ),
      (
        'Dec RMS',
        state.rmsDec != null
            ? guideDistanceText(
                state.rmsDec!,
                ref.watch(guideScaleProvider),
                decimals: 3,
              )
            : kReadoutUnknown
      ),
      ('Calibrating', state.isCalibrating ? 'Yes' : 'No'),
    ];
  }

  Future<void> _handleToggleGuiding(bool currentlyGuiding) async {
    final command = _beginDeviceCommand();
    if (command == null) return;
    final guider = ref.read(phd2ControllerProvider);
    final deviceId = ref.read(guiderStateProvider).deviceId;
    try {
      if (currentlyGuiding) {
        await guider.stopGuiding();
        if (mounted && _isCurrentDevice(command, deviceId)) {
          context.showSuccessSnackBar('Guiding stopped');
        }
      } else {
        await guider.startGuiding();
        if (mounted && _isCurrentDevice(command, deviceId)) {
          context.showSuccessSnackBar('Guiding started');
        }
      }
    } catch (e) {
      if (mounted && _isCurrentDevice(command, deviceId)) {
        context.showErrorSnackBar(
            'Guiding operation failed: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }
}
