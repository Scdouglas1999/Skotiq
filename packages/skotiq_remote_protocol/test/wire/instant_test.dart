import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/codec.dart';

// Equality on DateTime also compares isUtc, so these hold in any host zone.
void main() {
  group('an instant with offset-less strings read as UTC', () {
    test('reads an offset-less bridge timestamp as UTC', () {
      final parsed = parseInstant(
        '2026-07-28T17:33:34',
        offsetless: Offsetless.utc,
      );
      expect(parsed.isUtc, isTrue);
      expect(parsed, DateTime.utc(2026, 7, 28, 17, 33, 34));
    });

    test('reads a fractional offset-less timestamp as UTC', () {
      expect(
        parseInstant('2026-07-28T17:33:34.250', offsetless: Offsetless.utc),
        DateTime.utc(2026, 7, 28, 17, 33, 34, 250),
      );
    });

    test('honors a trailing Z', () {
      expect(
        parseInstant('2026-07-28T17:33:34Z', offsetless: Offsetless.utc),
        DateTime.utc(2026, 7, 28, 17, 33, 34),
      );
    });

    test('honors a fixed positive offset', () {
      expect(
        parseInstant('2026-07-29T02:33:34+09:00', offsetless: Offsetless.utc),
        DateTime.utc(2026, 7, 28, 17, 33, 34),
      );
    });

    test('honors a fixed negative offset', () {
      expect(
        parseInstant('2026-07-28T13:33:34-04:00', offsetless: Offsetless.utc),
        DateTime.utc(2026, 7, 28, 17, 33, 34),
      );
    });

    test('honors an offset written without a colon', () {
      expect(
        parseInstant('2026-07-29T02:33:34+0900', offsetless: Offsetless.utc),
        DateTime.utc(2026, 7, 28, 17, 33, 34),
      );
    });

    test('accepts a space-separated date and time', () {
      expect(
        parseInstant('2026-07-28 17:33:34', offsetless: Offsetless.utc),
        DateTime.utc(2026, 7, 28, 17, 33, 34),
      );
    });

    test('throws on an unparseable value', () {
      expect(
        () => parseInstant('not-a-timestamp', offsetless: Offsetless.utc),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('an instant with offset-less strings read as local', () {
    test('reads an offset-less string as the same local wall-clock time', () {
      expect(
        parseInstant('2026-07-28T17:33:34', offsetless: Offsetless.local),
        DateTime(2026, 7, 28, 17, 33, 34),
      );
    });

    test('reads a string with an offset as a UTC value', () {
      final parsed = parseInstant(
        '2026-07-28T13:33:34-04:00',
        offsetless: Offsetless.local,
      );
      expect(parsed, DateTime.utc(2026, 7, 28, 17, 33, 34));
    });

    test('is null for null or a value that is not a time', () {
      expect(tryParseInstant(null, offsetless: Offsetless.local), isNull);
      expect(tryParseInstant('later', offsetless: Offsetless.local), isNull);
      expect(tryParseInstant('later', offsetless: Offsetless.utc), isNull);
    });
  });
}
