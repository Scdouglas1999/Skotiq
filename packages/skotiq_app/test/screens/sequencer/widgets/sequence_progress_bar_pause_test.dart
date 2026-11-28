// Widget test for SequenceProgressBar pause behaviour.
//
// Verifies that:
//   * The background-pulse `AnimationController` runs while the sequence is
//     executing (or idle) and stops when the execution state flips to
//     `SequenceExecutionState.paused`.
//   * When paused with no current node, the fallback label renders the
//     paused-aware copy instead of the misleading "Starting..." string.
//
// Implementation notes:
//   * We dig the `AnimationController` out of the State via a global key on
//     the widget under test. The state class is private to the library, so
//     we look up the `Ticker` and assert via `isAnimating` reachable through
//     `AnimatedBuilder`'s listenable.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_progress_bar.dart';
import 'package:skotiq_app/services/night_actions/night_action_api.dart';
import 'package:skotiq_app/services/night_actions/night_action_controller.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

/// Locate the SequenceProgressBar's background-pulse `AnimationController`.
///
/// `find.byType(AnimatedBuilder).first` is not reliable: framework wrappers
/// (MaterialApp/Title/…) insert AnimatedBuilders whose `animation` is a
/// `ValueNotifier`, which fails the cast to `AnimationController`.
/// SequenceProgressBar also nests a second AnimatedBuilder
/// (`_PulsingIndicator`'s breathing dot) when `!isPaused`. The public
/// `debugPulseControllerForTesting` accessor locks onto the right controller
/// without subtree guesswork.
AnimationController _pulseControllerOf(WidgetTester tester) {
  final state = tester.state<SequenceProgressBarState>(
    find.byType(SequenceProgressBar),
  );
  return state.debugPulseControllerForTesting;
}

Widget _harness({
  required SequenceExecutionState execState,
  SequenceProgress? progress,
  String? pauseReason,
  bool heldByAction = false,
  ManualActionState? action,
  String? endNote,
}) {
  return ProviderScope(
    overrides: [
      runRecordProvider.overrideWith(
        (ref) => RunRecordNotifier(
          ref,
          RunRecord(
            lifecycle: execState,
            progress: progress ?? const SequenceProgress(),
            pauseReason: pauseReason,
            heldByAction: heldByAction,
            endNote: endNote,
          ),
        ),
      ),
      if (action != null) nightActionStateProvider.overrideWithValue(action),
    ],
    child: MaterialApp(
      theme: SkotiqTheme.dark,
      home: Builder(
        builder: (ctx) {
          final colors = SkotiqColors.of(ctx);
          return Scaffold(
            body: SequenceProgressBar(colors: colors),
          );
        },
      ),
    ),
  );
}

void main() {
  testWidgets(
      'a phone\'s run band says why a trigger paused the run, not '
      'the frame the step went on to report', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const why = 'Paused: Mount Tracking Lost fired';
    await tester.pumpWidget(_harness(
      execState: SequenceExecutionState.paused,
      pauseReason: why,
      progress: const SequenceProgress(
        state: SequenceExecutionState.paused,
        currentNodeName: 'R 10s guided',
        message: 'Exposure: Frame 8/90',
        messageIsFrameCount: true,
        totalExposures: 90,
        completedExposures: 8,
      ),
    ));
    await tester.pump();

    expect(find.text(why), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in const <double>[390, 1200]) {
    testWidgets('a run an autofocus holds says so on the run band at $width px',
        (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_harness(
        execState: SequenceExecutionState.paused,
        heldByAction: true,
        action: const ManualActionState(
          phase: ManualActionPhase.running,
          active: ManualActionId.autofocus,
          startedRunPause: true,
        ),
        progress: const SequenceProgress(
          state: SequenceExecutionState.paused,
          currentNodeName: 'R 10s guided',
          message: 'Exposure: Frame 10/90',
          messageIsFrameCount: true,
          totalExposures: 90,
          completedExposures: 10,
        ),
      ));
      await tester.pump();

      expect(find.text('Paused for autofocus'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
      "a phone's run band says what the run's end waits for, not the "
      'last frame count', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const waits = 'Ending the run: finishing the plate solves of the last 8 '
        'frames (up to 120 s)';
    await tester.pumpWidget(_harness(
      execState: SequenceExecutionState.running,
      endNote: waits,
      progress: const SequenceProgress(
        state: SequenceExecutionState.running,
        currentNodeName: 'R 1s short',
        message: 'Exposure: Frame 8/8',
        messageIsFrameCount: true,
        totalExposures: 8,
        completedExposures: 8,
      ),
    ));
    await tester.pump();

    expect(find.text(waits), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('SequenceProgressBar pause animation', () {
    testWidgets(
      'pulse controller stops when execution state flips to paused',
      (tester) async {
        // We mutate the override target THROUGH the provider rather than
        // calling pumpWidget twice with different overrides. pumpWidget on
        // the same widget type reuses the existing State (and the existing
        // ProviderScope's ProviderContainer), so the second override never
        // takes effect — `_syncPulse` would never see isPaused flip.
        // Driving the StateProvider directly via the ProviderContainer
        // makes the watch fire correctly and is closer to how the real app
        // toggles paused state at runtime.
        await tester.pumpWidget(
          _harness(execState: SequenceExecutionState.running),
        );
        await tester.pump(const Duration(milliseconds: 16));

        final runningController = _pulseControllerOf(tester);
        expect(runningController.isAnimating, isTrue,
            reason: 'pulse should be running while the sequence is running');

        // Flip to paused via the live ProviderContainer.
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SequenceProgressBar)),
        );
        container
            .read(runRecordProvider.notifier)
            .setLifecycle(SequenceExecutionState.paused);
        await tester.pump(const Duration(milliseconds: 16));

        expect(runningController.isAnimating, isFalse,
            reason: 'pulse should freeze while the sequence is paused');
      },
    );

    testWidgets(
      'pulse controller resumes when execution leaves paused',
      (tester) async {
        await tester.pumpWidget(
          _harness(execState: SequenceExecutionState.paused),
        );
        await tester.pump(const Duration(milliseconds: 16));
        final controller = _pulseControllerOf(tester);
        expect(controller.isAnimating, isFalse);

        final container = ProviderScope.containerOf(
          tester.element(find.byType(SequenceProgressBar)),
        );
        container
            .read(runRecordProvider.notifier)
            .setLifecycle(SequenceExecutionState.running);
        await tester.pump(const Duration(milliseconds: 16));

        expect(controller.isAnimating, isTrue,
            reason: 'pulse should resume once the sequence is running again');
      },
    );

    testWidgets(
      'paused + null currentNodeName shows the paused-aware fallback',
      (tester) async {
        await tester.pumpWidget(_harness(
          execState: SequenceExecutionState.paused,
          progress: const SequenceProgress(),
        ));
        await tester.pump();

        expect(find.text('Starting...'), findsNothing,
            reason: 'must not say "Starting..." while paused');
        expect(find.text('Paused: no active node'), findsOneWidget);
      },
    );

    testWidgets(
      'running + null currentNodeName still shows "Starting..."',
      (tester) async {
        await tester.pumpWidget(_harness(
          execState: SequenceExecutionState.running,
          progress: const SequenceProgress(),
        ));
        await tester.pump();

        expect(find.text('Starting...'), findsOneWidget);
      },
    );
  });
}
