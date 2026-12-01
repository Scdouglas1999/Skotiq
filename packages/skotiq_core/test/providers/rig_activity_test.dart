// One owner of the camera and the mount at a time: every start asks the live
// state of every other activity (flats, flip, sequence, manual capture) and
// refuses on any. Nothing is claimed or released, so an activity that died
// mid-way holds nothing once its own state says it ended.
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/src/models/rig_activity.dart';
import 'package:skotiq_core/src/providers/rig_activity.dart';
import 'package:skotiq_core/src/providers/sequence/run_record.dart';
import 'package:skotiq_core/src/services/imaging_service.dart';

import '../mocks/mock_backend.dart';

class _PermissiveBackend extends MockBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation) ?? Future<void>.value();
  }
}

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

/// A Loop the operator left running: it ends when its exposure is canceled,
/// as the manual capture controller does.
class _LoopingImagingService extends ImagingService {
  _LoopingImagingService(Ref ref, this._ended)
    : super(
        ref,
        rigHeld: () => rigHeldBy(ref.read, starting: RigActivity.manualCapture),
      );

  final void Function() _ended;
  int cancels = 0;

  @override
  void cancelExposure() {
    cancels++;
    _ended();
  }
}

class _FixedSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

SequenceValidatorService _passing(Ref ref) => SequenceValidatorService(
  ref: ref,
  syncRules: const [],
  refAwareRules: const [],
  asyncRules: const [],
);

Sequence _sequence() {
  const root = 'root';
  const exposure = 'exposure';
  return Sequence.create(
    name: 'Rig owner',
    rootNodeId: root,
    nodes: {
      root: InstructionSetNode(id: root, childIds: const [exposure]),
      exposure: ExposureNode(id: exposure, parentId: root, durationSecs: 10),
    },
  );
}

const _exposure = ExposureSettings(exposureTime: 1, gain: 0, offset: 0);

void main() {
  setUpAll(registerMocktailFallbackValues);

  late _PermissiveBackend backend;
  late ProviderContainer container;

  setUp(() {
    backend = _PermissiveBackend();
    when(() => backend.eventStream).thenAnswer((_) => const Stream.empty());
    when(
      () => backend.polarAlignmentEvents,
    ).thenAnswer((_) => const Stream.empty());
    when(() => backend.sequencerStart()).thenAnswer((_) async {});
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, backend),
        ),
        appSettingsProvider.overrideWith(() => _FixedSettings()),
        sequenceValidatorProvider.overrideWith(_passing),
        imagingServiceProvider.overrideWith(
          (ref) => _LoopingImagingService(
            ref,
            () => ref.read(sessionStateProvider.notifier).setCapturing(false),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(db.close);
    container.read(currentSequenceProvider.notifier).loadSequence(_sequence());
  });

  RigActivity? heldFor(RigActivity starting) =>
      rigHeldBy(container.read, starting: starting);

  final starts = [
    for (final activity in RigActivity.values)
      if (!activity.isManualCommand) activity,
  ];
  final commands = [
    for (final activity in RigActivity.values)
      if (activity.isManualCommand) activity,
  ];

  void flip(FlipExecutionState state) => container
      .read(flipMonitorProgressProvider.notifier)
      .update((p) => p.copyWith(state: state));

  void run(SequenceExecutionState state) =>
      container.read(runRecordProvider.notifier).setLifecycle(state);

  void manualCapture(bool on) =>
      container.read(sessionStateProvider.notifier).setCapturing(on);

  group('who holds the rig, for each start', () {
    final holders = <String, (void Function(), void Function())>{};
    setUp(() {
      holders
        ..clear()
        ..['flats'] = (
          () =>
              container.read(flatWizardProvider.notifier).reserveStartPrompt(),
          () =>
              container.read(flatWizardProvider.notifier).releaseStartPrompt(),
        )
        ..['flip'] = (
          () => flip(FlipExecutionState.executing),
          () => flip(FlipExecutionState.idle),
        )
        ..['running sequence'] = (
          () => run(SequenceExecutionState.running),
          () => run(SequenceExecutionState.idle),
        )
        ..['paused sequence'] = (
          () => run(SequenceExecutionState.paused),
          () => run(SequenceExecutionState.idle),
        )
        ..['manual capture'] = (
          () => manualCapture(true),
          () => manualCapture(false),
        );
    });

    // holder -> the activity each start sees holding the rig.
    const table = <String, Map<RigActivity, RigActivity?>>{
      'flats': {
        RigActivity.flats: null,
        RigActivity.flip: RigActivity.flats,
        RigActivity.sequence: RigActivity.flats,
        RigActivity.manualCapture: RigActivity.flats,
      },
      'flip': {
        RigActivity.flats: RigActivity.flip,
        RigActivity.flip: null,
        RigActivity.sequence: RigActivity.flip,
        RigActivity.manualCapture: RigActivity.flip,
      },
      'running sequence': {
        RigActivity.flats: RigActivity.sequence,
        RigActivity.flip: RigActivity.sequence,
        RigActivity.sequence: null,
        RigActivity.manualCapture: RigActivity.sequence,
      },
      // Tonight takes its solve and centering frames while it holds the run
      // paused.
      'paused sequence': {
        RigActivity.flats: RigActivity.sequence,
        RigActivity.flip: RigActivity.sequence,
        RigActivity.sequence: null,
        RigActivity.manualCapture: null,
      },
      'manual capture': {
        RigActivity.flats: RigActivity.manualCapture,
        RigActivity.flip: RigActivity.manualCapture,
        RigActivity.sequence: RigActivity.manualCapture,
        RigActivity.manualCapture: null,
      },
    };

    for (final MapEntry(key: holder, value: expected) in table.entries) {
      test(holder, () {
        final (take, end) = holders[holder]!;
        for (final starting in starts) {
          expect(heldFor(starting), isNull, reason: 'free before $holder');
        }
        take();
        expect({
          for (final starting in starts) starting: heldFor(starting),
        }, expected);
        end();
        for (final starting in starts) {
          expect(heldFor(starting), isNull, reason: '$holder ended');
        }
      });
    }
  });

  group('a manual command is asked of the run alone', () {
    // run state -> refused?
    const table = <SequenceExecutionState, bool>{
      SequenceExecutionState.idle: false,
      SequenceExecutionState.running: true,
      SequenceExecutionState.paused: false,
      SequenceExecutionState.recovering: true,
      SequenceExecutionState.stopping: true,
      SequenceExecutionState.stopFailed: true,
      SequenceExecutionState.finalizing: false,
      SequenceExecutionState.completed: false,
      SequenceExecutionState.failed: false,
      SequenceExecutionState.cleanupFailed: false,
    };

    test('each run state', () {
      expect(table.keys.toSet(), SequenceExecutionState.values.toSet());
      for (final MapEntry(key: state, value: refused) in table.entries) {
        run(state);
        for (final command in commands) {
          final held = manualCommandRefusal(container.read, command);
          expect(held != null, refused, reason: '$command while $state');
          expect(
            heldFor(command),
            refused ? RigActivity.sequence : null,
            reason: '$command while $state',
          );
        }
      }
    });

    test('the refusal says what to do, as the run says it of autofocus', () {
      run(SequenceExecutionState.running);
      final held = manualCommandRefusal(
        container.read,
        RigActivity.focuserMove,
      )!;
      expect(held.activity, RigActivity.sequence);
      expect(held.command, RigActivity.focuserMove);
      expect(
        held.message,
        'A sequence is running. Pause it to move the focuser by hand.',
      );
    });

    test('a start still under way refuses it', () {
      container.read(runRecordProvider.notifier).setLaunching(true);
      expect(
        manualCommandRefusal(container.read, RigActivity.slew)?.message,
        startsWith('A sequence is starting.'),
      );
    });

    test('flats, a flip and a manual capture do not refuse it', () {
      container.read(flatWizardProvider.notifier).reserveStartPrompt();
      flip(FlipExecutionState.executing);
      manualCapture(true);
      for (final command in commands) {
        expect(heldFor(command), isNull, reason: '$command');
      }
    });

    group('sent on the run\'s own host', () {
      setUp(() {
        when(
          () => backend.sequencerHoldForAction(holder: any(named: 'holder')),
        ).thenAnswer((_) async {});
        when(
          () =>
              backend.sequencerReleaseActionHold(holder: any(named: 'holder')),
        ).thenAnswer((_) async => true);
      });

      Future<List<String>> send() async {
        final steps = <String>[];
        await sendManualCommand(
          container.read,
          RigActivity.focuserMove,
          () async => steps.add('move'),
          holdsRunOn: backend,
        );
        return steps;
      }

      test('a paused run is held for the command and left paused', () async {
        run(SequenceExecutionState.paused);
        expect(await send(), ['move']);
        verifyInOrder([
          () => backend.sequencerHoldForAction(holder: 'manual focuser move'),
          () =>
              backend.sequencerReleaseActionHold(holder: 'manual focuser move'),
        ]);
        verifyNever(
          () => backend.sequencerEndActionHold(holder: any(named: 'holder')),
        );
      });

      test('a run another action holds keeps that hold', () async {
        run(SequenceExecutionState.paused);
        container.read(runRecordProvider.notifier).setHeldByAction(true);
        expect(await send(), ['move']);
        verifyNever(
          () => backend.sequencerHoldForAction(holder: any(named: 'holder')),
        );
        verifyNever(
          () =>
              backend.sequencerReleaseActionHold(holder: any(named: 'holder')),
        );
      });

      test('no run: nothing is held', () async {
        expect(await send(), ['move']);
        verifyNever(
          () => backend.sequencerHoldForAction(holder: any(named: 'holder')),
        );
      });

      test('a running run refuses it and nothing is sent', () async {
        run(SequenceExecutionState.running);
        await expectLater(send(), throwsA(isA<RigHeld>()));
        verifyNever(
          () => backend.sequencerHoldForAction(holder: any(named: 'holder')),
        );
      });
    });

    test('a manual command never holds the rig for a start', () {
      for (final starting in starts) {
        expect(heldFor(starting), isNull);
      }
    });
  });

  group('each start refuses the activities it did not before', () {
    test('a flat run refuses a manual flip', () async {
      container.read(flatWizardProvider.notifier).reserveStartPrompt();
      final flipped = await container
          .read(meridianFlipStandaloneMonitorProvider.notifier)
          .executeNow();
      expect(flipped, isFalse);
      expect(container.read(flipLastErrorProvider), RigActivity.flats.busy);
    });

    test('a flip refuses a flat run', () {
      flip(FlipExecutionState.executing);
      expect(
        container.read(flatWizardProvider.notifier).startBlockReason,
        RigActivity.flip.busy,
      );
    });

    test('a manual capture refuses a sequence start', () async {
      manualCapture(true);
      await expectLater(
        container.read(sequenceExecutorProvider).start(),
        throwsA(isA<StateError>()),
      );
      verifyNever(() => backend.sequencerStart());
    });

    test('a flip refuses a manual capture', () async {
      flip(FlipExecutionState.executing);
      await expectLater(
        container
            .read(imagingServiceProvider)
            .captureImage(settings: _exposure),
        throwsA(
          isA<DeviceBusyException>().having(
            (error) => error.currentOperation,
            'currentOperation',
            'meridian flip',
          ),
        ),
      );
    });
  });

  group('a manual capture left running at an unattended start', () {
    test('an interactive Start refuses it', () async {
      manualCapture(true);
      await expectLater(
        container.read(sequenceExecutorProvider).start(),
        throwsA(isA<StateError>()),
      );
      verifyNever(() => backend.sequencerStart());
    });

    test('the autopilot, end-of-night calibration and Start at dark end it '
        'and start the run', () async {
      manualCapture(true);
      await container.read(sequenceExecutorProvider).startUnattended();
      final loop =
          container.read(imagingServiceProvider) as _LoopingImagingService;
      expect(loop.cancels, 1);
      verify(() => backend.sequencerStart()).called(1);
    });

    test('the run starts as soon as the capture ends', () async {
      container.read(imagingCaptureInFlightProvider.notifier).state = true;
      final started = Stopwatch()..start();
      final start = container.read(sequenceExecutorProvider).startUnattended();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      verifyNever(() => backend.sequencerStart());
      container.read(imagingCaptureInFlightProvider.notifier).state = false;
      await start;
      expect(started.elapsed, lessThan(const Duration(seconds: 5)));
      verify(() => backend.sequencerStart()).called(1);
    });

    test('a capture that never ends refuses the start after the wait', () {
      fakeAsync((async) {
        container.read(imagingCaptureInFlightProvider.notifier).state = true;
        Object? refused;
        container
            .read(sequenceExecutorProvider)
            .startUnattended()
            .catchError((Object e) => refused = e);
        async.elapse(const Duration(seconds: 29));
        expect(refused, isNull);
        async.elapse(const Duration(seconds: 2));
        expect(
          refused,
          isA<RigHeld>().having(
            (e) => e.activity,
            'activity',
            RigActivity.manualCapture,
          ),
        );
        verifyNever(() => backend.sequencerStart());
      });
    });
  });

  group('an activity that died mid-way never blocks the next start', () {
    test('a failed flip', () async {
      flip(FlipExecutionState.executing);
      flip(FlipExecutionState.failed);
      expect(
        container.read(flatWizardProvider.notifier).startBlockReason,
        isNull,
      );
      await container.read(sequenceExecutorProvider).start();
      verify(() => backend.sequencerStart()).called(1);
    });

    test('a manual capture whose exposure threw', () async {
      // No camera is connected: the capture fails inside the pipeline.
      await expectLater(
        container
            .read(imagingServiceProvider)
            .captureImage(settings: _exposure),
        throwsA(isA<ConnectionException>()),
      );
      expect(heldFor(RigActivity.sequence), isNull);
      await container.read(sequenceExecutorProvider).start();
      verify(() => backend.sequencerStart()).called(1);
    });

    test('a run that failed', () {
      run(SequenceExecutionState.running);
      run(SequenceExecutionState.failed);
      for (final starting in starts) {
        expect(heldFor(starting), isNull);
      }
    });
  });
}
