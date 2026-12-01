// The palette's Snapshot and Park take Tonight's path: Snapshot is Tonight's
// manual action (which pauses a running run for its frame), and Park asks
// first, as Tonight's Park does, and is not refused by a run.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/shell/command_palette/command_entry.dart';
import 'package:skotiq_app/screens/shell/command_palette/command_sources.dart';
import 'package:skotiq_app/services/night_actions/night_action_api.dart';
import 'package:skotiq_app/services/night_actions/night_action_controller.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../harness/harness.dart';

const _mountId = 'simulator:mount:0';

class _MountNotifier extends MountStateNotifier {
  _MountNotifier(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = const MountState(
      connectionState: DeviceConnectionState.connected,
      deviceId: _mountId,
      deviceName: 'Simulated Mount',
      isTracking: true,
      isParked: false,
    );
  }
}

class _RecordingActions implements NightActionApi {
  final List<ManualActionId> runs = <ManualActionId>[];

  @override
  ManualActionState get state => ManualActionState.idle;

  @override
  Future<void> run(ManualActionId id) async => runs.add(id);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockBackend backend;
  late _RecordingActions actions;
  late List<CommandEntry> entries;
  late WidgetRef palRef;
  late BuildContext palContext;

  Future<void> pump(WidgetTester tester) async {
    backend = mockBackend();
    actions = _RecordingActions();
    when(() => backend.getMountCapabilities(_mountId)).thenAnswer(
      (_) async => const MountCapabilities(canPark: true, canSlew: true),
    );
    when(
      () => backend.mountPark(_mountId, forSafety: any(named: 'forSafety')),
    ).thenAnswer((_) async => GuiderForMove.idle);
    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, __) => const SizedBox())],
    );
    addTearDown(router.dispose);
    await pumpAppScreen(
      tester,
      InheritedGoRouter(
        goRouter: router,
        child: Consumer(
          builder: (context, ref, _) {
            entries = buildActionEntries(context, ref);
            palRef = ref;
            palContext = context;
            return const SizedBox.expand();
          },
        ),
      ),
      size: const Size(1920, 1080),
      backend: backend,
      extraOverrides: [
        mountStateProvider.overrideWith((ref) => _MountNotifier(ref)),
        nightActionApiProvider.overrideWithValue(actions),
        runRecordProvider.overrideWith(
          (ref) => RunRecordNotifier(
            ref,
            const RunRecord(lifecycle: SequenceExecutionState.running),
          ),
        ),
      ],
    );
    await tester.pumpAndSettle();
  }

  CommandEntry entry(String id) => entries.singleWhere((e) => e.id == id);

  testWidgets('Snapshot is Tonight\'s manual action', (tester) async {
    await pump(tester);
    expect(entries.where((e) => e.id == 'action:snapshot'), isEmpty);
    final snapshot = entry('action:night:snapshot');
    expect(snapshot.label, 'Snapshot');

    snapshot.invoke(palContext, palRef);
    await tester.pumpAndSettle();
    expect(actions.runs, [ManualActionId.snapshot]);
  });

  testWidgets('Park during a run asks first, then parks', (tester) async {
    await pump(tester);
    final park = entry('action:park');
    expect(park.enabled, isTrue, reason: park.disabledReason);

    park.invoke(palContext, palRef);
    await tester.pumpAndSettle();
    expect(find.text('Park the mount?'), findsOneWidget);
    verifyNever(
      () => backend.mountPark(_mountId, forSafety: any(named: 'forSafety')),
    );

    await tester.tap(find.text('Park').last);
    await tester.pumpAndSettle();
    verify(
      () => backend.mountPark(_mountId, forSafety: any(named: 'forSafety')),
    ).called(1);
  });
}
