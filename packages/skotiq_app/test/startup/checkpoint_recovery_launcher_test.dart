// The "Recover sequence?" prompt is a startup launcher: SkotiqApp mounts
// StartupPrompts in MaterialApp.router's builder, above the Navigator, and
// the prompt still opens on the app's window and restores without starting.
// The other launchers' checks read files, which a widget test's fake clock
// never completes, so the prompt is driven here by its own launcher.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/app.dart';
import 'package:skotiq_app/startup/checkpoint_recovery_launcher.dart';
import 'package:skotiq_app/router/app_router.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show kOpenPlanKey;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../harness/mock_backend.dart';
import '../harness/mock_database.dart';
import '../harness/pump_app_screen.dart' show TestBackendNotifier;

class _RecordingExecutor extends Fake implements SequenceExecutor {
  final calls = <String>[];

  @override
  Future<void> restoreFromCheckpoint() async => calls.add('restore');

  @override
  Future<void> start() async => calls.add('start');

  @override
  Future<void> discardCheckpoint() async => calls.add('discard');
}

void main() {
  testWidgets(
      'the launcher above the router offers the interrupted run, and '
      'Restore loads it without starting it', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = mockBackend();
    when(() => backend.getCheckpointInfo()).thenAnswer(
      (_) async => CheckpointInfo(
        sequenceName: 'NGC 891',
        timestamp: DateTime.now().toUtc(),
        completedExposures: 4,
        completedIntegrationSecs: 240,
        canResume: true,
        ageSeconds: 30,
      ),
    );
    when(() => backend.sequencerGetStatus()).thenAnswer(
      (_) async => const SequencerStatus(state: 'idle', progress: 0),
    );
    final database = mockDatabase();
    addTearDown(database.close);
    final executor = _RecordingExecutor();
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('Tonight')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendProvider.overrideWith(
            (ref) => TestBackendNotifier(ref, backend),
          ),
          databaseProvider.overrideWithValue(database),
          appVersionProvider.overrideWithValue(
            const AppVersionInfo(version: '0.0.0-test', buildNumber: 0),
          ),
          appRouterProvider.overrideWithValue(router),
          sequenceExecutorProvider.overrideWithValue(executor),
        ],
        child: MaterialApp.router(
          theme: SkotiqTheme.dark,
          routerConfig: router,
          builder: (context, child) =>
              CheckpointRecoveryLauncher(child: child!),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Recover sequence?'), findsOneWidget);
    expect(find.text('NGC 891'), findsOneWidget);

    await tester.tap(find.text('Restore'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Recover sequence?'), findsNothing);
    expect(executor.calls, ['restore']);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets(
      'with no run to recover, the plan open at the last close comes back '
      'and the launcher says it is not saved', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = mockBackend();
    when(() => backend.getCheckpointInfo()).thenAnswer((_) async => null);
    final database = mockDatabase();
    addTearDown(database.close);

    final lastLaunch = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(lastLaunch.dispose);
    // An edit the last launch never saved; an untouched new plan has none.
    lastLaunch.read(currentSequenceProvider.notifier)
      ..createSequence(name: 'M34 tonight')
      ..addNode(ExposureNode(durationSecs: 20, count: 40));
    await lastLaunch
        .read(settingsDaoProvider)
        .setSetting(kOpenPlanKey, openPlanJson(lastLaunch.read)!);

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('Tonight')),
        ),
      ],
    );
    addTearDown(router.dispose);
    final container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith(
          (ref) => TestBackendNotifier(ref, backend),
        ),
        databaseProvider.overrideWithValue(database),
        appRouterProvider.overrideWithValue(router),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: SkotiqTheme.dark,
          routerConfig: router,
          builder: (context, child) =>
              CheckpointRecoveryLauncher(child: child!),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Recover sequence?'), findsNothing);
    expect(container.read(currentSequenceProvider)?.name, 'M34 tonight');
    expect(find.textContaining('Restored "M34 tonight"'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('StartupPrompts runs the checkpoint launcher', (tester) async {
    final database = mockDatabase();
    addTearDown(database.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendProvider.overrideWith(
            (ref) => TestBackendNotifier(ref, mockBackend()),
          ),
          databaseProvider.overrideWithValue(database),
        ],
        child: const MaterialApp(
          home: StartupPrompts(child: SizedBox.shrink()),
        ),
      ),
    );
    expect(find.byType(CheckpointRecoveryLauncher), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });
}
