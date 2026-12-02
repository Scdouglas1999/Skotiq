import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/backend/bridge_event_codec.dart';
import 'package:skotiq_core/src/models/backend/event_types.dart';

// The device a native event names travels in the event's envelope, so a linked
// client reads the same device the host's native side published it for.
void main() {
  bridge.SkotiqEvent imaging({String? deviceId}) => bridge.SkotiqEvent(
    eventId: BigInt.from(7),
    timestamp: 1000,
    severity: bridge.EventSeverity.info,
    category: bridge.EventCategory.imaging,
    payload: const bridge.EventPayload.imaging(
      bridge.ImagingEvent.exposureCancelled(),
    ),
    deviceId: deviceId,
  );

  test('the wire event carries the native device id', () {
    final wire = wireEventFromTyped(imaging(deviceId: 'cam-a'));
    expect(wire.deviceId, 'cam-a');
    expect(wire.toJson()['deviceId'], 'cam-a');
    expect(wire.data.containsKey('device_id'), isFalse);
  });

  test('a client reads the device back from the frame', () {
    final sent = wireEventFromTyped(imaging(deviceId: 'cam-a')).toJson();
    final received = SkotiqEvent.fromWireJson(sent);
    expect(received.deviceId, 'cam-a');
    expect(typedEventFromWire(received)?.deviceId, 'cam-a');
    expect(eventMayBeFromCamera(received, 'cam-a'), isTrue);
    expect(eventMayBeFromCamera(received, 'cam-b'), isFalse);
    expect(received.copyWith(seq: 3).deviceId, 'cam-a');
  });

  test('an event naming no device may be from any camera', () {
    final received = SkotiqEvent.fromWireJson(
      wireEventFromTyped(imaging()).toJson(),
    );
    expect(received.toJson().containsKey('deviceId'), isFalse);
    expect(received.deviceId, isNull);
    expect(eventMayBeFromCamera(received, 'cam-a'), isTrue);
  });

  test('a client reads the native event id the host sent', () {
    final received = SkotiqEvent.fromWireJson(
      wireEventFromTyped(imaging()).toJson(),
    );
    expect(received.eventId, 7);
    expect(typedEventFromWire(received)?.eventId, BigInt.from(7));
    expect(received.copyWith(seq: 3).identity, received.identity);
    expect(received.identity, isNot(contains('ExposureCancelled')));
  });
}
