import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';

void main() {
  test('typed exposure seconds are positive and finite', () {
    expect(parseExposureSeconds('2.5'), 2.5);
    expect(parseExposureSeconds(' 30 '), 30);
    expect(parseExposureSeconds('0'), isNull);
    expect(parseExposureSeconds('-1'), isNull);
    expect(parseExposureSeconds('abc'), isNull);
    expect(parseExposureSeconds('Infinity'), isNull);
    expect(parseExposureSeconds('9' * 400), isNull);
  });

  test('a typed gain or offset is a whole number from zero', () {
    expect(parseSensorLevel('0'), 0);
    expect(parseSensorLevel('120'), 120);
    expect(parseSensorLevel('-1'), isNull);
    expect(parseSensorLevel('1.5'), isNull);
  });
}
