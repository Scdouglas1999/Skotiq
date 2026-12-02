part of '../device_handlers.dart';

extension MountDeviceHandlers on DeviceHandlers {
  Future<Response> handleMountSlew(Request request) async {
    _logInfo('[API] POST /api/mount/slew');
    final MountSlewRequest(:deviceId, :ra, :dec, :guiderSilentOk) =
        await readBody(request, MountSlewRequest.fromBody);

    final backend = container.read(deviceBackendProvider);
    final guider = await goToFields(
      container.read,
      () => backend.mountSlewToCoordinates(
        deviceId,
        ra,
        dec,
        guiderSilentOk: guiderSilentOk,
      ),
      untilStopped: () => mountStopped(backend, deviceId),
    );

    return jsonOk({'status': 'slewing', ...guider});
  }

  Future<Response> handleMountSync(Request request) async {
    _logInfo('[API] POST /api/mount/sync');
    final MountSyncRequest(:deviceId, :ra, :dec) = await readBody(
      request,
      MountSyncRequest.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    await backend.mountSync(deviceId, ra, dec);

    return jsonOk({'status': 'synced'});
  }

  Future<Response> handleMountPark(Request request) async {
    _logInfo('[API] POST /api/mount/park');
    final MountParkRequest(:deviceId, :forSafety) = await readBody(
      request,
      MountParkRequest.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    final guider = await mountMoveFields(
      'park',
      () => backend.mountPark(deviceId, forSafety: forSafety),
    );

    return jsonOk({'status': 'parking', ...guider});
  }

  Future<Response> handleMountUnpark(Request request) async {
    _logInfo('[API] POST /api/mount/unpark');
    final DeviceCommand(:deviceId) = await readBody(
      request,
      DeviceCommand.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    await backend.mountUnpark(deviceId);

    return jsonOk({'status': 'unparked'});
  }

  Future<Response> handleMountSetTracking(Request request) async {
    _logInfo('[API] POST /api/mount/tracking');
    final MountTrackingRequest(:deviceId, :enabled) = await readBody(
      request,
      MountTrackingRequest.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    await backend.mountSetTracking(deviceId, enabled);

    return jsonOk({'status': 'ok'});
  }

  Future<Response> handleMountPulseGuide(Request request) async {
    _logInfo('[API] POST /api/mount/pulse-guide');
    final MountPulseGuideRequest(:deviceId, :direction, :durationMs) =
        await readBody(request, MountPulseGuideRequest.fromBody);

    final backend = container.read(deviceBackendProvider);
    await backend.mountPulseGuide(
      deviceId: deviceId,
      direction: direction,
      durationMs: durationMs,
    );

    return jsonOk({'status': 'ok'});
  }

  Future<Response> handleMountAbort(Request request) async {
    _logInfo('[API] POST /api/mount/abort');
    final DeviceCommand(:deviceId) = await readBody(
      request,
      DeviceCommand.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    await backend.mountAbort(deviceId);

    return jsonOk({'status': 'aborted'});
  }

  /// GET `/api/mount/site-capabilities` — which directions this driver can
  /// honor, so a remote client can gray out what will not work rather than
  /// offering it and reporting a failure afterwards.
  Future<Response> handleMountSiteCapabilities(Request request) async {
    final backend = container.read(deviceBackendProvider);
    final deviceId = _requireQueryDeviceId(request);
    return jsonOk((await backend.mountSiteCapabilities(deviceId)).toJson());
  }

  /// GET `/api/mount/site` — the site the mount itself holds. Longitude is
  /// EAST-positive, matching every other coordinate this API carries.
  Future<Response> handleMountGetSite(Request request) async {
    final backend = container.read(deviceBackendProvider);
    final deviceId = _requireQueryDeviceId(request);
    return jsonOk((await backend.mountGetSite(deviceId)).toJson());
  }

  /// POST `/api/mount/site` — write a site into the mount.
  Future<Response> handleMountSetSite(Request request) async {
    _logInfo('[API] POST /api/mount/site');
    final MountSetSiteRequest(
      :deviceId,
      :latitudeDeg,
      :longitudeDeg,
      :elevationM,
    ) = await readBody(
      request,
      MountSetSiteRequest.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    await backend.mountSetSite(deviceId, latitudeDeg, longitudeDeg, elevationM);
    return jsonOk({'status': 'ok'});
  }

  /// GET `/api/mount/time` — the mount's own clock.
  Future<Response> handleMountGetTime(Request request) async {
    final backend = container.read(deviceBackendProvider);
    final deviceId = _requireQueryDeviceId(request);
    return jsonOk((await backend.mountGetTime(deviceId)).toJson());
  }

  /// POST `/api/mount/time` — write a clock into the mount. `utcOffsetHours`
  /// is east of UTC in the ordinary sense: US Eastern Standard is -5.
  Future<Response> handleMountSetTime(Request request) async {
    _logInfo('[API] POST /api/mount/time');
    final MountSetTimeRequest(:deviceId, :utcUnixSeconds, :utcOffsetHours) =
        await readBody(request, MountSetTimeRequest.fromBody);

    final backend = container.read(deviceBackendProvider);
    await backend.mountSetTime(deviceId, utcUnixSeconds, utcOffsetHours);
    return jsonOk({'status': 'ok'});
  }

  /// The `deviceId` query parameter, or a 400 naming it.
  String _requireQueryDeviceId(Request request) {
    final deviceId = (request.url.queryParameters['deviceId'] ?? '').trim();
    if (deviceId.isEmpty) {
      throw BadRequestError(
        field: 'deviceId',
        expected: 'string',
        message: "Missing 'deviceId' query parameter",
      );
    }
    return deviceId;
  }

  Future<Response> handleMountGetStatus(Request request) async {
    final backend = container.read(deviceBackendProvider);

    var deviceId = request.url.queryParameters['deviceId'] ?? '';
    if (deviceId.isEmpty) {
      final mountId = await resolveMount(container);
      if (mountId == null) {
        throw BadRequestError(
          field: 'deviceId',
          expected: 'string',
          message:
              'deviceId query parameter is required (no mount is connected)',
        );
      }
      deviceId = mountId;
    }

    final status = await backend.getMountStatus(deviceId);

    return jsonOk(status.toJson());
  }

  Future<Response> handleMountSetTrackingRate(Request request) async {
    _logInfo('[API] POST /api/mount/set-tracking-rate');
    final MountTrackingRateRequest(:deviceId, :rate) = await readBody(
      request,
      MountTrackingRateRequest.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    await backend.mountSetTrackingRate(deviceId, rate);

    return jsonOk({'status': 'ok'});
  }

  Future<Response> handleMountMoveAxis(Request request) async {
    _logInfo('[API] POST /api/mount/move-axis');
    final MountMoveAxisRequest(:deviceId, :axis, :rate, :rateIndex) =
        await readBody(request, MountMoveAxisRequest.fromBody);

    final backend = container.read(deviceBackendProvider);
    await container
        .read(hostJogHoldsProvider)
        .move(
          deviceId,
          axis,
          rate,
          () =>
              backend.mountMoveAxis(deviceId, axis, rate, rateIndex: rateIndex),
        );

    return jsonOk({'status': 'ok'});
  }

  Future<Response> handleMountSlewAltAz(Request request) async {
    _logInfo('[API] POST /api/mount/slew-alt-az');
    final MountSlewAltAzRequest(
      :deviceId,
      :altitude,
      :azimuth,
      :guiderSilentOk,
    ) = await readBody(
      request,
      MountSlewAltAzRequest.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    final guider = await goToFields(
      container.read,
      () => backend.mountSlewAltAz(
        deviceId,
        altitude,
        azimuth,
        guiderSilentOk: guiderSilentOk,
      ),
      untilStopped: () => mountStopped(backend, deviceId),
    );

    return jsonOk({'status': 'slewing', ...guider});
  }

  /// POST `/api/mount/home` (and its older spelling `/api/mount/find-home`).
  ///
  /// Sends the mount to its home position. Homing is not parking: the mount
  /// is left unparked and commandable. Answers once the driver has accepted
  /// the command (`status: homing`); progress and arrival come from
  /// `GET /api/mount/status` (`slewing`, `atHome`, and
  /// `availability.at_home`, which says whether the driver can report
  /// arrival at all).
  ///
  /// * 400 `capability_unsupported` — the mount has no home position.
  /// * 409 `mount_parked` — the mount is parked; it is NOT unparked here,
  ///   the client unparks it first.
  Future<Response> handleMountHome(Request request) async {
    _logInfo('[API] POST /${request.url.path}');
    final DeviceCommand(:deviceId) = await readBody(
      request,
      DeviceCommand.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    final capabilities = await backend.getMountCapabilities(deviceId);
    if (capabilities == null) {
      throw HandlerFailure(
        code: 'capabilities_unavailable',
        statusCode: 409,
        message:
            'Mount $deviceId did not report its capabilities; check that it '
            'is connected before sending it home',
        details: {'deviceId': deviceId},
      );
    }
    if (!capabilities.canFindHome) {
      throw HandlerFailure(
        code: 'capability_unsupported',
        statusCode: 400,
        message:
            'Mount $deviceId cannot find home: its driver does not report a '
            'home position (canFindHome is false)',
        details: {'deviceId': deviceId, 'capability': 'canFindHome'},
      );
    }
    final status = await backend.getMountStatus(deviceId);
    if (status.parked) {
      throw HandlerFailure(
        code: 'mount_parked',
        statusCode: 409,
        message: 'Mount $deviceId is parked. Unpark it before sending it home.',
        details: {'deviceId': deviceId},
      );
    }

    final guider = await mountMoveFields(
      'home',
      () => backend.mountFindHome(deviceId),
    );

    return jsonOk({'status': 'homing', ...guider});
  }

  /// POST `/api/mount/set-park`.
  ///
  /// Stores the mount's current position as its park position. Nothing moves
  /// and the mount is not parked.
  ///
  /// * 400 `capability_unsupported` — the driver cannot set park.
  /// * 409 `mount_slewing` — the mount is moving; the position it passes
  ///   through is not one the client chose.
  Future<Response> handleMountSetPark(Request request) async {
    _logInfo('[API] POST /api/mount/set-park');
    final DeviceCommand(:deviceId) = await readBody(
      request,
      DeviceCommand.fromBody,
    );

    final backend = container.read(deviceBackendProvider);
    final capabilities = await backend.getMountCapabilities(deviceId);
    if (capabilities == null) {
      throw HandlerFailure(
        code: 'capabilities_unavailable',
        statusCode: 409,
        message:
            'Mount $deviceId did not report its capabilities; check that it '
            'is connected before setting its park position',
        details: {'deviceId': deviceId},
      );
    }
    if (!capabilities.canSetPark) {
      throw HandlerFailure(
        code: 'capability_unsupported',
        statusCode: 400,
        message:
            'Mount $deviceId cannot set its park position: its driver does '
            'not support it (canSetPark is false)',
        details: {'deviceId': deviceId, 'capability': 'canSetPark'},
      );
    }
    final status = await backend.getMountStatus(deviceId);
    if (status.slewing) {
      throw HandlerFailure(
        code: 'mount_slewing',
        statusCode: 409,
        message:
            'Mount $deviceId is moving. Wait for it to stop before setting '
            'park.',
        details: {'deviceId': deviceId},
      );
    }

    await backend.mountSetPark(deviceId);

    return jsonOk({'status': 'park_set'});
  }
}
