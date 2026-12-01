// The move pad follows the run as every hand slew does: a running run refuses
// a held arrow and says why; a paused run is held while the arrow is held.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/widgets/mount/mount_jog.dart';
import 'package:skotiq_app/widgets/mount/mount_move_pad.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/harness.dart';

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

void main() {
  group('the move pad', () {
    const caps = MountCapabilities(
      canMoveAxis: true,
      moveRates: [MountMoveRate(minDegS: 0, maxDegS: 4)],
    );

    Future<(_JogBackend, HarnessHandle)> pumpPad(
      WidgetTester tester,
      SequenceExecutionState run,
    ) async {
      final backend = _JogBackend();
      final handle = await pumpAppScreen(
        tester,
        const Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 276,
            child: MountMovePad(
              isEnabled: true,
              deviceId: _mountId,
              capabilities: caps,
              capabilitiesLoading: false,
            ),
          ),
        ),
        extraOverrides: [
          backendProvider.overrideWith(
            (ref) => _BackendNotifier(ref, backend),
          ),
        ],
        settle: false,
        registerTearDown: false,
      );
      handle.container.read(mountStateProvider.notifier)
        ..setConnecting(_mountId, 'Mount')
        ..setConnected();
      handle.container.read(runRecordProvider.notifier).setLifecycle(run);
      await tester.pump();
      return (backend, handle);
    }

    // The device service and the snackbars run timers of their own.
    Future<void> end(WidgetTester tester, HarnessHandle handle) async {
      await tester.pumpWidget(const SizedBox.shrink());
      handle.container.dispose();
      await tester.pump(const Duration(seconds: 10));
    }

    testWidgets('a running run refuses a held arrow and says why',
        (tester) async {
      final (backend, handle) =
          await pumpPad(tester, SequenceExecutionState.running);
      final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(mountJogButtonKey('east'))));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.log, isEmpty);
      expect(
        find.text('A sequence is running. Pause it to slew the mount by hand.'),
        findsOneWidget,
      );
      await end(tester, handle);
    });

    testWidgets('a paused run is held while an arrow is held', (tester) async {
      final (backend, handle) =
          await pumpPad(tester, SequenceExecutionState.paused);
      final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(mountJogButtonKey('east'))));
      await tester.pump(const Duration(milliseconds: 50));
      expect(backend.log.first, 'hold manual slew');
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));
      expect(backend.log.last, 'release manual slew');
      await end(tester, handle);
    });
  });
}
