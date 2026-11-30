// The sentence this app shows for a native failure whose payload is only the
// driver's token ("set_simulation_mode(true)", "slew", "gain") names what
// failed, as it did before the GUI took the published remote wording; the
// host's reply to a remote client keeps the published sentence.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/errors.dart';

typedef _Row = ({bridge.SkotiqError error, String shown, String published});

final _rows = <String, _Row>{
  'notSupported': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.notSupported,
      message: 'set_simulation_mode(true)',
      deviceId: 'native:sim:0',
      retryable: false,
    ),
    shown: "'native:sim:0' does not support: set_simulation_mode(true)",
    published: 'set_simulation_mode(true) (device native:sim:0)',
  ),
  'timeout': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.timeout,
      message: 'slew',
      retryable: true,
    ),
    shown: 'Operation timed out: slew',
    published: 'slew',
  ),
  'invalidParameter': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.invalidParameter,
      message: 'gain',
      retryable: false,
    ),
    shown: 'Invalid parameter: gain',
    published: 'gain',
  ),
  'invalidInput': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.invalidInput,
      message: 'nope',
      retryable: false,
    ),
    shown: 'Invalid input: nope',
    published: 'nope',
  ),
  'image': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.image,
      message: 'bad stride',
      retryable: false,
    ),
    shown: 'Image error: bad stride',
    published: 'bad stride',
  ),
  'io': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.io,
      message: 'disk gone',
      retryable: false,
    ),
    shown: 'I/O error: disk gone',
    published: 'disk gone',
  ),
  'serialization': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.serialization,
      message: 'bad json',
      retryable: false,
    ),
    shown: 'Serialization error: bad json',
    published: 'bad json',
  ),
  'internal': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.internal,
      message: 'bug',
      retryable: false,
    ),
    shown: 'Internal error: bug',
    published: 'bug',
  ),
  'runtimeInitFailed': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.runtimeInitFailed,
      message: 'no tokio',
      retryable: false,
    ),
    shown: 'Runtime initialization failed: no tokio',
    published: 'no tokio',
  ),
  'exposureFailed with no reason': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.exposureFailed,
      message: '',
      deviceId: 'native:zwo:0',
      retryable: false,
    ),
    shown: "Exposure failed on 'native:zwo:0'",
    published: '',
  ),
  'operationFailed with no message': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.operationFailed,
      message: '  ',
      retryable: true,
    ),
    shown: 'Operation failed:   ',
    published: '  ',
  ),
  // A payload that is the driver's own sentence is shown as published.
  'exposureFailed with a reason': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.exposureFailed,
      message: 'Image is completely saturated',
      deviceId: 'native:zwo:0',
      retryable: false,
    ),
    shown: 'Image is completely saturated',
    published: 'Image is completely saturated',
  ),
  'operationFailed with a message': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.operationFailed,
      message: 'Failed to get lock position: no lock',
      retryable: true,
    ),
    shown: 'Failed to get lock position: no lock',
    published: 'Failed to get lock position: no lock',
  ),
  'connectionFailed': (
    error: const bridge.SkotiqError(
      kind: bridge.ErrorKind.connectionFailed,
      message: 'USB device busy',
      deviceId: 'native:zwo:0',
      retryable: true,
    ),
    shown: 'Could not connect to native:zwo:0: USB device busy',
    published: 'Could not connect to native:zwo:0: USB device busy',
  ),
};

void main() {
  for (final MapEntry(key: name, value: row) in _rows.entries) {
    test('$name: shown and published sentences', () {
      expect(skotiqErrorFromBridge(row.error).userMessage, row.shown);
      expect(bridgeErrorSentence(row.error), row.published);
    });
  }
}
