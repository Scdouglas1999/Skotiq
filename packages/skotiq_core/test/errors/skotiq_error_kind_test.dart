import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';

/// The FFI fallback ([SkotiqError.fromString]) and the device slots
/// ([DeviceError.fromException]) read an error's text one way.
void main() {
  const cases = {
    'Operation timed out': (
      SkotiqErrorKind.timeout,
      BackendErrorCategory.timeout,
      DeviceErrorType.timeout,
    ),
    'Device not found': (
      SkotiqErrorKind.notFound,
      BackendErrorCategory.connection,
      DeviceErrorType.deviceNotFound,
    ),
    'Failed to connect to camera': (
      SkotiqErrorKind.connection,
      BackendErrorCategory.connection,
      DeviceErrorType.connectionFailed,
    ),
    'Access denied': (
      SkotiqErrorKind.permission,
      BackendErrorCategory.system,
      DeviceErrorType.permissionDenied,
    ),
    'Filter wheel is busy': (
      SkotiqErrorKind.busy,
      BackendErrorCategory.busy,
      DeviceErrorType.busy,
    ),
    'Gain out of range': (
      SkotiqErrorKind.invalid,
      BackendErrorCategory.validation,
      DeviceErrorType.invalidParameter,
    ),
    'ASCOM driver threw': (
      SkotiqErrorKind.driver,
      BackendErrorCategory.driver,
      DeviceErrorType.driverError,
    ),
    'Something else': (
      SkotiqErrorKind.unknown,
      BackendErrorCategory.unknown,
      DeviceErrorType.unknown,
    ),
  };

  for (final MapEntry(key: text, value: want) in cases.entries) {
    test(text, () {
      expect(classifyErrorText(text), want.$1);
      expect(SkotiqError.fromString(text).category, want.$2);
      expect(DeviceError.fromException(Exception(text)).type, want.$3);
    });
  }

  test('a canceled operation is read by its kind, not its words', () {
    final native = skotiqErrorFromBridge(
      const bridge.SkotiqError(
        kind: bridge.ErrorKind.exposureCancelled,
        message: '',
        retryable: false,
      ),
    );
    expect(native.kind, SkotiqErrorKind.canceled);
    expect(native.isCancellation, isTrue);
    final raised = ImagingException.cancelled(deviceId: 'cam');
    expect(raised.kind, SkotiqErrorKind.canceled);
    expect(raised.deviceId, 'cam');
    const stopped = SkotiqException(
      category: BackendErrorCategory.imaging,
      kind: SkotiqErrorKind.canceled,
      message: 'Stopped by the operator',
      userMessage: 'Stopped by the operator',
    );
    expect(stopped.isCancellation, isTrue);
  });

  test('a device error passes through unchanged', () {
    final error = DeviceError(
      type: DeviceErrorType.connectionFailed,
      message: 'Failed to open the port',
      timestamp: DateTime.utc(2026),
    );
    expect(DeviceError.fromException(error), same(error));
  });
}
