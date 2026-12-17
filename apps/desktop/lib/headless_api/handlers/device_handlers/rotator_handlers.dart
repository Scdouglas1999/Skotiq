part of '../device_handlers.dart';

extension RotatorDeviceHandlers on DeviceHandlers {
  Future<Response> handleRotatorMoveTo(Request request) async {
    _logInfo('[API] POST /api/rotator/move-to');
    final RotatorMoveToRequest(:deviceId, :angle) = await readBody(
      request,
      RotatorMoveToRequest.fromBody,
    );

    await runDeviceCommand(
      deviceId,
      () => deviceCommandsOf(container).rotatorMoveTo(deviceId, angle),
    );

    return jsonOk({'status': 'moving', ...cameraInUseField(container)});
  }

  Future<Response> handleRotatorMoveRelative(Request request) async {
    _logInfo('[API] POST /api/rotator/move-relative');
    final RotatorMoveRelativeRequest(:deviceId, :delta) = await readBody(
      request,
      RotatorMoveRelativeRequest.fromBody,
    );

    await runDeviceCommand(
      deviceId,
      () => deviceCommandsOf(container).rotatorMoveRelative(deviceId, delta),
    );

    return jsonOk({'status': 'moving', ...cameraInUseField(container)});
  }

  Future<Response> handleRotatorGetStatus(Request request) async {
    final deviceId = request.url.queryParameters['deviceId']?.trim() ?? '';
    if (deviceId.isEmpty) {
      throw BadRequestError(
        field: 'deviceId',
        expected: 'string',
        message: "Missing 'deviceId' query parameter",
      );
    }

    final backend = container.read(deviceBackendProvider);
    final status = await backend.getRotatorStatus(deviceId);

    return jsonOk(status.toJson());
  }

  Future<Response> handleRotatorHalt(Request request) async {
    _logInfo('[API] POST /api/rotator/halt');
    final DeviceCommand(:deviceId) = await readBody(
      request,
      DeviceCommand.fromBody,
    );

    await runDeviceCommand(
      deviceId,
      () => deviceCommandsOf(container).rotatorHalt(deviceId),
    );

    return jsonOk({'status': 'halted'});
  }

  /// POST /api/rotator/set-reverse — write the driver's reverse-direction
  /// flag (IRotatorV3 `Reverse`). Only valid when the driver reports
  /// `canReverse`; unsupported drivers surface the backend error.
  Future<Response> handleRotatorSetReverse(Request request) async {
    _logInfo('[API] POST /api/rotator/set-reverse');
    final RotatorReverseRequest(:deviceId, :reverse) = await readBody(
      request,
      RotatorReverseRequest.fromBody,
    );

    await runDeviceCommand(
      deviceId,
      () => deviceCommandsOf(container).rotatorSetReverse(deviceId, reverse),
    );

    return jsonOk({'status': 'ok', 'reverse': reverse});
  }

  /// POST /api/rotator/sync — sync rotator reported sky angle to the supplied
  /// position angle (degrees) without moving the hardware. Used by the "Sync
  /// to image PA" workflow after a plate solve.
  ///
  /// Why this isn't a synonym for /api/rotator/move-to: ASCOM IRotatorV3
  /// separates Sync (mechanical-vs-sky offset adjustment) from MoveAbsolute
  /// (motion). Conflating them would slew the rotator every time the operator
  /// hit "Sync to image", which is the opposite of the intended effect.
  ///
  /// Body: `{deviceId, positionAngle}` — `positionAngle` is the canonical
  /// field; `angle` is accepted as an alias for compatibility with older
  /// clients that mirrored the move-to body shape.
  Future<Response> handleRotatorSync(Request request) async {
    _logInfo('[API] POST /api/rotator/sync');
    final RotatorSyncRequest(:deviceId, positionAngle: pa) = await readBody(
      request,
      RotatorSyncRequest.fromBody,
    );

    await runDeviceCommand(
      deviceId,
      () => deviceCommandsOf(container).rotatorSyncToPa(deviceId, pa),
    );

    return jsonOk({'status': 'synced'});
  }
}
