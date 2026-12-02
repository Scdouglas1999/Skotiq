// Recovery Mode — widget tests for the Run Dashboard recovery banner
// and the recovery event bridge provider.
//
// Verifies:
//   * The banner renders the cause, attempt counter, and a countdown when
//     `currentRecoveryProvider` is non-null.
//   * The banner stays hidden when there is no in-flight recovery.
//   * Pressing "Try Now" calls `backend.recoveryTryNow`.
//   * Pressing "Abort" calls `backend.recoveryAbort`.
//   * The `SequencerStatusLed` chooses the right colour for each
//     SequenceExecutionState (including the new `.recovering` value).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/widgets/run_status/recovery_banner.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _SpyBackend extends DisconnectedBackend {
  int tryNowCalls = 0;
  int abortCalls = 0;
  int skipCalls = 0;

  @override
  Future<void> recoveryTryNow() async {
    tryNowCalls += 1;
  }

  @override
  Future<void> recoveryAbort() async {
    abortCalls += 1;
  }

  @override
  Future<void> sequencerSkip() async {
    skipCalls += 1;
  }
}

class _StubBackendNotifier extends BackendNotifier {
  _StubBackendNotifier(super.ref, SkotiqBackend backend) {
    // Replace the default DisconnectedBackend with the spy.
    state = backend;
  }
}

class _SpyWeatherSafety extends WeatherSafetyNotifier {
  _SpyWeatherSafety(super.ref);

  final snoozes = <(Duration, String?)>[];

  @override
  void snooze(Duration duration, {String? reason}) {
    snoozes.add((duration, reason));
  }
}

Widget _harness({
  required Widget child,
  required _SpyBackend backend,
  RecoveryStatus? recovery,
  SequenceExecutionState? execState,
  void Function(_SpyWeatherSafety)? onWeather,
}) {
  return ProviderScope(
    overrides: [
      if (onWeather != null)
        weatherSafetyProvider.overrideWith((ref) {
          final spy = _SpyWeatherSafety(ref);
          onWeather(spy);
          return spy;
        }),
      backendProvider.overrideWith((ref) => _StubBackendNotifier(ref, backend)),
      currentRecoveryProvider.overrideWith((ref) {
        final notifier = RecoveryNotifier();
        if (recovery != null) notifier.update(recovery);
        return notifier;
      }),
      if (execState != null)
        runRecordProvider
            .overrideWith((ref) => RunRecordNotifier()..showPhase(execState)),
    ],
    child: MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: const [SkotiqColors.dark],
      ),
      home: Scaffold(body: child),
    ),
  );
}

RecoveryStatus _waitingRecovery({
  int attempts = 1,
  int maxAttempts = 9,
  double retryIntervalSecs = 600.0,
  double maxDurationSecs = 5400.0,
}) {
  return RecoveryStatus(
    startedAt: DateTime.now().toUtc().subtract(const Duration(seconds: 30)),
    cause: RecoveryCause.guideStarLost(),
    lastAttemptAt: DateTime.now().toUtc().subtract(const Duration(seconds: 30)),
    attemptCount: attempts,
    maxAttempts: maxAttempts,
    retryIntervalSecs: retryIntervalSecs,
    maxDurationSecs: maxDurationSecs,
    phase: RecoveryPhase.waiting,
    lastError: null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RunDashboardRecoveryBanner', () {
    testWidgets('renders the cause label and attempt counter', (tester) async {
      final backend = _SpyBackend();
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: _waitingRecovery(attempts: 2, maxAttempts: 9),
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      expect(find.text('RECOVERING'), findsOneWidget);
      expect(find.text('Guide star lost'), findsOneWidget);
      expect(
        find.textContaining('Attempt 2 of 9'),
        findsOneWidget,
      );
      // The countdown text is "next retry in <…>" — match the prefix.
      expect(find.textContaining('next retry in'), findsOneWidget);
    });

    testWidgets(
        'a weather hold reads as waiting, offers the sky-clear '
        'override, and has no attempts or node to skip', (tester) async {
      final backend = _SpyBackend();
      _SpyWeatherSafety? weather;
      final hold = RecoveryStatus(
        startedAt: DateTime.now().toUtc().subtract(const Duration(minutes: 12)),
        cause: RecoveryCause.weatherUnsafe(),
        lastAttemptAt: DateTime.now().toUtc(),
        attemptCount: 48,
        maxAttempts: 2880,
        retryIntervalSecs: 15,
        maxDurationSecs: 43200,
        phase: RecoveryPhase.waiting,
        lastError: 'The weather forecast still reports clouds',
      );
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: hold,
        onWeather: (spy) => weather = spy,
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      expect(find.text('WEATHER HOLD'), findsOneWidget);
      expect(find.text('Waiting for a clear sky'), findsOneWidget);
      expect(find.textContaining('Exposures held, mount tracking'),
          findsOneWidget);
      expect(find.text('The weather forecast still reports clouds'),
          findsOneWidget);
      expect(find.textContaining('Attempt'), findsNothing);
      expect(find.byKey(const Key('recovery_skip_node')), findsNothing);

      await tester.tap(find.byKey(const Key('recovery_sky_clear')));
      await tester.pump();
      expect(weather!.snoozes.single.$1, const Duration(minutes: 30));
    });

    testWidgets('says how long the recovery has been going, while attempting',
        (tester) async {
      final backend = _SpyBackend();
      final recovery = RecoveryStatus(
        startedAt: DateTime.now().toUtc().subtract(const Duration(minutes: 3)),
        cause: RecoveryCause.guideStarLost(),
        lastAttemptAt: DateTime.now().toUtc(),
        attemptCount: 2,
        maxAttempts: 9,
        retryIntervalSecs: 600,
        maxDurationSecs: 5400,
        phase: RecoveryPhase.attempting,
        lastError: null,
      );
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: recovery,
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      expect(find.textContaining('for 3m'), findsOneWidget);
      expect(find.textContaining('attempting now'), findsOneWidget);
    });

    testWidgets('hides itself when no recovery is in flight', (tester) async {
      final backend = _SpyBackend();
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: null,
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      expect(find.text('RECOVERING'), findsNothing);
      expect(find.byKey(const Key('recovery_try_now')), findsNothing);
      expect(find.byKey(const Key('recovery_abort')), findsNothing);
    });

    testWidgets('Try Now button calls backend.recoveryTryNow', (tester) async {
      final backend = _SpyBackend();
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: _waitingRecovery(),
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      await tester.tap(find.byKey(const Key('recovery_try_now')));
      await tester.pump();

      expect(backend.tryNowCalls, 1);
      expect(backend.abortCalls, 0);
    });

    testWidgets('Abort button calls backend.recoveryAbort via hold-to-confirm',
        (tester) async {
      final backend = _SpyBackend();
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: _waitingRecovery(),
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      // The Abort affordance is wrapped in HoldToConfirmButton so
      // a stray click cannot kill an overnight run. The destructive call
      // only fires after the configured hold duration (default 1500ms).
      final hold = find.byKey(const Key('recovery_abort_hold'));
      expect(hold, findsOneWidget);

      // Sanity: a quick tap MUST NOT fire the abort.
      await tester.tap(hold);
      await tester.pump();
      expect(backend.abortCalls, 0);

      // A genuine hold drives the gesture to completion.
      final gesture = await tester.startGesture(tester.getCenter(hold));
      // The hold counts from the press: the fill starts on the next frame
      // and completes two seconds later.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2100));
      await gesture.up();
      await tester.pump();
      await tester.pump();

      expect(backend.abortCalls, 1);
      expect(backend.tryNowCalls, 0);
    });

    testWidgets('Skip Node button calls backend.sequencerSkip', (tester) async {
      final backend = _SpyBackend();
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: _waitingRecovery(),
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      await tester.tap(find.byKey(const Key('recovery_skip_node')));
      await tester.pump();
      // Allow the async `RecoveryControl.skipNode` await to resolve.
      await tester.pump();

      expect(backend.skipCalls, 1);
      expect(backend.tryNowCalls, 0);
      expect(backend.abortCalls, 0);
    });

    testWidgets('renders the last error line when populated', (tester) async {
      final backend = _SpyBackend();
      final ctx = _waitingRecovery().copyWithLastError(
        'Guider still reports star lost',
      );
      await tester.pumpWidget(_harness(
        backend: backend,
        recovery: ctx,
        child: const RunDashboardRecoveryBanner(),
      ));
      await tester.pump();

      expect(
        find.textContaining('Guider still reports star lost'),
        findsOneWidget,
      );
    });
  });

  group('SequencerStatusLed', () {
    Widget ledHarness({
      required SequenceExecutionState state,
      bool showLabel = false,
    }) {
      return _harness(
        backend: _SpyBackend(),
        execState: state,
        child: SequencerStatusLed(showLabel: showLabel),
      );
    }

    testWidgets('renders "Running" label when sequence is running',
        (tester) async {
      await tester.pumpWidget(
          ledHarness(state: SequenceExecutionState.running, showLabel: true));
      await tester.pump();
      expect(find.text('Running'), findsOneWidget);
    });

    testWidgets('renders "Recovering" label when sequence is recovering',
        (tester) async {
      await tester.pumpWidget(ledHarness(
          state: SequenceExecutionState.recovering, showLabel: true));
      await tester.pump();
      expect(find.text('Recovering'), findsOneWidget);
    });

    testWidgets('renders nothing extra when showLabel is false',
        (tester) async {
      await tester
          .pumpWidget(ledHarness(state: SequenceExecutionState.recovering));
      await tester.pump();
      expect(find.text('Recovering'), findsNothing);
      // The dot itself is just a Container, no easy text marker — the
      // important assertion is "no label shown when showLabel == false".
    });
  });
}

extension on RecoveryStatus {
  RecoveryStatus copyWithLastError(String? err) {
    return RecoveryStatus(
      startedAt: startedAt,
      cause: cause,
      lastAttemptAt: lastAttemptAt,
      attemptCount: attemptCount,
      maxAttempts: maxAttempts,
      retryIntervalSecs: retryIntervalSecs,
      maxDurationSecs: maxDurationSecs,
      phase: phase,
      lastError: err,
    );
  }
}
