import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/backend/autofocus_result.dart';
import '../../models/backend/device_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../services/device_service/device_ports.dart';
import 'device_connection_notifier.dart';

// Note: All async callbacks and stream listeners check `mounted`
// before updating state to prevent updates after disposal.

final focuserStateProvider =
    StateNotifierProvider<FocuserStateNotifier, FocuserState>((ref) {
      return FocuserStateNotifier(ref);
    });

class FocuserStateNotifier extends DeviceSlotNotifier<FocuserState>
    implements FocuserStateSink {
  FocuserStateNotifier(Ref ref)
    : super(ref, DeviceType.focuser, const FocuserState());

  @override
  void setConnected({
    int? maxPosition,
    double? stepSize,
    bool? isAbsolute,
    bool? hasTemperature,
  }) {
    state = state.copyWith(
      connectionState: DeviceConnectionState.connected,
      maxPosition: maxPosition,
      stepSize: stepSize,
      isAbsolute: isAbsolute,
      hasTemperature: hasTemperature,
      clearError: true,
    );
  }

  /// Connected, with the travel and step size the focuser reported on this
  /// connect. An unknown one replaces what the slot held, which may be
  /// another focuser's.
  void setConnectedReporting({
    required int? maxPosition,
    required double? stepSize,
    required bool isAbsolute,
    required bool hasTemperature,
  }) {
    final s = state;
    state = FocuserState(
      connectionState: DeviceConnectionState.connected,
      deviceId: s.deviceId,
      deviceName: s.deviceName,
      position: s.position,
      maxPosition: maxPosition,
      stepSize: stepSize,
      isAbsolute: isAbsolute,
      hasTemperature: hasTemperature,
      temperature: s.temperature,
      isMoving: s.isMoving,
      autoReconnectEnabled: s.autoReconnectEnabled,
    );
  }

  @override
  void updatePosition(int position) {
    state = state.copyWith(position: position);
  }

  @override
  void updateTemperature(double temp) {
    state = state.copyWith(temperature: temp);
  }

  @override
  void setMoving(bool moving) {
    state = state.copyWith(isMoving: moving);
  }
}

/// The latest successful autofocus of this session, manual or from a run;
/// null until one succeeds.
final autofocusResultProvider = StateProvider<AutofocusResult?>((ref) => null);
