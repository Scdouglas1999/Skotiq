// The activity line of a live polar alignment run: what the rig is doing,
// with a timer that keeps counting between status events, the adjustment
// frame and the age of its last solve, and a failed frame in words.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/polar_alignment/polar_alignment_activity.dart';
import 'package:skotiq_app/screens/polar_alignment/widgets/polar_run_activity_line.dart';
import 'package:skotiq_core/bridge_events.dart'
    show PolarAlignActivity, PolarAlignStep;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

final _t0 = DateTime(2026, 11, 30, 22);

PolarAlignmentState _measuring(
  PolarAlignStep step,
  PolarAlignActivity activity, {
  int point = 2,
  double? duration,
  String? solver,
}) =>
    PolarAlignmentState(
      phase: PolarAlignPhase.measuring,
      currentPoint: point,
      step: step,
      activity: activity,
      activitySince: _t0,
      activityDurationSecs: duration,
      solver: solver,
    );

PolarAlignmentState _adjusting(
  PolarAlignActivity? activity, {
  int frame = 7,
  DateTime? lastSolved,
  double? duration,
  String status = '',
}) =>
    PolarAlignmentState(
      phase: PolarAlignPhase.adjusting,
      step: PolarAlignStep.adjust,
      statusMessage: status,
      activity: activity,
      activitySince: _t0,
      activityDurationSecs: duration,
      solver: 'ASTAP',
      iteration: frame,
      lastSolvedAt: lastSolved,
    );

void main() {
  test('each activity names itself with its timer', () {
    final at3 = _t0.add(const Duration(seconds: 3));
    final rows = <(PolarAlignmentState, String, String?)>[
      (
        _measuring(PolarAlignStep.capture, PolarAlignActivity.exposing,
            duration: 5),
        'Exposing point 2 of 3',
        '3 s of 5 s',
      ),
      (
        _measuring(PolarAlignStep.capture, PolarAlignActivity.downloading),
        'Downloading point 2 of 3',
        '3 s',
      ),
      (
        _measuring(PolarAlignStep.solve, PolarAlignActivity.solving,
            solver: 'ASTAP'),
        'Solving point 2 of 3 with ASTAP',
        '3 s',
      ),
      (
        _measuring(PolarAlignStep.slewToPole, PolarAlignActivity.slewing,
            point: 0),
        'Slewing to the pole region',
        '3 s',
      ),
      (
        _measuring(PolarAlignStep.rotate, PolarAlignActivity.slewing),
        'Slewing to point 3 of 3',
        '3 s',
      ),
      (
        _measuring(
            PolarAlignStep.rotateByHand, PolarAlignActivity.rotatingByHand,
            duration: 15),
        'Turn the mount to point 3 of 3',
        '12 s left',
      ),
      (
        _adjusting(PolarAlignActivity.exposing, duration: 5),
        'Exposing frame 7',
        '3 s of 5 s',
      ),
      (
        _adjusting(PolarAlignActivity.solving),
        'Solving frame 7 with ASTAP',
        '3 s',
      ),
    ];
    for (final (state, label, timer) in rows) {
      final view = polarRunActivityView(state, at3);
      expect(view.label, label);
      expect(view.timer, timer, reason: label);
      expect(view.failed, isFalse, reason: label);
    }
  });

  test('an exposure that overruns stops counting at its length', () {
    final view = polarRunActivityView(
      _measuring(PolarAlignStep.capture, PolarAlignActivity.exposing,
          duration: 5),
      _t0.add(const Duration(seconds: 9)),
    );
    expect(view.timer, '5 s of 5 s');
  });

  test('the adjustment frame carries the age of the last solve', () {
    final now = _t0.add(const Duration(seconds: 75));
    expect(
      polarRunActivityView(
        _adjusting(PolarAlignActivity.downloading,
            lastSolved: _t0.subtract(const Duration(seconds: 5))),
        now,
      ).detail,
      'Frame 7 · last solve 1 min 20 s ago',
    );
    expect(
      polarRunActivityView(_adjusting(PolarAlignActivity.exposing), now).detail,
      'Frame 7 · no frame solved yet',
    );
  });

  test('a frame that did not solve says so, with the pause', () {
    const words = 'Frame 7 did not solve: No solution. Next frame in 2 s '
        '(retry 1/5)';
    final view = polarRunActivityView(
      _adjusting(PolarAlignActivity.retrying, duration: 2, status: words),
      _t0.add(const Duration(seconds: 1)),
    );
    expect(view.label, words);
    expect(view.timer, isNull, reason: 'the words already name the pause');
    expect(view.failed, isTrue);
    expect(
      polarRunSummary(
        _adjusting(PolarAlignActivity.retrying, status: words).copyWith(
          currentError: PolarAlignmentError(
            azimuthError: 30,
            altitudeError: 40,
            totalError: 50,
            currentRa: 0,
            currentDec: 89,
            targetRa: 0,
            targetDec: 90,
            timestamp: _t0,
          ),
        ),
      ),
      words,
      reason: 'outside the screen a failing frame is not hidden by the error',
    );
  });

  test('a stop in progress says so and counts from the click', () {
    final view = polarRunActivityView(
      _measuring(PolarAlignStep.capture, PolarAlignActivity.exposing,
              duration: 5)
          .copyWith(
        step: null,
        activity: null,
        activityDurationSecs: null,
        statusMessage: 'Stopping polar alignment…',
      ),
      _t0.add(const Duration(seconds: 4)),
    );
    expect(view.label, 'Stopping polar alignment…');
    expect(view.timer, '4 s');
    expect(view.failed, isFalse);
  });

  testWidgets('the line keeps counting between status events', (tester) async {
    final since = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: PolarRunActivityLine(
            state: _adjusting(PolarAlignActivity.downloading).copyWith(
              activitySince: since,
              lastSolvedAt: since,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Downloading frame 7'), findsOneWidget);
    final before =
        tester.widget<Text>(find.byKey(const Key('polar-activity-timer'))).data;

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.pump(const Duration(seconds: 1));

    final after =
        tester.widget<Text>(find.byKey(const Key('polar-activity-timer'))).data;
    expect(before, '0 s');
    expect(after, isNot(before), reason: 'the timer ticks on its own');
    expect(find.textContaining('Frame 7 · last solve'), findsOneWidget);
  });

  testWidgets('a failed frame shows the warning sign, not the spinner',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: PolarRunActivityLine(
            state: _adjusting(
              PolarAlignActivity.retrying,
              duration: 2,
              status: 'Frame 7 did not solve: No solution.',
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(SkotiqIcons.warning), findsOneWidget);
    expect(find.byType(SkotiqSpinner), findsNothing);
    expect(find.text('Frame 7 did not solve: No solution.'), findsOneWidget);
  });

  testWidgets('a hand rotation offers to go on once the mount is turned',
      (tester) async {
    var said = 0;
    Future<void> pump(PolarAlignActivity activity) => tester.pumpWidget(
          MaterialApp(
            theme: SkotiqTheme.dark,
            home: Scaffold(
              body: PolarRunActivityLine(
                state: _measuring(PolarAlignStep.rotateByHand, activity,
                    duration: 15),
                onRotationDone: () => said++,
              ),
            ),
          ),
        );

    await pump(PolarAlignActivity.rotatingByHand);
    await tester.tap(find.byKey(const Key('polar-rotation-done')));
    expect(said, 1);

    await pump(PolarAlignActivity.exposing);
    expect(find.byKey(const Key('polar-rotation-done')), findsNothing);
  });

  testWidgets('the rotation prompt fits a phone-width run strip',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: PolarRunActivityLine(
            state: _measuring(
              PolarAlignStep.rotateByHand,
              PolarAlignActivity.rotatingByHand,
              duration: 15,
            ),
            onRotationDone: () {},
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('polar-rotation-done')), findsOneWidget);
  });
}
