// The Sequencer shows a run for as long as the run holds the rig: through a
// recovery and on its way to stopped, not only while running or paused.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/imaging_status_strip.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_app/screens/sequencer/widgets/equipment_telemetry_strip.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_progress_bar.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree/ledger_columns.dart';
import 'package:skotiq_app/screens/sequencer/widgets/target_header_card.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';

Sequence _seedSequence() {
  final exposure = ExposureNode(name: 'Lum', durationSecs: 120, count: 10);
  final root = InstructionSetNode(name: 'Root');
  return Sequence.create(
    name: 'Test',
    nodes: {
      exposure.id: exposure.copyWith(parentId: root.id),
      root.id: root.copyWith(childIds: [exposure.id]),
    },
    rootNodeId: root.id,
  );
}

List<Override> _overrides(SequenceExecutionState state) {
  final notifier = CurrentSequenceNotifier();
  // ignore: invalid_use_of_protected_member
  notifier.state = _seedSequence();
  return [
    currentSequenceProvider.overrideWith((_) => notifier),
    ledgerClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
    runRecordProvider.overrideWith(
      (ref) => RunRecordNotifier(
        ref,
        RunRecord(
          lifecycle: state,
          progress: SequenceProgress(
            state: state,
            currentNodeName: 'Lum',
            message: 'Progress: 4/10 exposures',
            completedExposures: 4,
            totalExposures: 10,
          ),
        ),
      ),
    ),
  ];
}

const _shown = [
  SequenceExecutionState.running,
  SequenceExecutionState.paused,
  SequenceExecutionState.recovering,
  SequenceExecutionState.stopping,
  SequenceExecutionState.finalizing,
  SequenceExecutionState.stopFailed,
  SequenceExecutionState.cleanupFailed,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final state in SequenceExecutionState.values) {
    final shown = _shown.contains(state);
    testWidgets(
        'desktop, ${state.name}: progress bar and telemetry '
        '${shown ? 'shown' : 'hidden'}', (tester) async {
      final handle = await pumpAppScreen(
        tester,
        const SequencerScreen(),
        size: const Size(1280, 800),
        extraOverrides: _overrides(state),
        settle: false,
        registerTearDown: false,
      );
      addTearDown(handle.database.close);
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
      expect(find.byType(SequenceProgressBar),
          shown ? findsOneWidget : findsNothing);
      expect(
        find.byType(EquipmentTelemetryStrip),
        shown ? findsOneWidget : findsNothing,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
      handle.container.dispose();
      await tester.pump(const Duration(milliseconds: 10));
    });
  }

  for (final state in [
    SequenceExecutionState.recovering,
    SequenceExecutionState.stopFailed,
    SequenceExecutionState.idle,
  ]) {
    final shown = _shown.contains(state);
    testWidgets(
        'phone, ${state.name}: status strip ${shown ? 'shown' : 'hidden'}',
        (tester) async {
      await pumpAppScreen(
        tester,
        const SequencerScreen(),
        size: const Size(390, 844),
        extraOverrides: _overrides(state),
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
      expect(
        find.byType(ImagingStatusStrip),
        shown ? findsOneWidget : findsNothing,
      );
    });
  }

  for (final state in [
    SequenceExecutionState.recovering,
    SequenceExecutionState.stopping,
    SequenceExecutionState.completed,
  ]) {
    final shown = _shown.contains(state);
    testWidgets(
        'target card, ${state.name}: live counts '
        '${shown ? 'shown' : 'hidden'}', (tester) async {
      final target = TargetHeaderNode(
        targetName: 'M31',
        raHours: 0.712,
        decDegrees: 41.27,
      );
      final container = ProviderContainer(
        overrides: [
          ..._overrides(state),
          targetExecutionProgressProvider(target.id).overrideWithValue(
            const TargetExecutionProgress(
              totalFrames: 10,
              completedFrames: 4,
              totalIntegrationSecs: 1200,
              completedIntegrationSecs: 480,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      tester.view.devicePixelRatio = 1.0;
      // A phone: the card folds its altitude chart there.
      tester.view.physicalSize = const Size(560, 1400);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: Scaffold(
              body: SingleChildScrollView(
                child: TargetHeaderCard(
                  node: target,
                  colors: SkotiqColors.dark,
                  nodeStatus: NodeStatus.running,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('4/10 done'), shown ? findsOneWidget : findsNothing);
    });
  }
}
