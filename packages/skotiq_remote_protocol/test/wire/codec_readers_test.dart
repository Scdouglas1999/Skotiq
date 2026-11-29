import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/codec.dart';

enum _Mode { headless, gui }

void main() {
  group('an enum read from its wire word', () {
    test('matches the name, or the word a writer gives', () {
      expect(enumFromWire(_Mode.values, 'gui'), _Mode.gui);
      expect(enumFromWire(_Mode.values, 'GUI'), isNull);
      expect(enumFromWire(_Mode.values, 'GUI', ignoreCase: true), _Mode.gui);
      expect(
        enumFromWire(_Mode.values, 'H', word: (m) => m.name[0].toUpperCase()),
        _Mode.headless,
      );
      expect(enumFromWire(_Mode.values, null), isNull);
    });

    test('is required or optional in a body like any other field', () {
      expect(
        requiredEnum({'mode': 'headless'}, 'mode', 'info', _Mode.values),
        _Mode.headless,
      );
      expect(
        () => requiredEnum({'mode': 'phone'}, 'mode', 'info', _Mode.values),
        throwsFormatException,
      );
      expect(optionalEnum({'mode': null}, 'mode', 'info', _Mode.values), null);
    });
  });

  test('an integer above its maximum is refused', () {
    expect(requiredInt({'n': 4}, 'n', 'row', min: 0, max: 4), 4);
    expect(
      () => requiredInt({'n': 5}, 'n', 'row', min: 0, max: 4),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'row.n must be at most 4',
        ),
      ),
    );
  });
}
