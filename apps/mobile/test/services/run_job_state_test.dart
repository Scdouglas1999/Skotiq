import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_mobile/services/run_job_state.dart';

void main() {
  SequenceProgress running(String name, String? type) => SequenceProgress(
    currentNodeId: 'n1',
    currentNodeName: name,
    currentNodeType: type,
  );

  test('a step the phone holds no plan for is read by its type', () {
    expect(
      runningStepKind(running('Guide check', 'TakeExposure')),
      RunningStepKind.exposing,
    );
    expect(
      runningStepKind(running('Midnight refocus', 'Autofocus')),
      RunningStepKind.focusing,
    );
    expect(
      runningStepKind(running('Put M81 in the middle', 'CenterTarget')),
      RunningStepKind.centering,
    );
  });

  test('a step without a type is not guessed from its name', () {
    expect(
      runningStepKind(running('Focus check', null)),
      RunningStepKind.other,
    );
  });
}
