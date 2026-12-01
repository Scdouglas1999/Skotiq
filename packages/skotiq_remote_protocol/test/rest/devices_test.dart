import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire.dart';

void main() {
  test('command bodies carry the words the host reads', () {
    final bodies = <Map<String, Object?>, Map<String, Object?>>{
      const DeviceCommand('m').toJson(): {'deviceId': 'm'},
      const DeviceConnectRequest(deviceType: 'mount', deviceId: 'm').toJson(): {
        'deviceType': 'mount',
        'deviceId': 'm',
      },
      const CameraExposeRequest(
        deviceId: 'c',
        exposureTime: 2,
        frameType: 'light',
      ).toJson(): {
        'deviceId': 'c',
        'exposureTime': 2.0,
        'frameType': 'light',
        'binX': 1,
        'binY': 1,
      },
      const CameraCoolingRequest(deviceId: 'c', enabled: true).toJson(): {
        'deviceId': 'c',
        'enabled': true,
      },
      const MountSlewRequest(
        deviceId: 'm',
        ra: 1,
        dec: 2,
        guiderSilentOk: false,
      ).toJson(): {
        'deviceId': 'm',
        'ra': 1.0,
        'dec': 2.0,
        'guiderSilentOk': false,
      },
      const MountMoveAxisRequest(deviceId: 'm', axis: 0, rate: 0.5).toJson(): {
        'deviceId': 'm',
        'axis': 0,
        'rate': 0.5,
      },
      const MountSetSiteRequest(
        deviceId: 'm',
        latitudeDeg: 40,
        longitudeDeg: -75,
      ).toJson(): {
        'deviceId': 'm',
        'latitudeDeg': 40.0,
        'longitudeDeg': -75.0,
      },
      const MountGuardSolveRequest(deviceId: 'm', exposureSecs: 5).toJson(): {
        'deviceId': 'm',
        'exposureSecs': 5.0,
      },
      const RotatorSyncRequest(deviceId: 'r', positionAngle: 90).toJson(): {
        'deviceId': 'r',
        'positionAngle': 90.0,
      },
      const DomeSyncRequest(deviceId: 'd', enable: true).toJson(): {
        'deviceId': 'd',
        'enable': true,
      },
    };
    bodies.forEach((actual, expected) => expect(actual, expected));
  });

  test('filter names keep empty slots and refuse a non-string', () {
    expect(
      FilterWheelNames.fromJson({
        'names': ['L', ''],
      }).names,
      ['L', ''],
    );
    expect(
      () => FilterWheelNames.fromJson({
        'names': [1],
      }),
      throwsFormatException,
    );
  });

  test('warm-up state reads the start outcome when there is one', () {
    final started = CameraWarmUpState.fromJson(
      const CameraWarmUpState(warming: true, outcome: 'started').toJson(),
    );
    expect((started.warming, started.outcome), (true, 'started'));
    expect(CameraWarmUpState.fromJson({'warming': false}).outcome, isNull);
  });

  test('a retained capture answer names where it was saved', () {
    expect(
      RetainedCaptureSaved.fromJson(
        const RetainedCaptureSaved(savedTo: '/a.fits').toJson(),
      ).savedTo,
      '/a.fits',
    );
  });
}
