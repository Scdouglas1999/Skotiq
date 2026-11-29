import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart';

import '../../skotiq_core/test/harness/fixture.dart';

void main() {
  test('the handed-off recovery phase is a phase the sequencer sends', () {
    final words = (fixture('wire_words/recovery_phases.json') as List)
        .cast<String>();
    expect(words, contains(kRecoveryHandedOffPhase));
  });
}
