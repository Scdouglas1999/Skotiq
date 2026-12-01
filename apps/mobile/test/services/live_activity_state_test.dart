// The Live Activity's content state is the phone's run snapshot, under the
// field names of the Swift ContentState.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_mobile/services/live_activity_lifecycle_provider.dart';
import 'package:skotiq_mobile/services/phone_run_snapshot.dart';

void main() {
  test('the content state is the run as the snapshot has it', () {
    final run = PhoneRunSnapshot.of(
      SequenceExecutionState.running,
      const SequenceProgress(
        currentTarget: 'M74',
        completedExposures: 3,
        totalExposures: 75,
        elapsedSecs: 120.2,
        estimatedRemainingSecs: 3000,
        currentFilter: 'L',
        currentNodeName: 'Lights',
      ),
    );
    expect(liveActivityState(run).toArgs(), {
      'framesCompleted': 3,
      'framesTotal': 75,
      'elapsedSeconds': 120,
      'estimatedRemainingSeconds': 3000,
      'currentFilter': 'L',
      'currentHfr': null,
      'currentNodeName': 'Lights',
      'jobState': 'exposing',
    });
  });
}
