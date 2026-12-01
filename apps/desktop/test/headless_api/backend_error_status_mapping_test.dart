import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge_error;
import 'package:skotiq_desktop/headless_api_server/http_middleware.dart';
import 'package:shelf/shelf.dart';

/// Pins the `SkotiqError` -> HTTP status table in
/// `errorTranslationMiddleware`.
///
/// The table exists so a remote client gets an actionable status instead of an
/// opaque 500, and only genuinely internal faults fall through to `orElse`.
/// Observed live: a completely saturated frame from a real ASI1600MM-Cool
/// answers `500 internal_error` when the bridge reports the rejection as the
/// unclassified `OperationFailed` and nothing maps the frame-rejection case.
/// `ExposureFailed` carries it and maps to 422.
void main() {
  Future<Response> throwing(bridge_error.SkotiqError error) async {
    final handler = errorTranslationMiddleware(
      logError: (_, {fields}) {},
      requestIdFor: (_) => 'test-request-id',
    )((_) => throw error);
    return await handler(Request('POST', Uri.parse('http://localhost/api/x')));
  }

  Future<({int status, Map<String, Object?> body})> call(
    bridge_error.SkotiqError error,
  ) async {
    final response = await throwing(error);
    final body =
        jsonDecode(await response.readAsString()) as Map<String, Object?>;
    return (status: response.statusCode, body: body);
  }

  test('a validation-rejected frame is 422, not 500', () async {
    const reason =
        'Image is completely saturated (min value 65224 >= 65024) - '
        'significantly reduce exposure time or gain';
    final result = await call(
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.exposureFailed,
        message: reason,
        deviceId: 'native:zwo:0',
        retryable: false,
      ),
    );

    expect(result.status, 422);
    // Below 500 the envelope must say `device_error`: the camera worked and the
    // server did not fail, so a retry-on-5xx client must not treat this as
    // transient.
    expect(result.body['error'], 'device_error');
    // The operator-actionable reason has to survive to the wire.
    expect(result.body['message'], contains('completely saturated'));
    expect(result.body['message'], contains('reduce exposure time or gain'));
    expect(result.body['requestId'], 'test-request-id');
    // The wire body must never carry the freezed constructor form
    // ("SkotiqError.exposureFailed(cameraId: …)"); named-field variants have no
    // `field0`.
    expect(
      result.body['message'],
      reason,
      reason: 'reason verbatim, no wrapper',
    );
    expect(result.body['message'], isNot(contains('SkotiqError')));
    expect(result.body['message'], isNot(contains('cameraId:')));
  });

  test('a manual operation refused because a run drives the rig is a 409 '
      'sequencer_busy with the run\'s reason', () async {
    const reason = 'A sequence is running; it owns the mount and camera';
    final result = await call(
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.executorNotIdle,
        message: reason,
        retryable: true,
      ),
    );

    expect(result.status, 409);
    expect(result.body, {
      'error': 'sequencer_busy',
      'message': reason,
      'requestId': 'test-request-id',
    });
  });

  test('genuine internal faults still answer 500 internal_error', () async {
    final result = await call(
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.operationFailed,
        message: 'SDK error: Failed to call method StartExposure',
        retryable: true,
      ),
    );

    expect(result.status, 500);
    expect(result.body['error'], 'internal_error');
  });

  // The wire `message` is rendered verbatim by remote/mobile clients, so it
  // must always be a sentence an operator can act on. A message cleaner that
  // only unwraps variants with a single positional `field0` lets zero-arg and
  // named-field variants fall through to `toString()`, which is the freezed
  // constructor form ("SkotiqError.noImageAvailable()").
  test('no variant ever leaks the freezed constructor form', () async {
    final variants = <bridge_error.SkotiqError>[
      // zero-arg
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.noImageAvailable,
        message: '',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.exposureCancelled,
        message: '',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.cancelled,
        message: '',
        retryable: false,
      ),
      // named-field
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.hardware,
        message: 'shutter jam',
        deviceId: 'native:zwo:0',
        retryable: true,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.connectionFailed,
        message: 'device busy',
        deviceId: 'native:zwo:0',
        retryable: true,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.disconnected,
        message: 'cable pulled',
        deviceId: 'native:zwo:0',
        retryable: true,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.timeout,
        message: 'native:zwo:0 timed out after 30s during download',
        deviceId: 'native:zwo:0',
        retryable: true,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.busy,
        message: 'exposing',
        deviceId: 'native:zwo:0',
        retryable: true,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.invalidState,
        message: 'Guiding is paused. Resume guiding before dithering.',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.notSupported,
        message: 'Operation not supported',
        deviceId: '',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.invalidDeviceId,
        message: 'Invalid INDI device ID format',
        deviceId: '',
        retryable: false,
      ),
      // positional
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.operationFailed,
        message: 'sdk blew up',
        retryable: true,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.internal,
        message: 'bug',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.runtimeInitFailed,
        message: 'no tokio',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.image,
        message: 'bad stride',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.io,
        message: 'disk gone',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.serialization,
        message: 'bad json',
        retryable: false,
      ),
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.invalidInput,
        message: 'nope',
        retryable: false,
      ),
    ];

    for (final variant in variants) {
      final result = await call(variant);
      final message = result.body['message'] as String?;
      expect(message, isNotNull, reason: '${variant.kind} produced no message');
      expect(
        message,
        isNot(contains('SkotiqError')),
        reason: '${variant.kind} leaked the debug form: $message',
      );
      expect(
        message!.trim(),
        isNotEmpty,
        reason: '${variant.kind} produced an empty message',
      );
    }
  });

  test('the rest of the mapping table is unchanged', () async {
    final expected = <bridge_error.SkotiqError, int>{
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.notSupported,
        message: 'setGain',
        deviceId: 'ascom:X',
        retryable: false,
      ): 501,
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.notConnected,
        message: 'native:zwo:0',
        deviceId: 'native:zwo:0',
        retryable: false,
      ): 409,
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.deviceNotFound,
        message: 'native:zwo:9',
        deviceId: 'native:zwo:9',
        retryable: false,
      ): 404,
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.invalidParameter,
        message: 'gain',
        retryable: false,
      ): 400,
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.exposureCancelled,
        message: '',
        retryable: false,
      ): 409,
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.noImageAvailable,
        message: '',
        retryable: false,
      ): 404,
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.timeout,
        message: 'slew',
        retryable: true,
      ): 504,
      // A paused guider asked to dither: the request does not fit the state.
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.invalidState,
        message: 'Guiding is paused. Resume guiding before dithering.',
        retryable: false,
      ): 409,
    };

    // The wire code per status. Only a genuine 500 is `internal_error`:
    // covering everything `>= 500` with it makes a capability the camera does
    // not have — `POST /api/camera/cooling` on a cooler-less camera — read as
    // an appliance fault.
    const codeForStatus = <int, String>{
      400: 'device_error',
      404: 'device_error',
      409: 'device_error',
      501: 'not_supported',
      502: 'device_unreachable',
      504: 'device_timeout',
    };

    for (final entry in expected.entries) {
      final result = await call(entry.key);
      expect(
        result.status,
        entry.value,
        reason: '${entry.key.runtimeType} should map to ${entry.value}',
      );
      expect(
        result.body['error'],
        codeForStatus[entry.value],
        reason:
            '${entry.key.runtimeType} (${entry.value}) must not be labeled '
            'internal_error — no retry and no restart clears a capability the '
            'device does not have',
      );
    }
  });

  test('a not-supported capability is not an internal fault', () async {
    // The exact rig case, kept as its own test because the label is the
    // finding: the status was right and the code pointed at the appliance.
    final result = await call(
      const bridge_error.SkotiqError(
        kind: bridge_error.ErrorKind.notSupported,
        message: 'setCoolerOn',
        deviceId: 'native:zwo:1',
        retryable: false,
      ),
    );

    expect(result.status, 501);
    expect(result.body['error'], 'not_supported');
    expect(result.body['error'], isNot('internal_error'));
  });
}
