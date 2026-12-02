// Each request class reads back the body it encodes: the client's words and
// the host's are one.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire.dart';

/// [encoded] read through [read] encodes to the same body.
void expectRoundTrip<T>(
  Map<String, Object?> encoded,
  T Function(RequestBody body) read,
  Map<String, Object?> Function(T value) encode,
) {
  final json = Map<String, dynamic>.from(encoded);
  expect(encode(read(RequestBody(json))), encoded);
}

void main() {
  test('mount bodies', () {
    expectRoundTrip(
      const DeviceCommand('m').toJson(),
      DeviceCommand.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSlewRequest(
        deviceId: 'm',
        ra: 1,
        dec: 2,
        guiderSilentOk: true,
      ).toJson(),
      MountSlewRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSlewAltAzRequest(
        deviceId: 'm',
        altitude: 30,
        azimuth: 180,
        guiderSilentOk: false,
      ).toJson(),
      MountSlewAltAzRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSyncRequest(deviceId: 'm', ra: 3, dec: -4).toJson(),
      MountSyncRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountParkRequest(deviceId: 'm', forSafety: true).toJson(),
      MountParkRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountTrackingRequest(deviceId: 'm', enabled: true).toJson(),
      MountTrackingRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountTrackingRateRequest(deviceId: 'm', rate: 2).toJson(),
      MountTrackingRateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountPulseGuideRequest(
        deviceId: 'm',
        direction: 'north',
        durationMs: 300,
      ).toJson(),
      MountPulseGuideRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountMoveAxisRequest(
        deviceId: 'm',
        axis: 1,
        rate: 0.5,
        rateIndex: 2,
      ).toJson(),
      MountMoveAxisRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSetSiteRequest(
        deviceId: 'm',
        latitudeDeg: 40,
        longitudeDeg: -75,
        elevationM: 100,
      ).toJson(),
      MountSetSiteRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSetTimeRequest(
        deviceId: 'm',
        utcUnixSeconds: 1700000000,
        utcOffsetHours: -5,
      ).toJson(),
      MountSetTimeRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('focuser, filter wheel, rotator and dome bodies', () {
    void rt<T>(
      Map<String, Object?> e,
      T Function(RequestBody) r,
      Map<String, Object?> Function(T) enc,
    ) => expectRoundTrip(e, r, enc);
    rt(
      const DevicePositionRequest(deviceId: 'f', position: 5).toJson(),
      DevicePositionRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const FocuserMoveRelativeRequest(deviceId: 'f', delta: -20).toJson(),
      FocuserMoveRelativeRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const BacklashCalibrationStartRequest(
        deviceId: 'f',
        cameraId: 'c',
        config: '{"steps":3}',
      ).toJson(),
      BacklashCalibrationStartRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const BacklashCalibrationPlanRequest(
        config: '{}',
        centerPosition: 9,
      ).toJson(),
      BacklashCalibrationPlanRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const FilterWheelNames(deviceId: 'w', names: ['L', 'R']).toJson(),
      FilterWheelNames.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const FilterWheelByNameRequest(deviceId: 'w', name: 'Ha').toJson(),
      FilterWheelByNameRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorMoveToRequest(deviceId: 'r', angle: 12.5).toJson(),
      RotatorMoveToRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorMoveRelativeRequest(deviceId: 'r', delta: -3).toJson(),
      RotatorMoveRelativeRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorReverseRequest(deviceId: 'r', reverse: true).toJson(),
      RotatorReverseRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorSyncRequest(deviceId: 'r', positionAngle: 90).toJson(),
      RotatorSyncRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DomeSlewRequest(deviceId: 'd', azimuth: 270).toJson(),
      DomeSlewRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DomeSyncRequest(deviceId: 'd', enable: false).toJson(),
      DomeSyncRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('a refused field is a BadRequestError naming it', () {
    expect(
      () => MountPulseGuideRequest.fromBody(
        const RequestBody({'deviceId': 'm', 'direction': 'up'}),
      ),
      throwsA(
        isA<BadRequestError>().having((e) => e.field, 'field', 'direction'),
      ),
    );
  });
}
