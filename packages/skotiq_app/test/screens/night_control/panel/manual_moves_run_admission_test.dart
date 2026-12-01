// Tonight's focuser and filter controls follow the run's admission of manual
// moves: off while the run drives the rig, on while it is paused (the move
// holds the paused run), as every other screen's controls are.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/panel/camera/camera_panel_vm.dart';
import 'package:skotiq_app/screens/night_control/panel/focus/focus_panel_vm.dart';
import 'package:skotiq_app/services/run_control/run_control.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../../harness/mock_backend.dart';
import '../../../harness/mock_database.dart';
import '../../../harness/pump_app_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ({bool focuser, bool filter}) heldWhile(
    SequenceExecutionState state,
    NightRunPhase phase,
  ) {
    final database = mockDatabase();
    final container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith(
          (ref) => TestBackendNotifier(ref, mockBackend()),
        ),
        databaseProvider.overrideWithValue(database),
        nightRunPhaseProvider.overrideWithValue(phase),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(database.close);
    container.read(runRecordProvider.notifier).setLifecycle(state);
    return (
      focuser: container.read(nightFocusPanelProvider).focuserHeld,
      filter: container.read(nightCameraPanelProvider).filterHeld,
    );
  }

  test('a running run holds the focuser and the wheel', () {
    expect(
      heldWhile(SequenceExecutionState.running, NightRunPhase.running),
      (focuser: true, filter: true),
    );
  });

  test('a paused run leaves them to the operator', () {
    expect(
      heldWhile(SequenceExecutionState.paused, NightRunPhase.pausedByUser),
      (focuser: false, filter: false),
    );
  });

  test('no run leaves them to the operator', () {
    expect(
      heldWhile(SequenceExecutionState.idle, NightRunPhase.ready),
      (focuser: false, filter: false),
    );
  });
}
