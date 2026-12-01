// A run's end reaches the operator on whatever screen is open: its Session
// Report opens, or, for an unattended run, waits in Analytics > History.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/app.dart';
import 'package:skotiq_app/screens/analytics/widgets/session_report_dialog.dart';
import 'package:skotiq_app/startup/run_end_reports.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../harness/pump_app_screen.dart';

const _ended = SequenceTerminalRunResult(
  generation: 1,
  outcome: SequenceExecutionState.completed,
  runStatus: SequenceRunStatus.completed,
  runId: 11,
  dbSessionId: 7,
);

Future<HarnessHandle> _pumpOffSequencer(
  WidgetTester tester,
  SessionReportPresentation presentation,
) {
  return pumpAppScreen(
    tester,
    const StartupPrompts(child: Text('Tonight')),
    extraOverrides: [
      sessionReportPresentationProvider.overrideWithValue(presentation),
      promptForNotesAfterRunProvider.overrideWith((ref) async => false),
    ],
    settle: false,
  );
}

Future<void> _runEnds(
  WidgetTester tester,
  ProviderContainer container, {
  SequenceTerminalRunResult result = _ended,
  bool watched = true,
}) async {
  final run = container.read(runRecordProvider.notifier);
  if (watched) {
    run.setLifecycle(SequenceExecutionState.running);
    await tester.pump();
  }
  run.setLifecycle(result.outcome);
  run.seed((record) => record.copyWith(terminal: result));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('an unattended run that ends off the Sequencer queues its report',
      (tester) async {
    final handle =
        await _pumpOffSequencer(tester, SessionReportPresentation.queued);
    await _runEnds(tester, handle.container);

    expect(
      handle.container
          .read(pendingSessionReportsProvider)
          .map((r) => (r.sessionId, r.runId)),
      [(7, 11)],
    );
    expect(find.byType(SessionReportDialog), findsNothing);
  });

  testWidgets('a watched run that ends off the Sequencer opens its report',
      (tester) async {
    final handle =
        await _pumpOffSequencer(tester, SessionReportPresentation.modal);
    await _runEnds(tester, handle.container);

    expect(find.byType(SessionReportDialog), findsOneWidget);
    final dialog =
        tester.widget<SessionReportDialog>(find.byType(SessionReportDialog));
    expect((dialog.sessionId, dialog.runId), (7, 11));
    expect(handle.container.read(pendingSessionReportsProvider), isEmpty);
  });

  testWidgets(
      'a run that had already ended when this window learned of it '
      'opens and queues nothing', (tester) async {
    final handle =
        await _pumpOffSequencer(tester, SessionReportPresentation.queued);
    await _runEnds(tester, handle.container, watched: false);

    expect(handle.container.read(pendingSessionReportsProvider), isEmpty);
    expect(find.byType(SessionReportDialog), findsNothing);
  });

  testWidgets('one run is reported once, however often its end is repeated',
      (tester) async {
    final handle =
        await _pumpOffSequencer(tester, SessionReportPresentation.queued);
    await _runEnds(tester, handle.container);
    // A linked client reconnecting to the host is handed the same run's end
    // again, under the host's generation.
    final run = handle.container.read(runRecordProvider.notifier);
    run.seed((record) => record.copyWith(terminal: null));
    await tester.pump();
    await _runEnds(
      tester,
      handle.container,
      result: const SequenceTerminalRunResult(
        generation: 5,
        outcome: SequenceExecutionState.completed,
        runStatus: SequenceRunStatus.completed,
        runId: 11,
        dbSessionId: 7,
      ),
    );

    expect(handle.container.read(pendingSessionReportsProvider), hasLength(1));
  });

  testWidgets('a run that starts and ends within one frame is reported',
      (tester) async {
    final handle =
        await _pumpOffSequencer(tester, SessionReportPresentation.queued);
    final run = handle.container.read(runRecordProvider.notifier);
    run.setLifecycle(SequenceExecutionState.running);
    run.setLifecycle(SequenceExecutionState.completed);
    run.seed((record) => record.copyWith(terminal: _ended));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(handle.container.read(pendingSessionReportsProvider), hasLength(1));
  });

  test("another host's run with the same ids is its own run", () {
    final watch = RunEndWatch();
    watch.runIs(SequenceExecutionState.running);
    expect(watch.takes(_ended), isTrue);

    watch.hostChanged();
    watch.runIs(SequenceExecutionState.running);
    expect(watch.takes(_ended), isTrue);

    watch.runIs(SequenceExecutionState.running);
    expect(watch.takes(_ended), isFalse, reason: 'the same run, again');
  });
}
