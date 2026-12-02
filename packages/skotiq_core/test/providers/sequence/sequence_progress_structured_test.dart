import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_bridge/events.dart'
    show
        InstructionProgressDetail,
        InstructionProgressDetail_Autofocus,
        InstructionProgressDetail_Exposure;

void main() {
  test('structured node progress does not clear legacy detail', () {
    final notifier = RunRecordNotifier();

    notifier.updateNodeProgress('exposure-1', 35, 'Frame 2/10');
    notifier.updateNodeStructuredProgress(
      'exposure-1',
      40,
      const InstructionProgressDetail_Exposure(
        frame: 3,
        total: 10,
        durationSecs: 180,
      ),
    );

    expect(notifier.state.progress.nodeProgressPercent['exposure-1'], 40);
    expect(
      notifier.state.progress.nodeProgressDetail['exposure-1'],
      'Frame 2/10',
    );
    expect(
      notifier.state.progress.nodeProgressStructuredDetail['exposure-1'],
      isA<InstructionProgressDetail_Exposure>(),
    );
  });

  // An autofocus reports "Point 4/9: pos 800" (free text) between the points
  // it measures; the panel reads the point, HFR and stars from the store.
  test('a step keeps its last reading across its free-text lines', () {
    final notifier = RunRecordNotifier();
    const measured = InstructionProgressDetail_Autofocus(
      step: 3,
      totalSteps: 9,
      currentHfr: 3.1,
      starCount: 40,
    );

    notifier.updateNodeStructuredProgress('af', 30, measured);
    notifier.updateNodeStructuredProgress(
      'af',
      35,
      const InstructionProgressDetail.generic(),
    );

    final progress = notifier.state.progress;
    expect(progress.nodeProgressStructuredDetail['af'], measured);
    expect(progress.nodeProgressPercent['af'], 35);
  });

  test(
    'a step names its frame type when it starts, and the next clears it',
    () {
      final notifier = RunRecordNotifier();

      notifier.beginStep(
        'darks',
        'TakeExposure',
        'TakeExposure',
        FrameType.dark,
      );
      expect(notifier.state.progress.currentFrameType, FrameType.dark);
      expect(notifier.state.progress.currentNodeId, 'darks');
      expect(notifier.state.progress.nodeStatuses['darks'], NodeStatus.running);

      notifier.updateProgress(message: 'Progress: 1/10 exposures');
      expect(notifier.state.progress.currentFrameType, FrameType.dark);

      notifier.beginStep('park', 'Park', 'Park', null);
      expect(notifier.state.progress.currentFrameType, isNull);
    },
  );
}
