/// Types of long-running hardware operations that can be tracked.
enum OperationType {
  slewToTarget,
  autofocus,
  filterChange,
  plateSolve,
  cooling,
  warming,
  centeringLoop,
  domeSlew,
  parkMount,
  unparkMount,
  homeMount,
  dither,
  guideSettle,
  focuserMove,
  rotatorMove,
}

/// Human-readable labels for operation types.
extension OperationTypeLabel on OperationType {
  String get label {
    switch (this) {
      case OperationType.slewToTarget:
        return 'Slewing to target';
      case OperationType.autofocus:
        return 'Autofocus';
      case OperationType.filterChange:
        return 'Changing filter';
      case OperationType.plateSolve:
        return 'Plate solving';
      case OperationType.cooling:
        return 'Cooling camera';
      case OperationType.warming:
        return 'Warming camera';
      case OperationType.centeringLoop:
        return 'Centering target';
      case OperationType.domeSlew:
        return 'Slewing dome';
      case OperationType.parkMount:
        return 'Parking mount';
      case OperationType.unparkMount:
        return 'Unparking mount';
      case OperationType.homeMount:
        return 'Homing mount';
      case OperationType.dither:
        return 'Dithering';
      case OperationType.guideSettle:
        return 'Settling guiding';
      case OperationType.focuserMove:
        return 'Moving focuser';
      case OperationType.rotatorMove:
        return 'Rotating';
    }
  }

  String get activeLabel {
    switch (this) {
      case OperationType.slewToTarget:
        return 'Slewing...';
      case OperationType.autofocus:
        return 'Focusing...';
      case OperationType.filterChange:
        return 'Changing filter...';
      case OperationType.plateSolve:
        return 'Solving...';
      case OperationType.cooling:
        return 'Cooling...';
      case OperationType.warming:
        return 'Warming...';
      case OperationType.centeringLoop:
        return 'Centering...';
      case OperationType.domeSlew:
        return 'Dome moving...';
      case OperationType.parkMount:
        return 'Parking...';
      case OperationType.unparkMount:
        return 'Unparking...';
      case OperationType.homeMount:
        return 'Homing...';
      case OperationType.dither:
        return 'Dithering...';
      case OperationType.guideSettle:
        return 'Settling...';
      case OperationType.focuserMove:
        return 'Focusing...';
      case OperationType.rotatorMove:
        return 'Rotating...';
    }
  }
}

/// Where a device command reports the long-running operation it is doing,
/// so the operation bar shows it. Each started operation is completed by
/// the id [startOperation] returned.
abstract interface class OperationsSink {
  String startOperation({
    required OperationType type,
    required String description,
    double? progress,
    String? currentStep,
    bool canCancel = false,
  });

  void updateProgress(
    OperationType type, {
    double? progress,
    String? currentStep,
    String? operationId,
  });

  void completeOperation(OperationType type, {String? operationId});
}
