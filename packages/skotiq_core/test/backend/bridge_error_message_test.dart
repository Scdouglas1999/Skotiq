import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/errors/bridge_error_message.dart';
import 'package:skotiq_core/src/errors/skotiq_error.dart';

void main() {
  test('a refusal reads as the kind it was raised as before its own', () {
    String fields(SkotiqError e) =>
        '${e.category} ${e.message} ${e.userMessage} ${e.reason} '
        '${e.isRecoverable} ${e.shouldReconnect} ${e.isTimeout}';
    for (final (kind, retryable) in const [
      (bridge.ErrorKind.noLockPosition, true),
      (bridge.ErrorKind.noStarSelected, true),
      (bridge.ErrorKind.noGuideStarFound, true),
      (bridge.ErrorKind.executorNotIdle, true),
      (bridge.ErrorKind.noSequenceLoaded, true),
      (bridge.ErrorKind.runHeldByAction, true),
      (bridge.ErrorKind.depthLockNoSuchGoal, true),
      (bridge.ErrorKind.depthLockStaleRevision, true),
      (bridge.ErrorKind.depthLockUnavailable, true),
      (bridge.ErrorKind.lightLeak, false),
      (bridge.ErrorKind.liveStackMisaligned, false),
      (bridge.ErrorKind.liveStackOtherFilter, false),
      (bridge.ErrorKind.liveStackUnreadable, false),
      (bridge.ErrorKind.liveStackTooFewReferenceStars, false),
    ]) {
      final refused = skotiqErrorFromBridge(
        bridge.SkotiqError(kind: kind, message: 'words', retryable: retryable),
      );
      final before = skotiqErrorFromBridge(switch (kind) {
        bridge.ErrorKind.lightLeak => const bridge.SkotiqError(
          kind: bridge.ErrorKind.invalidInput,
          message: 'words',
          retryable: false,
        ),
        bridge.ErrorKind.liveStackMisaligned ||
        bridge.ErrorKind.liveStackOtherFilter ||
        bridge.ErrorKind.liveStackUnreadable ||
        bridge.ErrorKind.liveStackTooFewReferenceStars =>
          const bridge.SkotiqError(
            kind: bridge.ErrorKind.image,
            message: 'words',
            retryable: false,
          ),
        _ => const bridge.SkotiqError(
          kind: bridge.ErrorKind.operationFailed,
          message: 'words',
          retryable: true,
        ),
      });
      expect(fields(refused), fields(before), reason: '$kind');
    }
  });

  group('bridgeErrorMessage', () {
    test('returns the authored reason, not the debug rendering', () {
      const error = bridge.SkotiqError(
        kind: bridge.ErrorKind.connectionFailed,
        message: 'No Alpaca server answered on port 11111',
        deviceId: 'localhost:11111',
        retryable: true,
      );

      expect(
        bridgeErrorMessage(error),
        'No Alpaca server answered on port 11111',
      );
      expect(error.toString(), contains('SkotiqError'));
    });

    test('builds a sentence for variants that carry only identifiers', () {
      expect(
        bridgeErrorMessage(
          const bridge.SkotiqError(
            kind: bridge.ErrorKind.notSupported,
            message: 'pulse guiding',
            deviceId: 'Mount A',
            retryable: false,
          ),
        ),
        "'Mount A' does not support pulse guiding",
      );
      expect(
        bridgeErrorMessage(
          const bridge.SkotiqError(
            kind: bridge.ErrorKind.deviceNotFound,
            message: 'Camera 1',
            deviceId: 'Camera 1',
            retryable: false,
          ),
        ),
        "Device 'Camera 1' was not found",
      );
    });

    test('returns null for a kind that carries no sentence of its own', () {
      expect(
        bridgeErrorMessage(
          const bridge.SkotiqError(
            kind: bridge.ErrorKind.timeout,
            message: 'cam timed out after 30s during download',
            deviceId: 'cam',
            retryable: true,
          ),
        ),
        isNull,
      );
    });

    test('returns null for errors that are not bridge errors', () {
      expect(bridgeErrorMessage(StateError('no transport')), isNull);
      expect(bridgeErrorMessage(Exception('write failed')), isNull);
    });
  });

  test(
    'a JSON entry point fails with the words it answered with before',
    () async {
      const words = '{"kind":"cancelled","runId":"r1","phase":"stack"}';
      await expectLater(
        bridgeJsonReply(
          () async => throw const bridge.SkotiqError(
            kind: bridge.ErrorKind.operationFailed,
            message: words,
            retryable: true,
          ),
        ),
        throwsA(words),
      );
      expect(await bridgeJsonReply(() async => '{}'), '{}');
    },
  );

  test('a canceled JSON entry point stays a canceled bridge error', () async {
    const stopped = bridge.SkotiqError(
      kind: bridge.ErrorKind.cancelled,
      message: '{"kind":"cancelled","runId":"r1","stage":"framing"}',
      retryable: false,
    );
    await expectLater(
      bridgeJsonReply(() async => throw stopped),
      throwsA(same(stopped)),
    );
  });
}
