// The daemon's disk watch reacts to a full disk the way a run does (pause and
// park), for a run the executor watches itself and for one loaded over the
// API, which it does not.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_desktop/headless/headless_disk_watchdog_bootstrap.dart';

class _MockSequencer extends Mock implements SequencerBackend {}

class _Settings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(imageOutputPath: '/frames');
}

class _NearlyFullDisk implements DiskSpaceService {
  @override
  Future<DiskSpaceInfo> query(String path) async => DiskSpaceInfo(
    path: path,
    totalBytes: 500 << 30,
    freeBytes: 1 << 30,
    sampledAt: DateTime(2026, 11, 30),
  );
}

void main() {
  late _MockSequencer sequencer;
  late List<String> reactions;
  late ProviderContainer container;

  setUp(() {
    sequencer = _MockSequencer();
    when(
      () => sequencer.sequencerStop(origin: any(named: 'origin')),
    ).thenAnswer((_) async {});
    reactions = [];
    container = ProviderContainer(
      overrides: [
        appSettingsProvider.overrideWith(_Settings.new),
        diskSpaceServiceProvider.overrideWithValue(_NearlyFullDisk()),
        sequencerBackendProvider.overrideWithValue(sequencer),
        diskSpaceRunReactionProvider.overrideWithValue(
          DiskSpaceRunReaction(
            safeTheRig: (reason) async => reactions.add(reason),
            notifyDiskLow: (_) {},
            logger: LoggingService.new,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  Future<void> fillTheDisk() async {
    final stop = await startDiskSpaceWatchdog(
      container: container,
      guard: container.read(diskSpaceGuardProvider),
      logger: LoggingService(),
    );
    addTearDown(() => stop?.call());
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  test('a loaded run is paused and parked, not stopped', () async {
    container
        .read(runRecordProvider.notifier)
        .setLifecycle(SequenceExecutionState.running);

    await fillTheDisk();

    expect(reactions, hasLength(1));
    verifyNever(() => sequencer.sequencerStop(origin: any(named: 'origin')));
  });

  test(
    'a run that watches the disk itself gets one reaction, its own',
    () async {
      container
          .read(runRecordProvider.notifier)
          .setLifecycle(SequenceExecutionState.running);
      final guard = container.read(diskSpaceGuardProvider);
      final runEvents = <DiskSpaceWatchdogEvent>[];
      final run = guard.watch(
        capturePath: '/frames',
        forRun: true,
        onEvent: runEvents.add,
      );
      addTearDown(run.release);

      await fillTheDisk();

      expect(runEvents, isNotEmpty);
      expect(reactions, isEmpty);
      verifyNever(() => sequencer.sequencerStop(origin: any(named: 'origin')));
    },
  );

  test('with no run the daemon only logs a full disk', () async {
    await fillTheDisk();

    expect(reactions, isEmpty);
    verifyNever(() => sequencer.sequencerStop(origin: any(named: 'origin')));
  });
}
