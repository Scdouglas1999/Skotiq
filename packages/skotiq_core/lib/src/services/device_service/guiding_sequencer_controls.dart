part of '../device_service.dart';

extension _DeviceServiceGuidingSequencerControls on DeviceService {
  /// Refuse a guiding command when no guider is connected. The host picks
  /// which guider answers; this only keeps a command off a rig with none.
  void _requireConnectedGuider() {
    final deviceId = _connectedDeviceIdFor(DeviceType.guider);
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No guider connected');
    }
  }

  Future<void> _stopGuiding() async {
    _requireConnectedGuider();

    await _backend.guiderStopGuiding();

    _ports.guiderSink.setGuiding(false);
  }

  Future<void> _requestSequenceMeridianFlip() async {
    await _backend.sequencerRequestMeridianFlip();
  }
}
