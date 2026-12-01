import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/backend/device_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../services/device_service/device_ports.dart';
import 'device_connection_notifier.dart';

// Note: All async callbacks and stream listeners check `mounted`
// before updating state to prevent updates after disposal.

final rotatorStateProvider =
    StateNotifierProvider<RotatorStateNotifier, RotatorState>((ref) {
      return RotatorStateNotifier(ref);
    });

class RotatorStateNotifier extends DeviceSlotNotifier<RotatorState>
    implements RotatorStateSink {
  RotatorStateNotifier(Ref ref)
    : super(ref, DeviceType.rotator, const RotatorState());

  @override
  void updatePosition(double position, {double? mechanicalPosition}) {
    state = state.copyWith(
      position: position,
      mechanicalPosition: mechanicalPosition,
    );
  }

  @override
  void setMoving(bool moving) {
    state = state.copyWith(isMoving: moving);
  }

  @override
  void setReversed(bool reversed) {
    state = state.copyWith(isReversed: reversed);
  }
}
