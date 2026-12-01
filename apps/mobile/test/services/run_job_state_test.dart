// The Live Activity and the watch complication read the run's state in one
// set of words; both Swift targets branch on exactly these.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_mobile/services/phone_run_snapshot.dart';
import 'package:skotiq_bridge/events.dart'
    show
        InstructionProgressDetail,
        InstructionProgressDetail_Autofocus,
        InstructionProgressDetail_Center,
        InstructionProgressDetail_Exposure;

String runJobState(
  SequenceExecutionState exec, {
  required SequenceProgress progress,
  Sequence? plan,
}) => PhoneRunSnapshot.of(exec, progress, plan: plan).jobState;

void main() {
  test('every run state has its word', () {
    const idle = SequenceProgress();
    final words = {
      for (final s in SequenceExecutionState.values)
        s.name: runJobState(s, progress: idle),
    };
    expect(words, {
      'idle': 'idle',
      'running': 'exposing',
      'paused': 'paused',
      'recovering': 'recovering',
      'stopping': 'stopping',
      'finalizing': 'stopping',
      'stopFailed': 'stopping',
      'cleanupFailed': 'stopping',
      'completed': 'completed',
      'failed': 'failed',
    });
  });

  group('a running step is read by what it reports, not its name', () {
    String word(String node, InstructionProgressDetail? reading) => runJobState(
      SequenceExecutionState.running,
      progress: SequenceProgress(
        currentNodeId: 'step',
        currentNodeName: node,
        nodeProgressStructuredDetail: {'step': ?reading},
      ),
    );

    test('an exposure step named for focusing is exposing', () {
      expect(
        word(
          'Ha focus field',
          const InstructionProgressDetail_Exposure(
            frame: 3,
            total: 20,
            durationSecs: 300,
          ),
        ),
        'exposing',
      );
    });

    test('a refocus reading leaves the step to its name', () {
      expect(
        word(
          'Lights',
          const InstructionProgressDetail_Autofocus(step: 9, totalSteps: 9),
        ),
        'exposing',
      );
      expect(
        word(
          'Autofocus',
          const InstructionProgressDetail_Autofocus(step: 4, totalSteps: 9),
        ),
        'focusing',
      );
    });

    test('a centering step under any name is centering', () {
      expect(
        word(
          'M31',
          const InstructionProgressDetail_Center(attempt: 1, maxAttempts: 5),
        ),
        'centering',
      );
    });
  });

  group('a step the plan holds is read by its type, not its name', () {
    String word(SequenceNode node) => runJobState(
      SequenceExecutionState.running,
      progress: SequenceProgress(
        currentNodeId: node.id,
        currentNodeName: node.name,
      ),
      plan: Sequence.create(name: 'Plan', nodes: {node.id: node}),
    );

    test('a centering step under any name is centering', () {
      expect(word(CenterNode(id: 'c', name: 'Frame up M31')), 'centering');
    });

    test('an exposure step named for focusing is exposing', () {
      expect(word(ExposureNode(id: 'e', name: 'Ha focus field')), 'exposing');
    });

    test('a dither is guiding', () {
      expect(word(DitherNode(id: 'd')), 'guiding');
    });

    test('an autofocus step under any name is focusing', () {
      expect(word(AutofocusNode(id: 'a', name: 'Before the flip')), 'focusing');
    });
  });

  test('a step the plan does not hold names what it does', () {
    String word(String node) => runJobState(
      SequenceExecutionState.running,
      progress: SequenceProgress(currentNodeName: node),
    );
    expect(word('Autofocus'), 'focusing');
    expect(word('Center target'), 'centering');
    expect(word('Start guiding'), 'guiding');
    expect(word('Lights'), 'exposing');
  });
}
