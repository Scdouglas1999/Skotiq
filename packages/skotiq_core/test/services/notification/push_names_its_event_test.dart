// A phone push raised by one event names that event, so a phone that also
// alerts on the event itself tells it once.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/backend/bridge_event_codec.dart';
import 'package:skotiq_core/src/models/backend/event_types.dart';
import 'package:skotiq_core/src/services/notification/notification_router.dart';
import 'package:skotiq_core/src/services/notification/transports/system_push_transport.dart';
import 'package:skotiq_core/src/services/push_notification_service.dart';

void main() {
  test('the push names the event it tells', () async {
    final push = PushNotificationService();
    addTearDown(push.dispose);
    final onThePhone = <PushNotification>[];
    final phone = push.notifications.listen(onThePhone.add);
    addTearDown(phone.cancel);
    final router = NotificationRouter(transports: [SystemPushTransport(push)]);
    addTearDown(router.dispose);
    final events = StreamController<SkotiqEvent>();
    addTearDown(events.close);
    router.attachEventStream(events.stream);

    final event = wireEventFromTyped(
      bridge.SkotiqEvent(
        eventId: BigInt.from(42),
        timestamp: 1000,
        severity: bridge.EventSeverity.critical,
        category: bridge.EventCategory.safety,
        payload: const bridge.EventPayload.safety(
          bridge.SafetyEvent.weatherUnsafe(reason: 'rain'),
        ),
      ),
    );
    events.add(event);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(onThePhone, hasLength(1));
    expect(onThePhone.single.sourceEvent, event.identity);
    expect(onThePhone.single.toJson()['sourceEvent'], '42@1000');
  });
}
