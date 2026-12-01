import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/run_control/run_control.dart';
import 'package:skotiq_core/models.dart';

void main() {
  test('a run is live in exactly the states core calls busy', () {
    for (final state in SequenceExecutionState.values) {
      for (final held in [false, true]) {
        final phase = liveRunPhaseOf(state, heldByAction: held);
        expect(
          phase?.isRunLive ?? false,
          state.isBusy,
          reason: '$state (held by an action: $held)',
        );
      }
    }
  });

  test('each phase is before, during or after the run', () {
    for (final phase in NightRunPhase.values) {
      final after = phase == NightRunPhase.finished;
      expect(
        [phase.isBeforeRun, phase.isRunLive, after].where((b) => b).length,
        1,
        reason: '$phase',
      );
    }
  });

  test('the run holds the rig while running or paused, not while ending', () {
    expect(
      NightRunPhase.values.where((p) => p.holdsRun),
      [
        NightRunPhase.running,
        NightRunPhase.pausedByUser,
        NightRunPhase.pausedForAction,
      ],
    );
    expect(
      NightRunPhase.values.where((p) => p.isPaused),
      [NightRunPhase.pausedByUser, NightRunPhase.pausedForAction],
    );
    expect(
      NightRunPhase.values.where((p) => p.isBeforeRun),
      [NightRunPhase.notSetUp, NightRunPhase.ready, NightRunPhase.armed],
    );
  });
}
