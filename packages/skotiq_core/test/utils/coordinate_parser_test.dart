import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/utils/coordinate_parser.dart';

/// Each row: input, typed-field result ([CoordinateParser.parseRa] /
/// [CoordinateParser.parseDec]), imported-data result.
typedef _Row = (String, double?, double?);

const List<_Row> _raRows = [
  ('12:30:45.67', 12.512686, 12.512686),
  ('12:30', 12.5, 12.5),
  ('12', 12.0, 12.0),
  ('23.99', 23.99, 23.99),
  ('24.5', 1.633333, null),
  ('-1', null, null),
  ('12:30.5', 12.508333, 12.508333),
  ('12:30.5:00', null, null),
  ('12 30 00', 12.5, 12.5),
  ('12h30m00s', 12.5, 12.5),
  ('05H 30M 00S', 5.5, 5.5),
  ('12:30:00Z', null, 12.5),
  ('05h35mZZ', null, 5.583333),
  ('180d', 12.0, 12.0),
  ('180deg', 12.0, 12.0),
  ('12.5:30:00', null, null),
  ('24:00:00', null, null),
  ('12:60:00', null, null),
  ('', null, null),
  ('not a coord', null, null),
];

const List<_Row> _decRows = [
  ('+45:30:00.0', 45.5, 45.5),
  ('-30:15:30', -30.258333, -30.258333),
  ('-00:30:00', -0.5, -0.5),
  ('45.5', 45.5, 45.5),
  ('-12:5.5', -12.091667, -12.091667),
  ('+12:60.0', null, null),
  ("+41°16'09\"", 41.269167, 41.269167),
  ('41 16 09', 41.269167, 41.269167),
  ('-05°23′28″', null, -5.391111),
  ('+45D 30M 00S', 45.5, 45.5),
  ('+90:00:00', 90.0, 90.0),
  ('+90:00:01', null, null),
  ('91', null, null),
  ('-95.0', null, null),
  ('', null, null),
  ('also not', null, null),
];

void _expectRow(double? actual, double? expected, String reason) {
  if (expected == null) {
    expect(actual, isNull, reason: reason);
  } else {
    expect(actual, closeTo(expected, 1e-5), reason: reason);
  }
}

void main() {
  test('typed RA fields', () {
    for (final (input, typed, _) in _raRows) {
      _expectRow(CoordinateParser.parseRa(input), typed, '"$input"');
    }
  });

  test('typed Dec fields', () {
    for (final (input, typed, _) in _decRows) {
      _expectRow(CoordinateParser.parseDec(input), typed, '"$input"');
    }
  });

  test('imported RA: a plain decimal is hours, never degrees', () {
    for (final (input, _, imported) in _raRows) {
      _expectRow(CoordinateParser.parseCatalogRa(input), imported, '"$input"');
    }
  });

  test('imported Dec', () {
    for (final (input, _, imported) in _decRows) {
      _expectRow(CoordinateParser.parseCatalogDec(input), imported, '"$input"');
    }
  });
}
