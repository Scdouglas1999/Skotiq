// FrameGradeRules editing. Which frames the rules reject, and the reason
// each is rejected with, is the sequencer's review: test_fixtures/frame_review
// pins it and frame_grade_rules_review_test holds the app to it.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';

void main() {
  test('copyWith clear flags wipe individual rules', () {
    const base = FrameGradeRules(maxHfr: 2.0, minStars: 40);
    final cleared = base.copyWith(clearHfr: true);
    expect(cleared.maxHfr, isNull);
    expect(cleared.minStars, 40);
  });
}
