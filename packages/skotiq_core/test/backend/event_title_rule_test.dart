import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/backend/bridge_event_codec.dart';
import 'package:skotiq_core/src/models/backend/event_types.dart';

// A toast and Tonight name one event the same way.
void main() {
  SkotiqEvent received(
    bridge.EventPayload payload,
    bridge.EventSeverity s, {
    bridge.EventCategory category = bridge.EventCategory.imaging,
  }) => SkotiqEvent.fromWireJson(
    wireEventFromTyped(
      bridge.SkotiqEvent(
        eventId: BigInt.from(9),
        timestamp: 1000,
        severity: s,
        category: category,
        payload: payload,
      ),
    ).toJson(),
  );

  test('a typed event is titled as Tonight titles it', () {
    final event = received(
      const bridge.EventPayload.imaging(
        bridge.ImagingEvent.exposureFailed(error: 'Camera timed out'),
      ),
      bridge.EventSeverity.error,
    );
    expect(eventTitle(event), 'Exposure failed');
    expect(
      eventTitle(event),
      bridge.skotiqEventDisplayTitle(typedEventFromWire(event)!),
    );
  });

  test('a system notification is titled by its own title', () {
    final event = received(
      const bridge.EventPayload.system(
        bridge.SystemEvent.notification(
          title: 'Database needs repair',
          message: 'Run the repair from Settings.',
          level: 'warning',
        ),
      ),
      bridge.EventSeverity.warning,
      category: bridge.EventCategory.system,
    );
    expect(eventTitle(event), 'Database needs repair');
  });

  test('an event with no typed form is named by category and severity', () {
    final job = SkotiqEvent(
      timestamp: 1000,
      severity: EventSeverity.warning,
      category: EventCategory.job,
      eventType: 'JobFailed',
      data: const {'message': 'Plate solve failed'},
    );
    expect(eventTitle(job), 'Job Warning');
  });
}
