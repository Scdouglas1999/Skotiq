// Chase slews the mount to a First Light candidate. It asks the run as every
// manual slew does: a running run refuses it with its reason instead of
// offering a Slew confirmation; a paused run admits it.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/command_action_result.dart';
import 'package:skotiq_app/services/mount_command_service.dart';
import 'package:skotiq_app/screens/first_light/widgets/transient_candidate_card.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _RecordingMount implements MountCommandService {
  int slewCalls = 0;

  /// The run's answer, read when Chase asks.
  String? Function() refusal = () => null;

  @override
  String? get slewRefusal => refusal();

  @override
  bool get isConnected => true;

  @override
  Future<CommandActionResult> slewTo(
    double ra,
    double dec, {
    bool showFeedback = true,
    String? targetName,
    bool alwaysConfirms = false,
  }) async {
    slewCalls++;
    return const CommandActionResult.success();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FixedMount extends MountStateNotifier {
  _FixedMount(super.ref, MountState fixed) {
    state = fixed;
  }
}

const _connected = MountState(
  connectionState: DeviceConnectionState.connected,
  deviceId: 'mount-1',
  ra: 2.37,
  dec: 42.35,
);

TransientDetectionRow _detection() => TransientDetectionRow(
      id: 7,
      sessionId: 93,
      capturedImageId: 4120,
      tileId: 912743,
      detectedAt: DateTime.utc(2026, 10, 26, 5, 41),
      raDeg: 35.6377,
      decDeg: 42.3491,
      residualFlux: 1820.0,
      deltaMag: null,
      snr: 21.4,
      fwhm: 3.1,
      eccentricity: 0.18,
      positionAngleDeg: 12.0,
      kind: 'newSource',
      catalogMatch: null,
      confidence: 0.72,
      reviewed: false,
      dismissed: false,
    );

Future<void> _pumpCard(
  WidgetTester tester, {
  required SequenceExecutionState runState,
  String? runTarget,
  _RecordingMount? commands,
}) async {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (commands != null)
          mountCommandServiceProvider.overrideWithValue(commands),
        mountStateProvider.overrideWith((ref) => _FixedMount(ref, _connected)),
        runRecordProvider.overrideWith(
          (ref) => RunRecordNotifier(
            ref,
            RunRecord(
              lifecycle: runState,
              progress: SequenceProgress(
                state: runState,
                currentTarget: runTarget,
              ),
            ),
          ),
        ),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: SingleChildScrollView(
            child: TransientCandidateCard(detection: _detection()),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('Chase is refused with the run\'s reason while a sequence runs',
      (tester) async {
    await _pumpCard(
      tester,
      runState: SequenceExecutionState.running,
      runTarget: 'NGC 891',
    );

    await tester.tap(find.text('Chase'));
    await tester.pumpAndSettle();

    expect(find.text('Chase this candidate?'), findsNothing);
    expect(find.text('Slew'), findsNothing);
    expect(
      find.text('A sequence is running. Pause it to slew the mount by hand.'),
      findsOne,
    );
  });

  testWidgets('a paused run lets Chase ask before slewing', (tester) async {
    await _pumpCard(tester, runState: SequenceExecutionState.paused);

    await tester.tap(find.text('Chase'));
    await tester.pumpAndSettle();

    expect(find.text('Chase this candidate?'), findsOne);
    expect(find.text('Slew'), findsOne);
  });

  testWidgets('a run beginning during confirmation blocks the slew', (
    tester,
  ) async {
    final commands = _RecordingMount();
    await _pumpCard(
      tester,
      runState: SequenceExecutionState.idle,
      commands: commands,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(TransientCandidateCard)),
    );
    commands.refusal =
        () => manualCommandRefusal(container.read, RigActivity.slew)?.message;
    await tester.tap(find.text('Chase'));
    await tester.pumpAndSettle();
    expect(find.text('Chase this candidate?'), findsOne);

    container
        .read(runRecordProvider.notifier)
        .setLifecycle(SequenceExecutionState.running);
    await tester.pump();
    await tester.tap(find.text('Slew'));
    await tester.pumpAndSettle();

    expect(commands.slewCalls, 0);
    expect(find.textContaining('A sequence is running.'), findsOne);
  });

  testWidgets('with no run, Chase asks before slewing', (tester) async {
    await _pumpCard(tester, runState: SequenceExecutionState.idle);

    await tester.tap(find.text('Chase'));
    await tester.pumpAndSettle();

    expect(find.text('Chase this candidate?'), findsOne);
    expect(find.text('Slew'), findsOne);
  });
}
