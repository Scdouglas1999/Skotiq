// A device's error event that names its kind is told with what to do about
// that kind; one that names none is read from its words as before.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/device_service_providers.dart';
import 'package:skotiq_core/src/providers/notification_router_provider.dart';

import '../harness/in_memory_database.dart';
import '../mocks/mock_backend.dart';
import 'notification/recording_router.dart';

class _Backend extends BackendNotifier {
  _Backend(super.ref, MockBackend backend) {
    state = backend;
  }
}

SkotiqEvent _focuser(String eventType, {String? message, String? kind}) =>
    SkotiqEvent(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      severity: eventType == 'Error' ? EventSeverity.error : EventSeverity.info,
      category: EventCategory.equipment,
      eventType: eventType,
      data: {
        'device_type': 'focuser',
        'device_id': 'focuser_k',
        'device_name': 'Focuser',
        'message': ?message,
        'kind': ?kind,
      },
    );

void main() {
  late ProviderContainer container;
  late RecordingTransport inApp;
  late StreamController<SkotiqEvent> events;

  setUp(() {
    final backend = MockBackend();
    events = StreamController<SkotiqEvent>.broadcast();
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.polarAlignmentEvents,
    ).thenAnswer((_) => const Stream.empty());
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
    );
    container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith((ref) => _Backend(ref, backend)),
        notificationRouterProvider.overrideWithValue(router),
        inMemoryDatabaseOverride(),
      ],
    );
    container.read(deviceServiceProvider);
  });

  tearDown(() async {
    container.dispose();
    await events.close();
  });

  Future<String> failedConnectBody({String? kind}) async {
    events
      ..add(_focuser('Connecting'))
      ..add(_focuser('Error', message: 'no power', kind: kind));
    await pumpEventQueue();
    final told = [
      for (final message in inApp.sent)
        if (message.category == NotificationCategory.equipmentDisconnected)
          message.body,
    ];
    expect(told, hasLength(1));
    return told.single;
  }

  test('a failed connect the driver files as a connect failure says to '
      'reconnect', () async {
    final body = await failedConnectBody(kind: 'connection_failed');
    expect(body, startsWith('The focuser did not connect: no power'));
    expect(body, endsWith('Reconnect the device, then try again.'));
  });

  test('a hardware fault says to check the device', () async {
    final body = await failedConnectBody(kind: 'hardware');
    expect(body, startsWith('The focuser did not connect: no power'));
    expect(
      body,
      endsWith('Check the device, its power and its cable, then try again.'),
    );
  });

  test('an error that names no kind is read from its words', () async {
    final body = await failedConnectBody();
    expect(
      body,
      'The focuser did not connect: no power.\n\n'
      'If it keeps happening, the log has the details (Settings > Logs).',
    );
  });
}
