// Covers scheduler controls and queue behavior in the Planner tab.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mocktail/mocktail.dart';

import 'package:skotiq_app/screens/planner/targets/plan_targets_tab.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/database.dart' as ndb;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../scheduler_test_doubles.dart';
import '../../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import '../../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {
  _MockNetworkBackend() {
    // Keep remote identity deterministic for the queue's project scope.
    when(() => scheme).thenReturn('https');
    when(() => serverHost).thenReturn('host.local');
    when(() => serverPort).thenReturn(8080);
    when(() => pinnedFingerprint).thenReturn(null);
  }
}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

class _SwappableBackendNotifier extends BackendNotifier {
  _SwappableBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }

  void switchTo(SkotiqBackend backend) => state = backend;
}

Map<String, dynamic> _remoteSchedulerState({
  SchedulerState state = SchedulerState.idle,
  bool hasCandidates = true,
  SchedulerStartReadiness? readiness = const SchedulerStartReadiness(
    issues: [],
    available: true,
    solverRequired: true,
  ),
}) {
  return {
    'status': {'state': state.name},
    'decision': {
      'score': 0,
      'reasoning': <String>[],
      'scoredCandidates': hasCandidates
          ? <Object?>[
              {
                'targetId': 1,
                'targetName': 'M42',
                'totalScore': 1.0,
                'factors': <Object?>[],
                'hardConstraintFailed': false,
                'rejectionReasons': <Object?>[],
              },
            ]
          : <Object?>[],
      'rejected': <Object?>[],
      'evaluatedAt': DateTime.utc(2026, 7, 13).toIso8601String(),
      'isSwitch': false,
    },
    'config': SchedulerConfig.defaults.toStorageJson(),
    if (readiness != null) 'readiness': readiness.toStorageJson(),
  };
}

List<Override> _commonOverrides({
  IntegrationGoalService? goalService,
  TargetConstraintService? constraintService,
  bool overrideReadiness = true,
}) {
  return [
    if (overrideReadiness)
      schedulerEngineReadyProvider.overrideWith(
        (ref) => ref.read(schedulerEngineProvider),
      ),
    if (overrideReadiness)
      schedulerStartReadinessProvider.overrideWithValue(
        const SchedulerStartReadiness(
          issues: [],
          available: true,
          solverRequired: true,
        ),
      ),
    schedulerAutoReevalProvider.overrideWith((ref) {}),
    // The list has its own tests; these drive the autopilot bar.
    planTargetsProvider.overrideWith((ref) => const AsyncValue.data([])),
    projectListProvider.overrideWith((ref) => Stream.value(const [])),
    unusedTargetsCountProvider.overrideWith((ref) async => 0),
    schedulerPreviewDecisionProvider.overrideWith(
      (ref) => Completer<SchedulerDecision>().future,
    ),
    allDbTargetsProvider.overrideWith(
      (ref) => const Stream<List<ndb.DbTarget>>.empty(),
    ),
    integrationGoalsStreamProvider.overrideWith(
      (ref) => const Stream<List<IntegrationGoal>>.empty(),
    ),
    targetConstraintsStreamProvider.overrideWith(
      (ref) => const Stream<List<TargetConstraint>>.empty(),
    ),
    integrationGoalProgressProvider.overrideWith(
      (ref, _) async => <IntegrationGoalProgress>[],
    ),
    if (goalService != null)
      integrationGoalServiceProvider.overrideWithValue(goalService),
    if (constraintService != null)
      targetConstraintServiceProvider.overrideWithValue(constraintService),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('local scheduler authority failure is visible and retryable',
      (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(overrideReadiness: false),
          schedulerEngineReadyProvider.overrideWith((ref) async {
            attempts++;
            throw StateError('settings store unavailable');
          }),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.textContaining('Could not read the autopilot'),
      findsOneWidget,
    );
    expect(find.textContaining('settings store unavailable'), findsOneWidget);
    expect(attempts, 1);

    await tester.tap(find.widgetWithText(SkotiqButton, 'Retry'));
    await tester.pump();
    await tester.pump();
    expect(attempts, 2);
  });

  testWidgets(
      'remote Run button starts the host without constructing an engine',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = _MockNetworkBackend();
    when(backend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(),
    );
    when(
      () => backend.host.planning
          .controlScheduler('start', confirmWarnings: false),
    ).thenAnswer(
      (_) async => _remoteSchedulerState(state: SchedulerState.running),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          schedulerEngineProvider.overrideWith(
            (ref) => throw StateError('remote client created an engine'),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.widgetWithText(SkotiqButton, 'Run unattended'),
    );
    await tester.pumpAndSettle();

    verify(
      () => backend.host.planning
          .controlScheduler('start', confirmWarnings: false),
    ).called(1);
  });

  testWidgets('remote readiness blocker disables Run and never calls host',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = _MockNetworkBackend();
    when(backend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(
        readiness: const SchedulerStartReadiness(
          issues: [
            SchedulerReadinessIssue(
              id: SchedulerReadinessIssueId.camera,
              severity: SchedulerReadinessSeverity.blocker,
              title: 'Camera',
              detail: 'Camera is not connected.',
            ),
          ],
          available: true,
          solverRequired: true,
        ),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          schedulerEngineProvider.overrideWith(
            (ref) => throw StateError('remote client created an engine'),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Run unattended'),
    );
    expect(button.onPressed, isNull);
    expect(find.textContaining('Camera'), findsOneWidget);
    verifyNever(
      () => backend.host.planning.controlScheduler(
        'start',
        confirmWarnings: any(named: 'confirmWarnings'),
      ),
    );
  });

  testWidgets('remote warnings require cancel or explicit confirmation',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = _MockNetworkBackend();
    const warning = SchedulerReadinessIssue(
      id: SchedulerReadinessIssueId.weather,
      severity: SchedulerReadinessSeverity.warning,
      title: 'Weather monitoring',
      detail: 'Weather monitoring is disabled.',
    );
    when(backend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(
        readiness: const SchedulerStartReadiness(
          issues: [warning],
          available: true,
          solverRequired: true,
        ),
      ),
    );
    when(() => backend.host.planning
        .controlScheduler('start', confirmWarnings: true)).thenAnswer(
      (_) async => _remoteSchedulerState(state: SchedulerState.running),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          schedulerEngineProvider.overrideWith(
            (ref) => throw StateError('remote client created an engine'),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final runButton = find.widgetWithText(SkotiqButton, 'Run unattended');

    await tester.tap(runButton);
    await tester.pumpAndSettle();
    expect(find.text('Start with these not ready?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    verifyNever(
      () => backend.host.planning
          .controlScheduler('start', confirmWarnings: true),
    );

    await tester.tap(runButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start anyway'));
    await tester.pumpAndSettle();
    verify(
      () => backend.host.planning
          .controlScheduler('start', confirmWarnings: true),
    ).called(1);
  });

  testWidgets('remote snapshot without readiness fails closed', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = _MockNetworkBackend();
    when(backend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(readiness: null),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          schedulerEngineProvider.overrideWith(
            (ref) => throw StateError('remote client created an engine'),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Run unattended'),
    );
    expect(button.onPressed, isNull);
    expect(find.textContaining('Host readiness unavailable'), findsOneWidget);
    verifyNever(
      () => backend.host.planning.controlScheduler(
        'start',
        confirmWarnings: any(named: 'confirmWarnings'),
      ),
    );
  });

  testWidgets('empty scheduler explains why unattended start is disabled',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = _MockNetworkBackend();
    when(backend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(hasCandidates: false),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          schedulerEngineProvider.overrideWith(
            (ref) => throw StateError('remote client created an engine'),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = tester.widget<SkotiqButton>(
      find.widgetWithText(SkotiqButton, 'Run unattended'),
    );
    expect(button.onPressed, isNull);
    expect(
      find.textContaining('Add a target'),
      findsOneWidget,
    );
    verifyNever(
      () => backend.host.planning.controlScheduler(
        'start',
        confirmWarnings: any(named: 'confirmWarnings'),
      ),
    );
  });

  testWidgets('the autopilot title gets the free width before the icons',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 700);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = _MockNetworkBackend();
    when(backend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(hasCandidates: false),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // A narrow card: the title fits only if nothing beside it takes width
    // it could use. If it is cut, the chip must sit against the icons.
    final title = tester.renderObject<RenderParagraph>(find.text('Autopilot'));
    if (title.didExceedMaxLines) {
      final chipRight = tester
          .getTopRight(find.byKey(const ValueKey('autopilot-state-chip')))
          .dx;
      final iconsLeft =
          tester.getTopLeft(find.byKey(const ValueKey('autopilot-rescore'))).dx;
      expect(iconsLeft - chipRight, lessThan(1));
    }
  });

  testWidgets(
      'switching hosts retires an in-flight scheduler command immediately',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final oldBackend = _MockNetworkBackend();
    final newBackend = _MockNetworkBackend();
    final oldCommand = Completer<Map<String, dynamic>>();
    when(oldBackend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(),
    );
    when(newBackend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(),
    );
    when(
      () => oldBackend.host.planning
          .controlScheduler('start', confirmWarnings: false),
    ).thenAnswer(
      (_) => oldCommand.future,
    );
    when(
      () => newBackend.host.planning
          .controlScheduler('start', confirmWarnings: false),
    ).thenAnswer(
      (_) async => _remoteSchedulerState(state: SchedulerState.running),
    );
    late _SwappableBackendNotifier notifier;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith((ref) {
            notifier = _SwappableBackendNotifier(ref, oldBackend);
            return notifier;
          }),
          schedulerEngineProvider.overrideWith(
            (ref) => throw StateError('remote client created an engine'),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final runButton = find.widgetWithText(SkotiqButton, 'Run unattended');
    await tester.tap(runButton);
    await tester.pump();
    verify(
      () => oldBackend.host.planning
          .controlScheduler('start', confirmWarnings: false),
    ).called(1);

    notifier.switchTo(newBackend);
    await tester.pumpAndSettle();

    // A pending request from the previous host must not leave the replacement
    // host busy.
    await tester.tap(runButton);
    await tester.pumpAndSettle();
    verify(
      () => newBackend.host.planning
          .controlScheduler('start', confirmWarnings: false),
    ).called(1);

    oldCommand.completeError(StateError('old host went away'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.textContaining('old host went away'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (name, horizon, key) in [
    (
      'no horizon: the minimum is in force',
      null,
      'scheduler.minAltitudeInForce'
    ),
    (
      'a horizon set: the minimum is not in force',
      '{"E":40}',
      'scheduler.minAltitudeNotInForce',
    ),
  ]) {
    testWidgets('the minimum altitude says which rule is in force: $name', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final backend = _MockNetworkBackend();
      when(backend.host.planning.getSchedulerState).thenAnswer(
        (_) async => _remoteSchedulerState(),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            inMemoryDatabaseOverride(),
            ..._commonOverrides(),
            backendProvider.overrideWith(
              (ref) => _FixedBackendNotifier(ref, backend),
            ),
            schedulerEngineProvider.overrideWith(
              (ref) => throw StateError('remote client created an engine'),
            ),
            allIntegrationGoalsProvider.overrideWith(
              (ref) async => <IntegrationGoal>[],
            ),
            if (horizon != null)
              horizonProfileProvider.overrideWithValue(
                SiteHorizonProfile.fromJson(horizon),
              ),
          ],
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(body: PlanTargetsTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('autopilot-settings')));
      await tester.pumpAndSettle();

      expect(find.byKey(Key(key)), findsOneWidget);
      expect(
        find.byKey(
          Key(
            key == 'scheduler.minAltitudeInForce'
                ? 'scheduler.minAltitudeNotInForce'
                : 'scheduler.minAltitudeInForce',
          ),
        ),
        findsNothing,
      );
    });
  }

  testWidgets(
      'a config save the old host answers after a host switch changes nothing '
      'on the new host', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final oldBackend = _MockNetworkBackend();
    final newBackend = _MockNetworkBackend();
    final oldSave = Completer<Map<String, dynamic>>();
    when(oldBackend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(),
    );
    when(newBackend.host.planning.getSchedulerState).thenAnswer(
      (_) async => _remoteSchedulerState(),
    );
    when(() => oldBackend.host.planning.updateSchedulerConfig(any()))
        .thenAnswer(
      (_) => oldSave.future,
    );
    late _SwappableBackendNotifier notifier;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          backendProvider.overrideWith((ref) {
            notifier = _SwappableBackendNotifier(ref, oldBackend);
            return notifier;
          }),
          schedulerEngineProvider.overrideWith(
            (ref) => throw StateError('remote client created an engine'),
          ),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('autopilot-settings')));
    await tester.pumpAndSettle();

    final defaultAltitude = SchedulerConfig.defaults.weights.altitude;
    double altitudeSlider() =>
        tester.widget<SkotiqSlider>(find.byType(SkotiqSlider).first).value;
    expect(altitudeSlider(), defaultAltitude);

    tester
        .widget<SkotiqSlider>(find.byType(SkotiqSlider).first)
        .onChanged!(2.5);
    await tester.pump();
    expect(altitudeSlider(), 2.5, reason: 'the edit shows while it saves');
    verify(() => oldBackend.host.planning.updateSchedulerConfig(any()))
        .called(1);

    notifier.switchTo(newBackend);
    await tester.pumpAndSettle();
    expect(altitudeSlider(), defaultAltitude,
        reason: 'the new host shows its own config');

    oldSave.completeError(StateError('old host went away'));
    await tester.pumpAndSettle();
    expect(altitudeSlider(), defaultAltitude);
    expect(find.textContaining('Could not save the autopilot settings'),
        findsNothing);
    verifyNever(() => newBackend.host.planning.updateSchedulerConfig(any()));
  });

  testWidgets(
      'the targets the autopilot weighed are listed under Why '
      'with each primary reason chip; expanding a row reveals the full '
      'per-factor breakdown', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final engine = buildTestSchedulerEngine();
    final decision = decisionWith(
      chosenId: 1,
      chosenName: 'NGC 7000',
      scored: [
        scoreFor(id: 1, name: 'NGC 7000', total: 2.4),
      ],
      rejected: [
        rejectionFor(
          id: 2,
          name: 'M31',
          score: 1.1,
          primaryReason: 'below horizon',
          hardConstraintFailures: const [
            'altitude 12.0° below site minimum 25.0°',
          ],
        ),
        rejectionFor(
          id: 3,
          name: 'M42',
          score: 1.6,
          primaryReason: 'lower score than chosen (66% of winner)',
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          inMemoryDatabaseOverride(),
          ..._commonOverrides(),
          schedulerEngineProvider.overrideWithValue(engine),
          schedulerStatusProvider.overrideWith((ref) {
            return FakeSchedulerStatusNotifier(const SchedulerStatus(
              state: SchedulerState.idle,
            ));
          }),
          currentSchedulerDecisionProvider.overrideWith((ref) {
            return FakeCurrentSchedulerDecisionNotifier(decision);
          }),
          allIntegrationGoalsProvider.overrideWith(
            (ref) async => <IntegrationGoal>[],
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: PlanTargetsTab()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    // The section header shows the count.

    // Expand the section.
    await tester.tap(find.byKey(const ValueKey('autopilot-why')));
    await tester.pumpAndSettle();

    // Both rejected rows render with their primary reason chips.
    expect(find.text('M31'), findsOneWidget);
    expect(find.text('M42'), findsOneWidget);
    expect(find.text('below horizon'), findsOneWidget);
    expect(
        find.text('lower score than chosen (66% of winner)'), findsOneWidget);

    // Tap the M31 row to expand its details. The expanded body shows the
    // hard-constraint failure list AND the per-factor score breakdown.
    await tester.tap(find.byKey(const ValueKey('why-target-2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('altitude 12.0'), findsOneWidget);
    // Factor lines render with their numeric values — the test fakes
    // produce altitude + meridian factors with known weights.
    expect(find.text('Altitude'), findsOneWidget);
    expect(find.text('Near meridian'), findsOneWidget);
  });
}
