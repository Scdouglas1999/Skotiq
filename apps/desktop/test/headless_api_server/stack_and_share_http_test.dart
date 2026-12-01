// Stack & Share from a linked client, over a real socket: the host selects
// and stacks one of its sessions as a job, the client follows the job's
// progress and then reads the result the host saved.

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart' show LoggingService;
import 'package:skotiq_desktop/headless_api_server.dart';
import 'package:skotiq_remote_protocol/skotiq_remote_protocol.dart'
    show skotiqRelease;

import '../headless_api/handler_test_helpers.dart';

const _counts = StackSelectionCounts(
  targetName: 'M 31',
  perFilterCounts: {'L': 20, 'Ha': 4},
  totalIntegrationSecs: 2880,
  selectedCount: 24,
  excludedCount: 2,
);

/// The host's own Stack & Share: session 9 has no lights, session 8 rejects
/// every follower, any other stacks once [release] completes.
class _HostRunner implements StackAndShareRunner {
  _HostRunner(this.results);

  final StackedResultsDao results;
  final release = Completer<void>();
  final configs = <StackAndShareConfig>[];

  @override
  Future<StackSelectionCounts> selection({
    required int sessionId,
    required StackAndShareConfig config,
  }) async {
    configs.add(config);
    if (sessionId == 9) {
      throw const NoLightsToStackException(
        scope: 'session 9',
        framesExamined: 6,
        lightsExcluded: 6,
      );
    }
    return _counts;
  }

  @override
  Future<StackAndShareRun> run({
    required int sessionId,
    required StackAndShareConfig config,
    void Function(StackAndShareProgress progress)? onProgress,
    StackAndShareCancel? cancel,
  }) async {
    configs.add(config);
    onProgress?.call(
      const StackAndShareProgress(
        phase: StackAndSharePhase.stacking,
        framesTotal: 24,
        framesProcessed: 3,
        framesRejected: 1,
        currentFile: '/host/data/M31/Light_L_003.fits',
      ),
    );
    if (sessionId == 8) {
      throw const StackAndShareAllFramesRejectedException(
        framesRejected: 23,
        framesTotal: 24,
        dominantReason: 'too few stars',
      );
    }
    await Future.any([
      release.future,
      if (cancel != null) cancel.whenRequested,
    ]);
    if (cancel?.isRequested == true) {
      throw const StackAndShareCanceledException();
    }
    onProgress?.call(
      const StackAndShareProgress(
        phase: StackAndSharePhase.complete,
        framesTotal: 24,
        framesProcessed: 24,
        framesRejected: 1,
      ),
    );
    final saved = StackAndShareResult(
      sessionId: sessionId,
      targetName: 'M 31',
      width: 6,
      height: 4,
      framesStacked: 23,
      framesAttempted: 24,
      integrationSecs: 2760,
      avgAlignmentResidual: 0.3,
      isColor: true,
      channels: 3,
      createdAt: DateTime.utc(2026, 12, 1, 3),
    );
    final id = await results.insertResult(saved);
    return StackAndShareRun(result: saved.copyWith(id: id));
  }
}

void main() {
  late Directory temp;
  late ProviderContainer host;
  late HeadlessApiServer server;
  late NetworkBackend client;
  late _HostRunner hostRunner;
  late LinkedStackAndShareRunner runner;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('stack_and_share_http_');
    host = createHeadlessTestContainer(
      overrides: [
        stackShareExportServiceProvider.overrideWith(
          (ref) => StackShareExportService(
            logger: () => ref.read(loggingServiceProvider),
            resultsDao: () => ref.read(stackedResultsDaoProvider),
            activeProfile: () => null,
            applicationSupportDirectoryProvider: () async => temp,
          ),
        ),
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: skotiqRelease, buildNumber: 1),
        ),
        stackAndShareRunnerProvider.overrideWith((ref) {
          return hostRunner = _HostRunner(ref.watch(stackedResultsDaoProvider));
        }),
      ],
    );
    host.read(stackAndShareRunnerProvider);
    server = HeadlessApiServer(
      port: 0,
      container: host,
      bindLocalOnly: true,
      authToken: 'admin-token',
    );
    await server.start();
    client = NetworkBackend(
      serverHost: '127.0.0.1',
      serverPort: server.actualPort,
      scheme: 'http',
      authToken: 'admin-token',
      autoConnectWebSocket: false,
    );
    runner = LinkedStackAndShareRunner(
      host: client.remoteHost!.stackAndShare,
      results: client.remoteHost!.liveStack,
      logger: LoggingService(),
      pollInterval: const Duration(milliseconds: 20),
    );
  });

  tearDown(() async {
    client.dispose();
    await server.stop();
    host.dispose();
    temp.deleteSync(recursive: true);
  });

  test('the client is shown what the host would stack', () async {
    final counts = await runner.selection(
      sessionId: 4,
      config: const StackAndShareConfig(
        minQualityScore: 2.5,
        applyCalibration: false,
        sensorMode: SensorMode.osc,
        bayerPatternOverride: 'RGGB',
      ),
    );

    expect(counts.targetName, 'M 31');
    expect(counts.perFilterCounts, {'L': 20, 'Ha': 4});
    expect(counts.totalIntegrationSecs, 2880);
    expect(counts.selectedCount, 24);
    expect(counts.excludedCount, 2);
    final asked = hostRunner.configs.single;
    expect(asked.minQualityScore, 2.5);
    expect(asked.applyCalibration, isFalse);
    expect(asked.sensorMode, SensorMode.osc);
    expect(asked.bayerPatternOverride, 'RGGB');
  });

  test('a session with nothing to stack reads as one on the client', () async {
    await expectLater(
      runner.selection(sessionId: 9, config: StackAndShareConfig.defaults),
      throwsA(
        isA<NoLightsToStackException>()
            .having((e) => e.scope, 'scope', 'session 9')
            .having((e) => e.framesExamined, 'framesExamined', 6)
            .having((e) => e.lightsExcluded, 'lightsExcluded', 6),
      ),
    );
  });

  test(
    'the host stacks; the client follows its progress and gets its result',
    () async {
      final seen = <StackAndShareProgress>[];
      final running = runner.run(
        sessionId: 4,
        config: StackAndShareConfig.defaults,
        onProgress: (progress) {
          seen.add(progress);
          if (progress.phase == StackAndSharePhase.stacking &&
              !hostRunner.release.isCompleted) {
            hostRunner.release.complete();
          }
        },
      );

      final run = await running;

      final stacking = seen.firstWhere(
        (p) => p.phase == StackAndSharePhase.stacking,
      );
      expect(stacking.framesTotal, 24);
      expect(stacking.framesProcessed, 3);
      expect(stacking.framesRejected, 1);
      expect(stacking.currentFile, 'Light_L_003.fits');
      expect(seen.last.phase, StackAndSharePhase.complete);

      final saved =
          (await host.read(stackedResultsDaoProvider).getRecentResults())
              .single;
      expect(run.result.id, saved.id);
      expect(run.result.targetName, 'M 31');
      expect(run.result.channels, 3);
      expect(run.raw, isNull);
    },
  );

  test('the client cancels the run the host is stacking', () async {
    final cancel = StackAndShareCancel();
    final running = runner.run(
      sessionId: 4,
      config: StackAndShareConfig.defaults,
      onProgress: (progress) {
        if (progress.phase == StackAndSharePhase.stacking) cancel.request();
      },
      cancel: cancel,
    );

    await expectLater(running, throwsA(isA<StackAndShareCanceledException>()));
    expect(
      server.jobManager
          .list(operation: JobOperation.stackAndShare.wire)
          .single
          .state,
      JobState.cancelled,
    );
    expect(
      await host.read(stackedResultsDaoProvider).getRecentResults(),
      isEmpty,
    );
  });

  test('a failure keeps its kind across the link', () async {
    Object? failure;
    try {
      await runner.run(sessionId: 8, config: StackAndShareConfig.defaults);
    } catch (error) {
      failure = error;
    }

    expect(
      stackAndShareFailureKindOf(failure!),
      StackAndShareFailureKind.allFramesRejected,
    );
    expect(failure.toString(), contains('Every one of the 23 follower frames'));
  });
}
