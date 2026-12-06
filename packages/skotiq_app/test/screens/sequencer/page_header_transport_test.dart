// The Sequencer page header must offer the transport the run's real state
// admits.
//
// The instrument bar is the app's one status surface, and the header carries
// the ACTION, so the header must not offer "Pause" on a paused run, or
// "Start" while the executor owns the tree.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree/ledger_columns.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart'
    show ButtonSize, HoldToConfirmButton, PageHeader, SkotiqButton;

import '../../harness/pump_app_screen.dart';

Sequence _seedSequence() {
  final exposure = ExposureNode(name: 'Lum', durationSecs: 120, count: 10);
  final root = InstructionSetNode(name: 'Root');
  final nodes = <String, SequenceNode>{
    exposure.id: exposure.copyWith(parentId: root.id),
    root.id: root.copyWith(childIds: [exposure.id]),
  };
  return Sequence.create(name: 'Test', nodes: nodes, rootNodeId: root.id);
}

/// Live validation that reports [issues] whatever the plan, so the header
/// reacts to the plan's problems and not to this test machine's setup.
class _FixedLiveValidation extends StateNotifier<LiveValidationState>
    implements LiveValidationNotifier {
  _FixedLiveValidation(List<ValidationIssue> issues)
      : super(LiveValidationState(
          result: ValidationResult(issues: issues, validatedAt: DateTime(2026)),
        ));
}

List<Override> _overrides(
  SequenceExecutionState state, {
  List<ValidationIssue> issues = const [],
}) {
  final notifier = CurrentSequenceNotifier();
  // ignore: invalid_use_of_protected_member
  notifier.state = _seedSequence();
  return [
    currentSequenceProvider.overrideWith((_) => notifier),
    runRecordProvider.overrideWith(
      (ref) => RunRecordNotifier(ref, RunRecord(lifecycle: state)),
    ),
    liveValidationProvider.overrideWith((ref) => _FixedLiveValidation(issues)),
    // The ledger ETA clock is a real periodic stream; in the fake-async
    // zone its timer outlives every pump and fails teardown.
    ledgerClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('phone', _phoneHeaderTests);

  // Desktop width: the chip is deliberately desktop/tablet-only (a phone
  // surfaces run state through the playback bar instead).
  const desktop = Size(1920, 1080);

  Future<void> pumpAt(
    WidgetTester tester,
    SequenceExecutionState state, {
    List<ValidationIssue> issues = const [],
  }) async {
    await pumpAppScreen(
      tester,
      const SequencerScreen(),
      size: desktop,
      extraOverrides: _overrides(state, issues: issues),
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 600));
  }

  void expectHeaderButtonsSmall(WidgetTester tester, List<String> labels) {
    final buttons = tester.widgetList<SkotiqButton>(
      find.descendant(
        of: find.byType(PageHeader),
        matching: find.byType(SkotiqButton),
      ),
    );
    expect(buttons.map((b) => b.label), containsAll(labels));
    for (final button in buttons) {
      expect(button.size, ButtonSize.small, reason: button.label);
    }
  }

  testWidgets('below the desktop width the header Save is a glyph',
      (tester) async {
    await pumpAppScreen(
      tester,
      const SequencerScreen(),
      size: const Size(832, 750),
      extraOverrides: _overrides(SequenceExecutionState.idle),
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byTooltip('Templates'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }

    // A foldable's inner screen in landscape: the words would take the
    // width the tab labels need.
    final header = find.byType(PageHeader);
    expect(
      find.descendant(of: header, matching: find.byTooltip('Save as template')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: header, matching: find.text('Save as template')),
      findsNothing,
    );
  });

  testWidgets('idle, every header action is the small button', (
    tester,
  ) async {
    await pumpAt(tester, SequenceExecutionState.idle);
    expectHeaderButtonsSmall(tester, ['Last run', 'Preflight', 'Start']);
  });

  testWidgets('blocked, the fix is the small button', (tester) async {
    await pumpAt(
      tester,
      SequenceExecutionState.idle,
      issues: const [
        ValidationIssue(
          severity: ValidationSeverity.error,
          category: ValidationCategory.targets,
          title: 'Invalid RA',
          description: 'RA is out of range',
        ),
      ],
    );
    expectHeaderButtonsSmall(tester, ['Fix 1 error']);
  });

  testWidgets('running, Pause and Stop are the small button', (tester) async {
    await pumpAt(tester, SequenceExecutionState.running);
    expectHeaderButtonsSmall(tester, ['Pause', 'Stop']);
  });

  testWidgets('a running sequence offers Pause and Stop', (tester) async {
    await pumpAt(tester, SequenceExecutionState.running);
    expect(find.text('Pause'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(
      find.text('Start'),
      findsNothing,
      reason: 'the sequence is already running',
    );
    // A stray tap on a Fold or tablet must not end the night.
    expect(
      find.ancestor(
        of: find.text('Stop'),
        matching: find.byType(HoldToConfirmButton),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a PAUSED sequence does not offer Pause', (tester) async {
    await pumpAt(tester, SequenceExecutionState.paused);
    expect(
      find.text('Pause'),
      findsNothing,
      reason: 'the rig is not exposing while the run is paused',
    );
    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
  });

  testWidgets('an idle sequence offers Start and nothing else', (tester) async {
    await pumpAt(tester, SequenceExecutionState.idle);
    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Stop'), findsNothing);
    expect(find.text('Pause'), findsNothing);
    expect(find.text('Resume'), findsNothing);
  });

  // Beside a red error count the header showed a bright green Start, and
  // pressing it opened a dialog that said "Cannot start".
  testWidgets('an idle plan that cannot start offers the fix, not Start',
      (tester) async {
    await pumpAt(
      tester,
      SequenceExecutionState.idle,
      issues: const [
        ValidationIssue(
          severity: ValidationSeverity.error,
          category: ValidationCategory.targets,
          title: 'Invalid RA',
          description: 'RA is out of range',
        ),
      ],
    );
    expect(find.text('Start'), findsNothing);
    expect(find.text('Fix 1 error'), findsOneWidget);
  });
}

void _phoneHeaderTests() {
  const phone = Size(360, 760);
  const warning = ValidationIssue(
    severity: ValidationSeverity.warning,
    category: ValidationCategory.targets,
    title: 'Low altitude',
    description: 'The target is low',
  );

  Future<void> pumpPhone(
    WidgetTester tester, {
    List<ValidationIssue> issues = const [],
  }) async {
    await pumpAppScreen(
      tester,
      const SequencerScreen(),
      size: phone,
      extraOverrides: _overrides(SequenceExecutionState.idle, issues: issues),
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 600));
  }

  Finder inHeader(Finder finder) =>
      find.descendant(of: find.byType(PageHeader), matching: finder);

  testWidgets('a phone header with issues lets the count open Preflight',
      (tester) async {
    await pumpPhone(tester, issues: const [warning]);
    expect(inHeader(find.byTooltip('Preflight')), findsNothing);
    expect(find.bySemanticsLabel('1 preflight issue'), findsOneWidget);
  });

  testWidgets('a phone keeps the Templates Save in the tab, not the header',
      (tester) async {
    await pumpPhone(tester);
    await tester.tap(find.byTooltip('Templates'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }

    expect(inHeader(find.byTooltip('Save as template')), findsNothing);
    expect(find.byTooltip('Save as template'), findsOneWidget);
  });

  testWidgets('a phone header without issues keeps the Preflight button',
      (tester) async {
    await pumpPhone(tester);
    expect(inHeader(find.byTooltip('Preflight')), findsOneWidget);
  });
}
