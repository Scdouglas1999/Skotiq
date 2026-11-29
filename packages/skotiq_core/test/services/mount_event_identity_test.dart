// A mount event moves the app's mount state only when it names the mount in
// the app's slot. Every producer of this release (the bridge's device ops and
// the demo rig) names the mount, and a host refuses clients of another
// release, so an event without an id is no mount's.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';

import '../harness/event_wire.dart';
import '../harness/in_memory_database.dart';

class _EventsBackend extends Fake implements SkotiqBackend {
  _EventsBackend(this._events);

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

/// The mount state after the device service hears [event] over [path], with
/// `mount1` in the mount slot (a newly connected mount reads as parked).
MountState _afterEvent(EventPath path, bridge.EquipmentEvent event) {
  late MountState result;
  fakeAsync((async) {
    final events = StreamController<SkotiqEvent>.broadcast();
    final backend = _EventsBackend(events.stream);
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(
          (ref) => _FixedBackendNotifier(ref, backend),
        ),
        loggingServiceProvider.overrideWithValue(LoggingService()),
      ],
    );
    try {
      container.read(deviceServiceProvider);
      readDeviceConnectionNotifier(container, DeviceType.mount)
        ..setConnecting('mount1', 'mount1')
        ..setConnected();
      async.flushMicrotasks();

      events.add(wireEventOver(path, bridge.EventPayload.equipment(event)));
      async.flushMicrotasks();
      result = container.read(mountStateProvider);
    } finally {
      container.dispose();
      unawaited(events.close());
      async.flushMicrotasks();
    }
  });
  return result;
}

void main() {
  for (final path in EventPath.values) {
    group('over ${path.name}', () {
      test('an unpark of the slot mount unparks it', () {
        expect(
          _afterEvent(
            path,
            const bridge.EquipmentEvent.mountUnparked(deviceId: 'mount1'),
          ).isParked,
          isFalse,
        );
      });

      test('an unpark naming no mount leaves the slot mount parked', () {
        expect(
          _afterEvent(
            path,
            const bridge.EquipmentEvent.mountUnparked(deviceId: ''),
          ).isParked,
          isTrue,
        );
      });

      test('a slew naming no mount does not mark the slot mount slewing', () {
        expect(
          _afterEvent(
            path,
            const bridge.EquipmentEvent.mountSlewStarted(
              deviceId: '',
              ra: 5,
              dec: 20,
            ),
          ).isSlewing,
          isFalse,
        );
      });
    });
  }
}
