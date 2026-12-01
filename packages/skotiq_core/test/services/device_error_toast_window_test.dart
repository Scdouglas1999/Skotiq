// A connect that did not succeed is told once per minute for the same device
// and words. That window belongs to the device service of the backend it was
// told on: a new backend starts with nothing held back.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/device_service_providers.dart';
import 'package:skotiq_core/src/providers/notification_router_provider.dart';

import '../harness/in_memory_database.dart';
import '../mocks/mock_backend.dart';
import 'notification/recording_router.dart';

class _SwappableBackend extends BackendNotifier {
  _SwappableBackend(super.ref, SkotiqBackend backend) {
    state = backend;
  }

  void replaceBackend(SkotiqBackend backend) => state = backend;
}

({MockBackend backend, StreamController<SkotiqEvent> events}) _backend() {
  final backend = MockBackend();
  final events = StreamController<SkotiqEvent>.broadcast();
  when(() => backend.eventStream).thenAnswer((_) => events.stream);
  when(
    () => backend.polarAlignmentEvents,
  ).thenAnswer((_) => const Stream.empty());
  return (backend: backend, events: events);
}

SkotiqEvent _focuser(String eventType, String deviceId, {String? message}) =>
    SkotiqEvent(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      severity: eventType == 'Error' ? EventSeverity.error : EventSeverity.info,
      category: EventCategory.equipment,
      eventType: eventType,
      data: {
        'device_type': 'focuser',
        'device_id': deviceId,
        'device_name': 'Focuser',
        if (message != null) 'message': message,
      },
    );

/// The first failure says the focuser "did not connect"; every later one,
/// with the slot already showing an error, says it "did not reconnect".
Future<void> _failConnect(
  StreamController<SkotiqEvent> events,
  String deviceId,
) async {
  events
    ..add(_focuser('Connecting', deviceId))
    ..add(_focuser('Error', deviceId, message: 'no power'));
  await pumpEventQueue();
}

void main() {
  late ProviderContainer container;
  late RecordingTransport inApp;

  /// The router's own clock; it collapses identical notices within seconds,
  /// so a retry it should see as new is moved past that.
  late DateTime routerTime;
  late ({MockBackend backend, StreamController<SkotiqEvent> events}) first;
  late ({MockBackend backend, StreamController<SkotiqEvent> events}) second;

  List<NotificationMessage> failedConnects() => [
    for (final message in inApp.sent)
      if (message.category == NotificationCategory.equipmentDisconnected)
        message,
  ];

  setUp(() {
    first = _backend();
    second = _backend();
    routerTime = DateTime(2026, 11, 30, 22);
    inApp = RecordingTransport(NotificationTransportKind.inApp);
    final router = NotificationRouter(
      transports: [inApp],
      matrix: NotificationRoutingMatrix(
        rules: {
          for (final category in NotificationCategory.values)
            category: const NotificationRoutingRule(
              transports: [NotificationTransportKind.inApp],
            ),
        },
      ),
      clock: () => routerTime,
    );
    container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith(
          (ref) => _SwappableBackend(ref, first.backend),
        ),
        notificationRouterProvider.overrideWithValue(router),
        inMemoryDatabaseOverride(),
      ],
    );
    container.read(deviceServiceProvider);
  });

  tearDown(() async {
    container.dispose();
    await first.events.close();
    await second.events.close();
  });

  test('the same failed connect is told once within the window', () async {
    await _failConnect(first.events, 'focuser_a');
    routerTime = routerTime.add(const Duration(seconds: 10));
    await _failConnect(first.events, 'focuser_a');
    routerTime = routerTime.add(const Duration(seconds: 10));
    await _failConnect(first.events, 'focuser_a');

    expect(failedConnects().map((m) => m.body), [
      contains('did not connect'),
      contains('did not reconnect'),
    ]);
  });

  test(
    'a failed connect after a backend swap is told even within the window',
    () async {
      await _failConnect(first.events, 'focuser_b');
      routerTime = routerTime.add(const Duration(seconds: 10));
      await _failConnect(first.events, 'focuser_b');
      expect(failedConnects(), hasLength(2));

      final old = container.read(deviceServiceProvider);
      await old.prepareForBackendSwap();
      (container.read(backendProvider.notifier) as _SwappableBackend)
          .replaceBackend(second.backend);
      expect(container.read(deviceServiceProvider), isNot(same(old)));
      routerTime = routerTime.add(const Duration(seconds: 10));

      await _failConnect(second.events, 'focuser_b');

      expect(failedConnects(), hasLength(3));
    },
  );
}
