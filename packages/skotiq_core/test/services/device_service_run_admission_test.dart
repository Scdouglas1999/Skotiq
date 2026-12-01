// The operator's manual focuser, rotator, filter and slew commands ask the
// run first, whichever screen or route sends them: a running run refuses
// them with the reason, a paused run is held for them, and Park is never
// refused.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/disconnected_backend.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/models/equipment/equipment_models.dart';
import 'package:skotiq_core/src/models/equipment/guider_for_move.dart';
import 'package:skotiq_core/src/models/equipment_profile_model.dart';
import 'package:skotiq_core/src/models/rig_activity.dart';
import 'package:skotiq_core/src/models/sequence/sequence_models.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/device_service_providers.dart';
import 'package:skotiq_core/src/providers/equipment_provider.dart';
import 'package:skotiq_core/src/providers/profiles_provider.dart';
import 'package:skotiq_core/src/providers/rig_activity.dart';
import 'package:skotiq_core/src/providers/sequence/run_record.dart';

void main() {
  late _RigBackend backend;
  late ProviderContainer container;

  setUp(() {
    backend = _RigBackend();
    container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
        activeEquipmentProfileProvider.overrideWithValue(
          const EquipmentProfileModel(name: 'Rig'),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(filterWheelStateProvider.notifier)
      ..setConnecting('wheel-1', 'Wheel')
      ..setConnected(filterNames: const ['L', 'R', 'G'])
      ..updatePosition(0);
    container.read(mountStateProvider.notifier)
      ..setConnecting('mount-1', 'Mount')
      ..setConnected();
  });

  void run(SequenceExecutionState state) =>
      container.read(runRecordProvider.notifier).setLifecycle(state);

  test('a running run refuses a filter change and nothing is sent', () async {
    run(SequenceExecutionState.running);
    await expectLater(
      container.read(deviceServiceProvider).setFilterWheelPosition(2),
      throwsA(
        isA<RigHeld>()
            .having((e) => e.command, 'command', RigActivity.filterChange)
            .having(
              (e) => e.message,
              'message',
              'A sequence is running. Pause it to change the filter by hand.',
            ),
      ),
    );
    expect(backend.log, isEmpty);
  });

  test('a running run refuses a slew and nothing is sent', () async {
    run(SequenceExecutionState.running);
    await expectLater(
      container.read(deviceServiceProvider).slewMountToCoordinates(5, 20),
      throwsA(isA<RigHeld>()),
    );
    expect(backend.log, isEmpty);
  });

  test('a paused run is held for the filter change and left paused', () async {
    run(SequenceExecutionState.paused);
    await container.read(deviceServiceProvider).setFilterWheelPosition(2);
    expect(backend.log, [
      'hold manual filter change',
      'filter 2',
      'release manual filter change',
    ]);
  });

  test('a paused run stays held until the focuser reports arrival', () async {
    container.read(focuserStateProvider.notifier)
      ..setConnecting('focuser-1', 'Focuser')
      ..setConnected(maxPosition: 10000, isAbsolute: true);
    run(SequenceExecutionState.paused);
    await container.read(deviceServiceProvider).moveFocuserTo(5200);
    expect(backend.log, [
      'hold manual focuser move',
      'focuser 5200',
      'focuser status moving',
      'focuser status moving',
      'focuser status 5200',
      'release manual focuser move',
    ]);
  });

  test('Park is never refused', () async {
    run(SequenceExecutionState.running);
    await container.read(deviceServiceProvider).parkMount();
    expect(backend.log, ['park']);
  });
}

class _BackendNotifier extends BackendNotifier {
  _BackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

class _RigBackend extends DisconnectedBackend {
  final log = <String>[];
  var _filterPosition = 0;

  @override
  Future<FilterWheelCapabilities?> getFilterWheelCapabilities(
    String deviceId,
  ) async => const FilterWheelCapabilities(positionCount: 3);

  @override
  Future<FilterWheelStatus> getFilterWheelStatus(String deviceId) async =>
      FilterWheelStatus(
        connected: true,
        position: _filterPosition,
        moving: false,
        filterCount: 3,
        filterNames: const ['L', 'R', 'G'],
      );

  @override
  Future<void> filterWheelSetPosition(String deviceId, int position) async {
    log.add('filter $position');
    _filterPosition = position;
  }

  var _focuserTarget = 5000;
  var _focuserReadsWhileMoving = 0;

  @override
  Future<void> focuserMoveTo(String deviceId, int position) async {
    log.add('focuser $position');
    _focuserTarget = position;
    _focuserReadsWhileMoving = 2;
  }

  @override
  Future<FocuserStatus> getFocuserStatus(String deviceId) async {
    final moving = _focuserReadsWhileMoving > 0;
    if (moving) _focuserReadsWhileMoving--;
    log.add(
      moving ? 'focuser status moving' : 'focuser status $_focuserTarget',
    );
    return FocuserStatus(
      connected: true,
      position: moving ? _focuserTarget - 100 : _focuserTarget,
      moving: moving,
      maxPosition: 10000,
      isAbsolute: true,
      hasTemperature: false,
    );
  }

  @override
  Future<GuiderForMove> mountSlewToCoordinates(
    String deviceId,
    double ra,
    double dec, {
    bool guiderSilentOk = false,
  }) async {
    log.add('slew');
    return GuiderForMove.idle;
  }

  @override
  Future<GuiderForMove> mountPark(
    String deviceId, {
    bool forSafety = false,
  }) async {
    log.add('park');
    return GuiderForMove.idle;
  }

  @override
  Future<void> sequencerHoldForAction({
    String holder = hostActionHolder,
  }) async => log.add('hold $holder');

  @override
  Future<bool> sequencerReleaseActionHold({
    String holder = hostActionHolder,
  }) async {
    log.add('release $holder');
    return true;
  }
}
