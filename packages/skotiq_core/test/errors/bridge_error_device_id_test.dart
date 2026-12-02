// A native failure names its device by id when it has one, and reads as a
// sentence without one: an absent or empty id never shows as `''` or `on :`.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/errors.dart';

bridge.SkotiqError _error(
  bridge.ErrorKind kind,
  String message, {
  String? deviceId,
}) => bridge.SkotiqError(
  kind: kind,
  message: message,
  deviceId: deviceId,
  retryable: false,
);

void main() {
  group('a not-connected device', () {
    test('named by its id, with the driver words kept for the log', () {
      final error = _error(
        bridge.ErrorKind.notConnected,
        'Device not connected',
        deviceId: 'sim_mount_1',
      );
      final core = skotiqErrorFromBridge(error);
      expect(bridgeErrorSentence(error), "'sim_mount_1' is not connected");
      expect(core.userMessage, "'sim_mount_1' is not connected");
      expect(userFacingError(error), "'sim_mount_1' is not connected");
      expect(core.deviceId, 'sim_mount_1');
      expect(
        core.message,
        'Device not connected: sim_mount_1 - Device not connected',
      );
    });

    test('named by its id alone', () {
      final error = _error(
        bridge.ErrorKind.notConnected,
        'sim_mount_1',
        deviceId: 'sim_mount_1',
      );
      expect(bridgeErrorSentence(error), "'sim_mount_1' is not connected");
      expect(
        skotiqErrorFromBridge(error).message,
        'Device not connected: sim_mount_1',
      );
    });

    test('with no device named, in the driver sentence', () {
      final error = _error(
        bridge.ErrorKind.notConnected,
        'Simulator focuser is not connected. Call connect_device first.',
      );
      final core = skotiqErrorFromBridge(error);
      expect(
        bridgeErrorSentence(error),
        'Simulator focuser is not connected. Call connect_device first.',
      );
      expect(core.deviceId, isNull);
    });
  });

  group('an empty device id is absent', () {
    final rows = <bridge.ErrorKind, String>{
      bridge.ErrorKind.connectionFailed: 'Could not connect: USB busy',
      bridge.ErrorKind.disconnected: 'A device disconnected: USB busy',
      bridge.ErrorKind.hardware: 'Hardware error: USB busy',
      bridge.ErrorKind.busy: 'The device is busy: USB busy',
    };
    for (final MapEntry(key: kind, value: sentence) in rows.entries) {
      test(kind.name, () {
        final error = _error(kind, 'USB busy', deviceId: '');
        expect(bridgeErrorSentence(error), sentence);
        expect(skotiqErrorFromBridge(error).deviceId, isNull);
      });
    }

    test('notSupported', () {
      final error = _error(
        bridge.ErrorKind.notSupported,
        'live view',
        deviceId: '',
      );
      expect(
        skotiqErrorFromBridge(error).userMessage,
        'Not supported: live view',
      );
      expect(userFacingError(error), 'Not supported: live view');
      expect(bridgeErrorSentence(error), 'live view');
    });

    test('exposureFailed with no words of its own', () {
      final error = _error(bridge.ErrorKind.exposureFailed, '', deviceId: '');
      expect(skotiqErrorFromBridge(error).userMessage, 'Exposure failed');
    });
  });
}
