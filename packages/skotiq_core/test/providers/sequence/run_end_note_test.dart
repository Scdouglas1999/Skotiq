// What a run's end waits for, or did, reached only the host's log: the phone
// showed "Running" through a two-minute wait for the last frames' plate
// solves, and nothing said the run's guiding was stopped because it failed.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' show SequencerEvent;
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

  test("the run's end note outlives the run and the next run clears it", () {
    run.setLifecycle(SequenceExecutionState.running);
    foldRunEvent(
      run,
      const SequencerEvent.runEnding(
        note: 'Guiding stopped because the run failed',
      ),
    );
    foldRunEvent(run, const SequencerEvent.failed(error: 'trigger'));

    expect(
      container.read(runEndNoteProvider),
      'Guiding stopped because the run failed',
    );

    foldRunEvent(
      run,
      const SequencerEvent.started(sequenceName: 'M1', calibrationOnly: false),
    );

    expect(container.read(runEndNoteProvider), isNull);
  });
}
