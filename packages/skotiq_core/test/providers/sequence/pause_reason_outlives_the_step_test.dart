// A paused run says why it paused for as long as it stays paused: the step in
// flight goes on rewriting the progress message after the pause ("Exposure:
// Frame 8/90"), and every surface read the reason from that message.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show SequencerEvent, SequencerPauseCause;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

void main() {
  late ProviderContainer container;
  late RunRecordNotifier run;

  setUp(() {
    container = ProviderContainer();
    run = container.read(runRecordProvider.notifier);
  });
  tearDown(() => container.dispose());

  test('the reason a trigger paused the run outlives the step\'s next '
      'reading', () {
    run.setLifecycle(SequenceExecutionState.running);
    foldRunEvent(
      run,
      const SequencerEvent.paused(
        pauseCause: SequencerPauseCause.trigger,
        pauseDetail: 'Mount Tracking Lost',
      ),
    );
    run.updateProgress(message: 'Exposure: Frame 8/90');

    expect(
      container.read(runPauseReasonProvider),
      'Paused: Mount Tracking Lost fired',
    );
  });

  test('a pause that gives no reason replaces the last one', () {
    run.setLifecycle(SequenceExecutionState.running);
    foldRunEvent(
      run,
      const SequencerEvent.paused(
        pauseCause: SequencerPauseCause.run,
        pauseDetail: 'Tracking was switched off',
      ),
    );
    foldRunEvent(
      run,
      const SequencerEvent.paused(pauseCause: SequencerPauseCause.unstated),
    );

    expect(container.read(runPauseReasonProvider), isNull);
  });

  test('a run that runs again has no pause reason', () {
    run.setLifecycle(SequenceExecutionState.running);
    foldRunEvent(
      run,
      const SequencerEvent.paused(pauseCause: SequencerPauseCause.operator_),
    );
    expect(container.read(runPauseReasonProvider), 'Paused by request');

    foldRunEvent(run, const SequencerEvent.resumed());

    expect(container.read(runPauseReasonProvider), isNull);
  });
}
