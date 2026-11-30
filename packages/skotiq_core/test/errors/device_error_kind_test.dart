import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';

/// A device that is not there reads as not found on its device card, however
/// the failure reached the slot: typed from the native side, raised by
/// Skotiq's Dart code, or as text.
void main() {
  const native = bridge.SkotiqError(
    kind: bridge.ErrorKind.deviceNotFound,
    message: 'native:zwo:0',
    deviceId: 'native:zwo:0',
    retryable: false,
  );

  final failures = <String, Object>{
    'a native error': skotiqErrorFromBridge(native),
    'a failed connect': const DeviceConnectException('native:zwo:0', native),
    'an error the Dart code raised': ConnectionException.notFound('cam'),
    'an FFI failure read from its text': SkotiqError.fromString(
      'Connect failed: Device not found: cam',
    ),
    'a plain exception': Exception('Device not found: cam'),
  };

  for (final MapEntry(key: how, value: error) in failures.entries) {
    test(how, () {
      final device = DeviceError.fromException(error);
      expect(device.type, DeviceErrorType.deviceNotFound);
      expect(device.recoverable, isFalse);
    });
  }

  test('a refusal the FFI fallback read from its text reads as denied', () {
    final device = DeviceError.fromException(
      SkotiqError.fromString('Connect failed: Access denied'),
    );
    expect(device.type, DeviceErrorType.permissionDenied);
    expect(device.recoverable, isFalse);
  });

  test('the category stays connection', () {
    expect(skotiqErrorFromBridge(native).kind, SkotiqErrorKind.notFound);
    expect(
      skotiqErrorFromBridge(native).category,
      BackendErrorCategory.connection,
    );
    expect(ConnectionException.notFound('cam').kind, SkotiqErrorKind.notFound);
    expect(
      ConnectionException.notFound('cam').category,
      BackendErrorCategory.connection,
    );
  });
}
