// A held jog is a hand slew: the run refuses it while it drives the rig, a
// paused run is held from the press until the axis is stopped, and the axis
// is stopped on every end (release, the watchdog, a failed start, the
// service going away).
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/mount_command_service.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

const _mountId = 'sim:mount';

class _JogBackend extends DisconnectedBackend {
  final log = <String>[];
  bool startFails = false;

  @override
  Future<void> mountMoveAxis(
    String deviceId,
    int axis,
    double rate, {
    int? rateIndex,
  }) async {
    log.add('move $axis $rate');
    if (startFails && rate != 0) throw StateError('driver refused');
  }

  @override
  Future<void> sequencerHoldForAction({String holder = ''}) async =>
      log.add('hold $holder');

  @override
  Future<bool> sequencerReleaseActionHold({String holder = ''}) async {
    log.add('release $holder');
    return false;
  }
}

class _BackendNotifier extends BackendNotifier {
  _BackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

(ProviderContainer, _JogBackend) _setUp(SequenceExecutionState run) {
  final backend = _JogBackend();
  final container = ProviderContainer(
    overrides: [
      backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
    ],
  );
  container.read(mountStateProvider.notifier)
    ..setConnecting(_mountId, 'Mount')
    ..setConnected();
  container.read(runRecordProvider.notifier).setLifecycle(run);
  return (container, backend);
}

void main() {
  test('a paused run is held from the press until the axis stops', () async {
    final (container, backend) = _setUp(SequenceExecutionState.paused);
    addTearDown(container.dispose);
    final service = container.read(mountCommandServiceProvider);

    final started = await service.startJog(axis: 0, rate: 1.5);
    expect(started.isSuccess, isTrue);
    expect(backend.log, ['hold manual slew', 'move 0 1.5']);

    final stopped = await service.stopJog();
    expect(stopped.isSuccess, isTrue);
    expect(backend.log, [
      'hold manual slew',
      'move 0 1.5',
      'move 0 0.0',
      'release manual slew',
    ]);
  });

  test('a running run refuses the jog and nothing moves', () async {
    final (container, backend) = _setUp(SequenceExecutionState.running);
    addTearDown(container.dispose);

    final result = await container
        .read(mountCommandServiceProvider)
        .startJog(axis: 1, rate: -2);

    expect(result.isSuccess, isFalse);
    expect(
      result.message,
      'A sequence is running. Pause it to slew the mount by hand.',
    );
    expect(backend.log, isEmpty);
  });

  test('a start the driver refuses is stopped and releases the run', () async {
    final (container, backend) = _setUp(SequenceExecutionState.paused);
    addTearDown(container.dispose);
    backend.startFails = true;

    final result = await container
        .read(mountCommandServiceProvider)
        .startJog(axis: 0, rate: 1);

    expect(result.isSuccess, isFalse);
    expect(backend.log, [
      'hold manual slew',
      'move 0 1.0',
      'move 0 0.0',
      'release manual slew',
    ]);
  });

  test('the watchdog stops a jog held too long and releases the run', () {
    fakeAsync((async) {
      final (container, backend) = _setUp(SequenceExecutionState.paused);
      var told = false;
      container
          .read(mountCommandServiceProvider)
          .startJog(axis: 0, rate: 1, onWatchdog: () => told = true);
      async.flushMicrotasks();
      expect(backend.log, ['hold manual slew', 'move 0 1.0']);

      async.elapse(kMountJogMaxHold + const Duration(seconds: 1));
      expect(told, isTrue);
      expect(backend.log, [
        'hold manual slew',
        'move 0 1.0',
        'move 0 0.0',
        'release manual slew',
      ]);
      container.dispose();
    });
  });

  test('the service going away stops the held axis', () async {
    final (container, backend) = _setUp(SequenceExecutionState.paused);
    await container
        .read(mountCommandServiceProvider)
        .startJog(axis: 1, rate: 3);

    container.dispose();
    await pumpEventQueue();

    expect(backend.log, [
      'hold manual slew',
      'move 1 3.0',
      'move 1 0.0',
      'release manual slew',
    ]);
  });
}
