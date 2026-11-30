import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';

/// Today's answers of every error classification, pinned before the error
/// families are folded into one type. A row that changes here is a behavior
/// change and needs its own commit.
void main() {
  group('a text kind decides category, recoverable and reconnect', () {
    // (text, category, recoverable, reconnect) from SkotiqError.fromString,
    // (device type, recoverable) from DeviceError.fromException. Both
    // recoverable columns are one rule.
    const rows =
        <(String, BackendErrorCategory, bool, bool, DeviceErrorType, bool)>[
          (
            'Operation timed out',
            BackendErrorCategory.timeout,
            true,
            false,
            DeviceErrorType.timeout,
            true,
          ),
          (
            'Device not found',
            BackendErrorCategory.connection,
            false,
            false,
            DeviceErrorType.deviceNotFound,
            false,
          ),
          (
            'Failed to connect to camera',
            BackendErrorCategory.connection,
            true,
            true,
            DeviceErrorType.connectionFailed,
            true,
          ),
          (
            'Access denied',
            BackendErrorCategory.system,
            false,
            false,
            DeviceErrorType.permissionDenied,
            false,
          ),
          (
            'Filter wheel is busy',
            BackendErrorCategory.busy,
            true,
            false,
            DeviceErrorType.busy,
            true,
          ),
          (
            'Hardware fault on focuser',
            BackendErrorCategory.hardware,
            true,
            false,
            DeviceErrorType.communicationError,
            true,
          ),
          (
            'Gain out of range',
            BackendErrorCategory.validation,
            false,
            false,
            DeviceErrorType.invalidParameter,
            false,
          ),
          (
            'Pulse guiding unsupported',
            BackendErrorCategory.unsupported,
            false,
            false,
            DeviceErrorType.invalidParameter,
            false,
          ),
          (
            'Exposure aborted',
            BackendErrorCategory.imaging,
            true,
            false,
            DeviceErrorType.driverError,
            true,
          ),
          (
            'ASCOM driver threw',
            BackendErrorCategory.driver,
            true,
            false,
            DeviceErrorType.driverError,
            true,
          ),
          (
            'Something odd',
            BackendErrorCategory.unknown,
            true,
            false,
            DeviceErrorType.unknown,
            true,
          ),
        ];
    for (final (text, category, recoverable, reconnect, type, deviceOk)
        in rows) {
      test(text, () {
        final error = SkotiqError.fromString(text);
        expect(error.category, category);
        expect(error.isRecoverable, recoverable);
        expect(error.shouldReconnect, reconnect);
        expect(error.isTimeout, category == BackendErrorCategory.timeout);
        final device = DeviceError.fromException(Exception(text));
        expect(device.type, type);
        expect(device.recoverable, deviceOk);
        expect(device.recoverable, error.isRecoverable);
      });
    }
  });

  group('a typed core error keeps its own answers on a device card', () {
    test("category's kind picks the type, the flag the recoverability", () {
      const expected = {
        BackendErrorCategory.connection: DeviceErrorType.connectionFailed,
        BackendErrorCategory.hardware: DeviceErrorType.communicationError,
        BackendErrorCategory.timeout: DeviceErrorType.timeout,
        BackendErrorCategory.validation: DeviceErrorType.invalidParameter,
        BackendErrorCategory.unsupported: DeviceErrorType.invalidParameter,
        BackendErrorCategory.busy: DeviceErrorType.busy,
        BackendErrorCategory.imaging: DeviceErrorType.driverError,
        BackendErrorCategory.io: DeviceErrorType.driverError,
        BackendErrorCategory.sequence: DeviceErrorType.driverError,
        BackendErrorCategory.driver: DeviceErrorType.driverError,
        BackendErrorCategory.system: DeviceErrorType.unknown,
        BackendErrorCategory.unknown: DeviceErrorType.unknown,
      };
      for (final MapEntry(key: category, value: type) in expected.entries) {
        for (final recoverable in [true, false]) {
          final device = DeviceError.fromException(
            SkotiqError(
              category: category,
              message: 'm',
              userMessage: 'Shown',
              isRecoverable: recoverable,
              errorCode: 7,
              deviceId: 'cam',
            ),
          );
          expect(device.type, type, reason: '$category');
          expect(device.recoverable, recoverable);
          expect(device.message, 'Shown');
          expect(device.code, '7');
          expect(device.deviceId, 'cam');
        }
      }
    });
  });

  group('errors the Dart services raise', () {
    final rows = <(SkotiqException, String, String, String, bool, bool)>[
      // (error, toString, userFacingError, category, recoverable, reconnect)
      (
        const ConnectionException(
          message: 'Camera not connected',
          userMessage: 'The camera is not connected',
        ),
        'SkotiqException(connection): Camera not connected',
        'The camera is not connected',
        'connection',
        true,
        true,
      ),
      (
        ConnectionException.notFound('cam'),
        'SkotiqException(connection): Device not found: cam',
        'Device "cam" not found',
        'connection',
        false,
        false,
      ),
      (
        ConnectionException.disconnected('cam', 'cable'),
        'SkotiqException(connection): Device disconnected: cam - cable',
        '"cam" disconnected unexpectedly',
        'connection',
        true,
        true,
      ),
      (
        const DeviceBusyException(
          message: 'A sequence run owns the camera cooler',
          userMessage: 'The running sequence controls the camera cooler.',
          deviceId: 'cam',
        ),
        'SkotiqException(busy): A sequence run owns the camera cooler',
        'The running sequence controls the camera cooler.',
        'busy',
        true,
        false,
      ),
      (
        const ImagingException(
          message: 'Failed to write FITS',
          userMessage: 'The frame could not be saved',
        ),
        'SkotiqException(imaging): Failed to write FITS',
        'The frame could not be saved',
        'imaging',
        false,
        false,
      ),
      (
        ImagingException.cancelled(),
        'SkotiqException(imaging): Exposure cancelled',
        'Exposure was canceled',
        'imaging',
        false,
        false,
      ),
      (
        const IoException(message: 'Download failed', userMessage: 'No file'),
        'SkotiqException(io): Download failed',
        'No file',
        'io',
        false,
        false,
      ),
      (
        const ValidationException(
          message: 'Bad pattern',
          userMessage: 'The naming pattern is invalid',
        ),
        'SkotiqException(validation): Bad pattern',
        'The naming pattern is invalid',
        'validation',
        false,
        false,
      ),
      (
        ValidationException.outOfRange('gain', 900, 0, 600),
        'SkotiqException(validation): Parameter out of range: gain = 900 '
            '(valid: 0 to 600)',
        'gain value 900 is out of range (0 to 600)',
        'validation',
        false,
        false,
      ),
    ];
    for (final (error, rendered, shown, category, recoverable, reconnect)
        in rows) {
      test(rendered, () {
        expect(error.toString(), rendered);
        expect(userFacingError(error), shown);
        expect(error.category.toString().split('.').last, category);
        expect(error.isRecoverable, recoverable);
        expect(error.shouldReconnect, reconnect);
        expect(error.isTimeout, isFalse);
      });
    }

    test('a device card reads their type by kind, recovery by text', () {
      final notConnected = DeviceError.fromException(
        const ConnectionException(
          message: 'Not connected to server.',
          userMessage: 'Not connected to a Skotiq Headless Server',
        ),
      );
      expect(notConnected.type, DeviceErrorType.connectionFailed);
      expect(notConnected.recoverable, isTrue);
      expect(notConnected.message, 'Not connected to a Skotiq Headless Server');

      final unavailable = DeviceError.fromException(
        const ConnectionException(
          message: 'No camera device ID available',
          userMessage: 'The camera device is not available',
        ),
      );
      // Its text says "camera", which read as a driver error.
      expect(unavailable.type, DeviceErrorType.connectionFailed);
      expect(unavailable.recoverable, isTrue);

      // A run holding the cooler is a busy device, not a driver fault.
      final busy = DeviceError.fromException(
        const DeviceBusyException(
          message: 'A sequence run owns the camera cooler',
          userMessage: 'The running sequence controls the camera cooler.',
          deviceId: 'cam',
        ),
      );
      expect(busy.type, DeviceErrorType.busy);
      expect(busy.userMessage, 'Device is busy. Please wait and try again.');
      expect(busy.deviceId, 'cam');
      expect(busy.recoverable, isTrue);

      // Not recoverable by its own flag, recoverable as its text reads.
      final saveFailed = DeviceError.fromException(
        const ImagingException(
          message: 'Failed to write FITS',
          userMessage: 'The frame could not be saved',
        ),
      );
      expect(saveFailed.type, DeviceErrorType.driverError);
      expect(saveFailed.recoverable, isTrue);

      final notFound = DeviceError.fromException(
        ConnectionException.notFound('cam'),
      );
      expect(notFound.type, DeviceErrorType.deviceNotFound);
      expect(notFound.recoverable, isFalse);
    });

    test('describeError reads them through the known-failure table', () {
      final text = describeError(
        const ConnectionException(
          message: 'Device not connected',
          userMessage: 'The camera is not connected',
        ),
        domain: ErrorDomain.device,
      );
      expect(text.message, 'The camera is not connected.');
      expect(
        text.suggestion,
        'Connect to the device before performing this operation.',
      );
      expect(text.isRecoverable, isTrue);
    });
  });

  group('describeError of a typed core error', () {
    test('user message, reconnect hint, its own recoverability', () {
      final text = describeError(
        skotiqErrorFromBridge(
          const bridge.SkotiqError(
            kind: bridge.ErrorKind.notConnected,
            message: 'cam',
            deviceId: 'cam',
            retryable: false,
          ),
        ),
        domain: ErrorDomain.device,
      );
      expect(text.message, 'Device not connected: cam');
      expect(text.suggestion, 'Reconnect the device, then try again.');
      expect(text.isRecoverable, isFalse);
    });
  });

  group('cancellation is read from the message', () {
    test('both spellings, any family', () {
      expect(
        skotiqErrorFromBridge(
          const bridge.SkotiqError(
            kind: bridge.ErrorKind.cancelled,
            message: '',
            retryable: false,
          ),
        ).isCancellation,
        isTrue,
      );
      expect(ImagingException.cancelled().isCancellation, isTrue);
      expect(SkotiqError.fromString('Move canceled').isCancellation, isTrue);
      expect(SkotiqError.fromString('Move failed').isCancellation, isFalse);
    });
  });

  group('bridgeErrorMessage per kind', () {
    final rows = <(bridge.SkotiqError, String?)>[
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.deviceNotFound,
          message: 'c',
          deviceId: 'c',
          retryable: false,
        ),
        "Device 'c' was not found",
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.connectionFailed,
          message: 'r',
          deviceId: 'c',
          retryable: true,
        ),
        'r',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.notConnected,
          message: 'c',
          deviceId: 'c',
          retryable: false,
        ),
        "'c' is not connected",
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.disconnected,
          message: 'r',
          deviceId: 'c',
          retryable: true,
        ),
        'r',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.hardware,
          message: 'm',
          deviceId: 'c',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.timeout,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.timeout,
          message: 'c timed out after 2s during o',
          deviceId: 'c',
          retryable: true,
        ),
        null,
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.invalidParameter,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.invalidInput,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.invalidDeviceId,
          message: 'r',
          deviceId: 'c',
          retryable: false,
        ),
        'r',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.operationFailed,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.notSupported,
          message: 'o',
          deviceId: 'c',
          retryable: false,
        ),
        "'c' does not support o",
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.busy,
          message: 'o',
          deviceId: 'c',
          retryable: true,
        ),
        "'c' is busy with o",
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.invalidState,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.image,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.noImageAvailable,
          message: '',
          retryable: false,
        ),
        null,
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.exposureCancelled,
          message: '',
          retryable: false,
        ),
        null,
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.exposureFailed,
          message: 'r',
          deviceId: 'c',
          retryable: false,
        ),
        'r',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.io,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.serialization,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.internal,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.cancelled,
          message: '',
          retryable: false,
        ),
        null,
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.runtimeInitFailed,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.noLockPosition,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.runStillPaused,
          message: 'm',
          retryable: true,
        ),
        'The run is still paused: m.',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.noStarSelected,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.noGuideStarFound,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.executorNotIdle,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.noSequenceLoaded,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.runHeldByAction,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.depthLockNoSuchGoal,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.depthLockStaleRevision,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.depthLockUnavailable,
          message: 'm',
          retryable: true,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.lightLeak,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.liveStackMisaligned,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.liveStackOtherFilter,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.liveStackUnreadable,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
      (
        const bridge.SkotiqError(
          kind: bridge.ErrorKind.liveStackTooFewReferenceStars,
          message: 'm',
          retryable: false,
        ),
        'm',
      ),
    ];
    for (final (error, expected) in rows) {
      test('${error.kind}${error.deviceId == null ? '' : ' on a device'}', () {
        expect(bridgeErrorMessage(error), expected);
      });
    }
    test('every kind has a row', () {
      expect(
        rows.map((r) => r.$1.kind).toSet(),
        bridge.ErrorKind.values.toSet(),
      );
    });
  });

  // A refusal is classified as the kind it was raised as before it had a
  // kind of its own, whether read typed or after something turned it into
  // text.
  group('a refusal classifies as the kind it replaced', () {
    for (final kind in const [
      bridge.ErrorKind.noLockPosition,
      bridge.ErrorKind.noStarSelected,
      bridge.ErrorKind.noGuideStarFound,
      bridge.ErrorKind.executorNotIdle,
      bridge.ErrorKind.noSequenceLoaded,
      bridge.ErrorKind.runHeldByAction,
      bridge.ErrorKind.depthLockNoSuchGoal,
      bridge.ErrorKind.depthLockStaleRevision,
      bridge.ErrorKind.depthLockUnavailable,
      bridge.ErrorKind.lightLeak,
      bridge.ErrorKind.liveStackMisaligned,
      bridge.ErrorKind.liveStackOtherFilter,
      bridge.ErrorKind.liveStackUnreadable,
      bridge.ErrorKind.liveStackTooFewReferenceStars,
    ]) {
      test('$kind', () {
        const words = 'Failed to start sequence: Cannot start: busy';
        final before = switch (kind) {
          bridge.ErrorKind.lightLeak => const bridge.SkotiqError(
            kind: bridge.ErrorKind.invalidInput,
            message: words,
            retryable: false,
          ),
          bridge.ErrorKind.liveStackMisaligned ||
          bridge.ErrorKind.liveStackOtherFilter ||
          bridge.ErrorKind.liveStackUnreadable ||
          bridge.ErrorKind.liveStackTooFewReferenceStars =>
            const bridge.SkotiqError(
              kind: bridge.ErrorKind.image,
              message: words,
              retryable: false,
            ),
          _ => const bridge.SkotiqError(
            kind: bridge.ErrorKind.operationFailed,
            message: words,
            retryable: true,
          ),
        };
        final refused = bridge.SkotiqError(
          kind: kind,
          message: words,
          retryable: before.retryable,
        );
        // The message of an error read from text is that text itself.
        String core(SkotiqError e) =>
            '${e.category} ${e.isRecoverable} ${e.shouldReconnect} '
            '${e.isTimeout}';
        String device(DeviceError e) =>
            '${e.type} ${e.message} ${e.recoverable}';
        expect(classifyErrorText('$refused'), classifyErrorText('$before'));
        expect(
          core(SkotiqError.fromString('$refused')),
          core(SkotiqError.fromString('$before')),
        );
        expect(
          device(DeviceError.fromException(refused)),
          device(DeviceError.fromException(before)),
        );
        expect(
          device(DeviceError.fromException(Exception('$refused'))),
          device(DeviceError.fromException(Exception('$before'))),
        );
        expect(userFacingError(refused), userFacingError(before));
      });
    }
  });
}
