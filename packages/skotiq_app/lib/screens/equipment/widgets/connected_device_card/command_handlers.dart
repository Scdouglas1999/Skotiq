part of '../connected_device_card.dart';

extension _ConnectedDeviceCommandHandlers on _ConnectedDeviceCardState {
  Future<void> _handleDisconnect() async {
    // Disconnecting a camera whose TEC is still active cuts cooler power
    // abruptly — gate with the shared cooled-camera confirm. Confirm BEFORE
    // _beginDeviceCommand so the card is not held busy while the dialog is up.
    if (widget.type == DeviceType.camera) {
      final proceed = await confirmDisconnectCooledCamera(context, ref);
      if (!proceed || !mounted) return;
    }
    final command = _beginDeviceCommand();
    if (command == null) return;
    final deviceService = ref.read(deviceServiceProvider);
    final deviceId = _currentCardDeviceId();
    try {
      await deviceService.disconnect(widget.type);
    } catch (e) {
      if (mounted && _isCurrentDevice(command, deviceId)) {
        context
            .showErrorSnackBar('Failed to disconnect: ${userFacingError(e)}');
      }
    } finally {
      _finishCommand(command);
    }
  }

  String? _currentCardDeviceId() => ref.read(widget.type.slot.state).deviceId;

  /// [command] is still the card's and the card still shows the device it was
  /// sent to.
  bool _isCurrentDevice(AsyncScope<SkotiqBackend> command, String? deviceId) =>
      command.isCurrent && _currentCardDeviceId() == deviceId;
}
