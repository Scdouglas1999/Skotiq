// A device another connect brought up is named by the name its Connecting and
// Connected events carry: the host's record, which a linked client has no
// other copy of. The simulated imaging camera in DSLR mode is the case where
// the record's name is not the one the id implies.
import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';

import '../harness/event_wire.dart';
import '../harness/fixture.dart';
import '../harness/in_memory_database.dart';

class _QuietBackend extends Fake implements SkotiqBackend {
  _QuietBackend(this._events);

  final Stream<SkotiqEvent> _events;

  @override
  Stream<SkotiqEvent> get eventStream => _events;

  @override
  void dispose() {}

  @override
  Set<DeviceType> get nativeReconnectedDeviceTypes => DeviceType.values.toSet();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

/// The camera slot's name after [event] reaches a device service that has no
/// profile, no discovery results and no connect of its own in flight.
String? _cameraNameAfter(bridge.EquipmentEvent event, EventPath path) {
  String? name;
  fakeAsync((async) {
    final events = StreamController<SkotiqEvent>.broadcast();
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(
          (ref) => _FixedBackendNotifier(ref, _QuietBackend(events.stream)),
        ),
        loggingServiceProvider.overrideWithValue(LoggingService()),
      ],
    );
    try {
      container.read(deviceServiceProvider);
      async.elapse(const Duration(seconds: 1));
      events.add(wireEventOver(path, bridge.EventPayload.equipment(event)));
      async.flushMicrotasks();
      name = container.read(cameraStateProvider).deviceName;
    } finally {
      container.dispose();
      unawaited(events.close());
      async.flushMicrotasks();
    }
  });
  return name;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final names = fixture('device_id/simulator_camera_names.json') as Map;
  final id = names['id'] as String;
  final dslr = names['dslr'] as String;

  test('the id alone names the camera as an astro camera', () {
    expect(friendlyNameFromDeviceId(id), names['camera']);
    expect(dslr, isNot(names['camera']));
  });

  for (final path in EventPath.values) {
    test('a connected DSLR simulator keeps its record name ($path)', () {
      final name = _cameraNameAfter(
        bridge.EquipmentEvent.connected(
          deviceType: 'camera',
          deviceId: id,
          deviceName: dslr,
        ),
        path,
      );
      expect(name, dslr);
    });

    test('a connecting DSLR simulator shows its record name ($path)', () {
      final name = _cameraNameAfter(
        bridge.EquipmentEvent.connecting(
          deviceType: 'camera',
          deviceId: id,
          deviceName: dslr,
        ),
        path,
      );
      expect(name, dslr);
    });

    test('an event without a name falls back to the id ($path)', () {
      for (final unnamed in ['', '  ', id]) {
        final name = _cameraNameAfter(
          bridge.EquipmentEvent.connected(
            deviceType: 'camera',
            deviceId: id,
            deviceName: unnamed,
          ),
          path,
        );
        expect(name, names['camera'], reason: '"$unnamed"');
      }
    });
  }
}
