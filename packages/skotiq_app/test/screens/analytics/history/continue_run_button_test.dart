// History offers to continue the run its checkpoint belongs to, and only that
// run: a stopped run is continued from here instead of being raised at launch.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/analytics/history/continue_run_button.dart';
import 'package:skotiq_core/database.dart' show SequenceRun;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

DateTime _at(int h, int m) => DateTime.utc(2026, 11, 27, h, m);

SequenceRun _run(int id, String name, DateTime startedAt) => SequenceRun(
      id: id,
      sequenceName: name,
      startedAt: startedAt,
      endedAt: startedAt.add(const Duration(minutes: 10)),
      status: SequenceRunStatus.stoppedResumable.token,
      statsJson: '{}',
    );

ContinuableRun _checkpoint({int? runId}) => ContinuableRun(
      CheckpointInfo(
        sequenceName: 'M74 Plan',
        timestamp: _at(16, 31),
        completedExposures: 5,
        completedIntegrationSecs: 50,
        canResume: true,
        ageSeconds: 60,
        ended: 'stopped',
        sequenceRunId: runId,
      ),
    );

Future<void> _pumpRows(
  WidgetTester tester, {
  required Future<ContinuableRun?> Function() read,
  required List<SequenceRun> runs,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        continuableRunProvider.overrideWith((ref) => read()),
        sequenceRunsProvider.overrideWith((ref) => Stream.value(runs)),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: Column(
            children: [
              for (final r in runs)
                Row(
                  children: [
                    Text('row ${r.id}'),
                    ContinueRunButton(key: ValueKey(r.id), runId: r.id),
                  ],
                ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Finder _buttonOn(int runId) => find.descendant(
      of: find.byKey(ValueKey(runId)),
      matching: find.text('Continue run'),
    );

void main() {
  testWidgets('only the run the checkpoint names offers to continue it',
      (tester) async {
    // Two runs of the same plan; the checkpoint is the earlier one's.
    final runs = [
      _run(1, 'M74 Plan', _at(15, 40)),
      _run(2, 'M74 Plan', _at(16, 20)),
    ];
    await _pumpRows(tester,
        read: () async => _checkpoint(runId: 1), runs: runs);

    expect(_buttonOn(1), findsOneWidget);
    expect(_buttonOn(2), findsNothing);
  });

  testWidgets('a run the checkpoint names offers it whatever the clocks say',
      (tester) async {
    // The run row's start reads later than the checkpoint's save time.
    final runs = [_run(4, 'M74 Plan', _at(16, 40))];
    await _pumpRows(tester,
        read: () async => _checkpoint(runId: 4), runs: runs);

    expect(_buttonOn(4), findsOneWidget);
  });

  testWidgets('a checkpoint that names no run offers it on no row',
      (tester) async {
    final runs = [_run(1, 'M74 Plan', _at(16, 20))];
    await _pumpRows(tester, read: () async => _checkpoint(), runs: runs);

    expect(find.text('Continue run'), findsNothing);
  });

  testWidgets('a checkpoint that cannot be read says so on the newest run',
      (tester) async {
    final runs = [
      _run(1, 'M74 Plan', _at(15, 40)),
      _run(2, 'M74 Plan', _at(16, 20)),
    ];
    await _pumpRows(
      tester,
      read: () async => throw StateError('checkpoint file is not valid JSON'),
      runs: runs,
    );

    Finder noteOn(int id) => find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Tooltip &&
                (w.message ?? '').contains(
                  'Could not read the run checkpoint: checkpoint file is not '
                  'valid JSON',
                ),
          ),
        );
    expect(noteOn(2), findsOneWidget);
    expect(noteOn(1), findsNothing);
    expect(find.text('Continue run'), findsNothing);
  });
}
