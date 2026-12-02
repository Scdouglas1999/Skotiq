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
