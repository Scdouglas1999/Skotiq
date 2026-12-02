import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_desktop/headless_api/validation.dart';
import 'package:skotiq_desktop/headless_api_server/http_middleware.dart';
import 'package:shelf/shelf.dart';

/// What the GUI reads (core's error) and what a remote client reads (the
/// host's REST reply) for every bridge error kind, pinned in
/// `fixtures/bridge_error_text.json`, keyed by kind (a suffix names a second
/// row of one kind). `SKOTIQ_RECORD_REPLIES=1` rewrites it.
const _variants = <String, bridge.SkotiqError>{
  'deviceNotFound': bridge.SkotiqError(
    kind: bridge.ErrorKind.deviceNotFound,
    message: 'native:zwo:9',
    deviceId: 'native:zwo:9',
    retryable: false,
  ),
  'connectionFailed': bridge.SkotiqError(
    kind: bridge.ErrorKind.connectionFailed,
    message: 'USB device busy',
    deviceId: 'native:zwo:0',
    retryable: true,
  ),
  'notConnected': bridge.SkotiqError(
    kind: bridge.ErrorKind.notConnected,
    message: 'native:zwo:0',
    deviceId: 'native:zwo:0',
    retryable: false,
  ),
  'notConnectedWithDetail': bridge.SkotiqError(
    kind: bridge.ErrorKind.notConnected,
    message: 'Device not connected',
    deviceId: 'sim_mount_1',
    retryable: false,
  ),
  'notConnectedNoDevice': bridge.SkotiqError(
    kind: bridge.ErrorKind.notConnected,
    message: 'Simulator focuser is not connected. Call connect_device first.',
    retryable: false,
  ),
  'disconnected': bridge.SkotiqError(
    kind: bridge.ErrorKind.disconnected,
    message: 'cable pulled',
    deviceId: 'native:zwo:0',
    retryable: true,
  ),
  'hardware': bridge.SkotiqError(
    kind: bridge.ErrorKind.hardware,
    message: 'shutter jam',
    deviceId: 'native:zwo:0',
    retryable: true,
  ),
  'hardwareNoDevice': bridge.SkotiqError(
    kind: bridge.ErrorKind.hardware,
    message: 'shutter jam',
    deviceId: '',
    retryable: true,
  ),
  'timeout': bridge.SkotiqError(
    kind: bridge.ErrorKind.timeout,
    message: 'slew',
    retryable: true,
  ),
  'timeoutOnDevice': bridge.SkotiqError(
    kind: bridge.ErrorKind.timeout,
    message: 'native:zwo:0 timed out after 30.25s during download',
    deviceId: 'native:zwo:0',
    retryable: true,
  ),
  'invalidParameter': bridge.SkotiqError(
    kind: bridge.ErrorKind.invalidParameter,
    message: 'gain',
    retryable: false,
  ),
  'invalidInput': bridge.SkotiqError(
    kind: bridge.ErrorKind.invalidInput,
    message: 'nope',
    retryable: false,
  ),
  'invalidDeviceId': bridge.SkotiqError(
    kind: bridge.ErrorKind.invalidDeviceId,
    message: 'Invalid INDI device ID format',
    deviceId: 'indi:x',
    retryable: false,
  ),
  'invalidDeviceIdEmpty': bridge.SkotiqError(
    kind: bridge.ErrorKind.invalidDeviceId,
    message: 'Invalid INDI device ID format',
    deviceId: '',
    retryable: false,
  ),
  'operationFailed': bridge.SkotiqError(
    kind: bridge.ErrorKind.operationFailed,
    message: 'sdk blew up',
    retryable: true,
  ),
  'operationFailedEmpty': bridge.SkotiqError(
    kind: bridge.ErrorKind.operationFailed,
    message: '  ',
    retryable: true,
  ),
  'notSupported': bridge.SkotiqError(
    kind: bridge.ErrorKind.notSupported,
    message: 'setGain',
    deviceId: 'ascom:X',
    retryable: false,
  ),
  'busy': bridge.SkotiqError(
    kind: bridge.ErrorKind.busy,
    message: 'exposing',
    deviceId: 'native:zwo:0',
    retryable: true,
  ),
  'noLockPosition': bridge.SkotiqError(
    kind: bridge.ErrorKind.noLockPosition,
    message: 'Failed to get lock position: no lock',
    retryable: true,
  ),
  'lightLeak': bridge.SkotiqError(
    kind: bridge.ErrorKind.lightLeak,
    message: 'light leak: 3 of 9 frames',
    retryable: false,
  ),
  'invalidState': bridge.SkotiqError(
    kind: bridge.ErrorKind.invalidState,
    message: 'Guiding is paused. Resume guiding before dithering.',
    retryable: false,
  ),
  'image': bridge.SkotiqError(
    kind: bridge.ErrorKind.image,
    message: 'bad stride',
    retryable: false,
  ),
  'noImageAvailable': bridge.SkotiqError(
    kind: bridge.ErrorKind.noImageAvailable,
    message: '',
    retryable: false,
  ),
  'exposureCancelled': bridge.SkotiqError(
    kind: bridge.ErrorKind.exposureCancelled,
    message: '',
    retryable: false,
  ),
  'exposureFailed': bridge.SkotiqError(
    kind: bridge.ErrorKind.exposureFailed,
    message: 'Image is completely saturated',
    deviceId: 'native:zwo:0',
    retryable: false,
  ),
  'io': bridge.SkotiqError(
    kind: bridge.ErrorKind.io,
    message: 'disk gone',
    retryable: false,
  ),
  'serialization': bridge.SkotiqError(
    kind: bridge.ErrorKind.serialization,
    message: 'bad json',
    retryable: false,
  ),
  'internal': bridge.SkotiqError(
    kind: bridge.ErrorKind.internal,
    message: 'bug',
    retryable: false,
  ),
  'cancelled': bridge.SkotiqError(
    kind: bridge.ErrorKind.cancelled,
    message: '',
    retryable: false,
  ),
  'runtimeInitFailed': bridge.SkotiqError(
    kind: bridge.ErrorKind.runtimeInitFailed,
    message: 'no tokio',
    retryable: false,
  ),
  'runStillPaused': bridge.SkotiqError(
    kind: bridge.ErrorKind.runStillPaused,
    message: 'weather turned unsafe',
    retryable: true,
  ),
  'noStarSelected': bridge.SkotiqError(
    kind: bridge.ErrorKind.noStarSelected,
    message: 'PHD2 has no star selected',
    retryable: true,
  ),
  'noGuideStarFound': bridge.SkotiqError(
    kind: bridge.ErrorKind.noGuideStarFound,
    message: 'No guide star found in the frame',
    retryable: true,
  ),
  'executorNotIdle': bridge.SkotiqError(
    kind: bridge.ErrorKind.executorNotIdle,
    message: 'The sequencer is running',
    retryable: true,
  ),
  'noSequenceLoaded': bridge.SkotiqError(
    kind: bridge.ErrorKind.noSequenceLoaded,
    message: 'No sequence loaded',
    retryable: true,
  ),
  'runHeldByAction': bridge.SkotiqError(
    kind: bridge.ErrorKind.runHeldByAction,
    message: 'A manual action holds the run paused',
    retryable: true,
  ),
  'depthLockNoSuchGoal': bridge.SkotiqError(
    kind: bridge.ErrorKind.depthLockNoSuchGoal,
    message: 'no DepthLock goal m42',
    retryable: true,
  ),
  'depthLockStaleRevision': bridge.SkotiqError(
    kind: bridge.ErrorKind.depthLockStaleRevision,
    message: 'stale revision for DepthLock goal m42',
    retryable: true,
  ),
  'depthLockUnavailable': bridge.SkotiqError(
    kind: bridge.ErrorKind.depthLockUnavailable,
    message: 'DepthLock storage is not initialized',
    retryable: true,
  ),
  'liveStackMisaligned': bridge.SkotiqError(
    kind: bridge.ErrorKind.liveStackMisaligned,
    message: 'Inconsistent star matches for alignment',
    retryable: false,
  ),
  'liveStackOtherFilter': bridge.SkotiqError(
    kind: bridge.ErrorKind.liveStackOtherFilter,
    message: 'Frame of another filter not stacked: R',
    retryable: false,
  ),
  'liveStackUnreadable': bridge.SkotiqError(
    kind: bridge.ErrorKind.liveStackUnreadable,
    message: 'Failed to read frame image: gone',
    retryable: false,
  ),
  'liveStackTooFewReferenceStars': bridge.SkotiqError(
    kind: bridge.ErrorKind.liveStackTooFewReferenceStars,
    message:
        'Failed to initialize stacker: Reference frame has only 3 stars, need at least 8 for alignment',
    retryable: false,
  ),
};

final _fixture = File('test/headless_api/fixtures/bridge_error_text.json');

Map<String, Object?> _core(bridge.SkotiqError error) {
  final core = skotiqErrorFromBridge(error);
  return {
    'category': core.category.name,
    'message': core.message,
    'userMessage': core.userMessage,
    'reason': core.reason,
    'isRecoverable': core.isRecoverable,
    'shouldReconnect': core.shouldReconnect,
    'isTimeout': core.isTimeout,
    'deviceId': core.deviceId,
    'errorCode': core.errorCode,
    'bridgeErrorMessage': bridgeErrorMessage(error),
  };
}

Future<Map<String, Object?>> _host(bridge.SkotiqError error) async {
  final handler = errorTranslationMiddleware(
    logError: (_, {fields}) {},
    requestIdFor: (_) => 'test-request-id',
  )((_) => throw error);
  final response = await handler(
    Request('GET', Uri.parse('http://localhost/api/pin')),
  );
  return {
    'status': response.statusCode,
    'body': jsonDecode(await response.readAsString()),
    'describeBackendError': describeBackendError(error),
  };
}

void main() {
  final record = Platform.environment['SKOTIQ_RECORD_REPLIES'] == '1';
  final recorded = <String, Object?>{};
  final expected = record
      ? const <String, Object?>{}
      : jsonDecode(_fixture.readAsStringSync()) as Map<String, Object?>;

  test('every pinned row has a pin and every pin a row', () {
    if (record) return;
    expect(_variants.keys.toSet(), expected.keys.toSet());
  });

  test('every error kind has a row of its own name', () {
    for (final MapEntry(key: name, value: error) in _variants.entries) {
      expect(name, startsWith(error.kind.name));
    }
    expect(
      _variants.values.map((error) => error.kind).toSet(),
      bridge.ErrorKind.values.toSet(),
    );
  });

  for (final MapEntry(key: name, value: error) in _variants.entries) {
    test(name, () async {
      final row = {'core': _core(error), 'host': await _host(error)};
      if (record) {
        recorded[name] = row;
        return;
      }
      expect(row, expected[name]);
    });

    test('$name: a remote client reads the published sentence', () async {
      final sentence = bridgeErrorSentence(error).trim();
      if (sentence.isEmpty) return;
      final body = (await _host(error))['body'] as Map<String, Object?>;
      // A refusal with a code of its own may say it in the host's words.
      final reply = backendErrorReply(error)!;
      expect(body['message'], reply.isRefusal ? reply.message : sentence);
      expect(body['message'], isNot(error.toString()));
    });
  }

  tearDownAll(() {
    if (!record) return;
    _fixture.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(recorded)}\n',
    );
  });
}
