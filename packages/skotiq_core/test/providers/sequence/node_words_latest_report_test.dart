// Words the app writes against a node replace its line. A reading the node
// reported last no longer describes that line, so the latest report becomes
// words; a hold or a wait stays the latest report the night header reads.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/events.dart';
import 'package:skotiq_core/providers.dart';

void main() {
  late ProviderContainer container;
  late RunRecordNotifier run;
  setUp(() {
    container = ProviderContainer();
    run = container.read(runRecordProvider.notifier);
  });
  tearDown(() => container.dispose());

  InstructionProgressDetail? latest(String id) =>
      container.read(sequenceProgressProvider).nodeLatestReport[id];

  test('words after a frame report replace it as the latest report', () {
    const frame = InstructionProgressDetail_Exposure(
      frame: 2,
      total: 4,
      durationSecs: 60,
    );
    run.updateNodeStructuredProgress('n', 50, frame);
    run.updateNodeWords('n', 0, 'Error: x');

    final progress = container.read(sequenceProgressProvider);
    expect(progress.nodeProgressDetail['n'], 'Error: x');
    expect(latest('n'), isA<InstructionProgressDetail_Generic>());
    expect(progress.nodeProgressStructuredDetail['n'], frame);
  });

  test('words during a flip hold keep the hold', () {
    const hold = InstructionProgressDetail.flipHold(
      exposureSecs: 300,
      firesInSecs: 120,
      hourAngleHours: -0.03,
      thresholdMin: 5,
    );
    run.updateNodeStructuredProgress('n', 0, hold);
    run.updateNodeWords('n', 0, 'Error: x');
    expect(latest('n'), hold);
  });

  test('words on a node with no report add none', () {
    run.updateNodeWords('n', 0, 'Error: x');
    expect(latest('n'), isNull);
  });
}
