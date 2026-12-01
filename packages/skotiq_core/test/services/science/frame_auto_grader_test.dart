import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';

void main() {
  test('rules round-trip through JSON', () {
    const rules = FrameGradeRules(maxHfr: 2.8, minStars: 40);
    final restored = FrameGradeRules.fromJsonString(rules.toJsonString());
    expect(restored?.maxHfr, 2.8);
    expect(restored?.minStars, 40);
  });
}
