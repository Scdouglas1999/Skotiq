// "Slew completed" keeps quiet where the operator watches the mount arrive:
// Plan > Planetarium is one of those screens. The screen reaches the notice
// from the router's location, so the planner's tab has to count.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_app/screens/shell/app_shell.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/bridge_events.dart' as sk;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart' show AppSettingsState;

import '../harness/mock_database.dart' show inMemoryDatabaseOverride;
import '../harness/pump_app_screen.dart' show TestBackendNotifier;

const _mount = 'mount-1';

class _EventBackend extends DisconnectedBackend {
  final events = StreamController<SkotiqEvent>.broadcast();

  @override
  Stream<SkotiqEvent> get eventStream => events.stream;

  void slewCompleted() {
    final wire = wireEventFromTyped(
      sk.SkotiqEvent(
        eventId: BigInt.zero,
        timestamp: DateTime.now().millisecondsSinceEpoch,
        severity: sk.EventSeverity.info,
        category: sk.EventCategory.equipment,
        payload: const sk.EventPayload.equipment(
          sk.EquipmentEvent.mountSlewCompleted(
            deviceId: _mount,
            ra: 5.6,
            dec: -5.4,
          ),
        ),
      ),
    );
    events.add(
      SkotiqEvent.fromWireJson(
        jsonDecode(jsonEncode(wire.toJson())) as Map<String, dynamic>,
      ),
    );
  }
}

class _FixedSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

Future<List<String>> _noticesAfterSlewOn(String location) async {
  final backend = _EventBackend();
  addTearDown(backend.events.close);
  final container = ProviderContainer(
    overrides: [
      inMemoryDatabaseOverride(),
      backendProvider.overrideWith((ref) => TestBackendNotifier(ref, backend)),
      appSettingsProvider.overrideWith(_FixedSettings.new),
      activeEquipmentProfileProvider.overrideWithValue(null),
    ],
  );
  addTearDown(container.dispose);
  final router = GoRouter(
    initialLocation: '/dashboard',
    routes: [
      for (final path in ['/dashboard', '/planner', '/darkroom'])
        GoRoute(path: path, builder: (_, __) => Text(path)),
    ],
  );
  addTearDown(router.dispose);
  publishScreenShown(
    router,
    (screen) => container.read(currentScreenProvider.notifier).state = screen,
  );
  await container.read(appSettingsProvider.future);
  container.read(notificationRouterProvider);
  container.read(deviceServiceProvider);
  readDeviceConnectionNotifier(container, DeviceType.mount)
    ..setConnecting(_mount, _mount)
    ..setConnected();

  await router.routerDelegate.setNewRoutePath(
    router.configuration.findMatch(Uri.parse(location)),
  );
  await pumpEventQueue();

  backend.slewCompleted();
  await pumpEventQueue();
  return [
    for (final notice in container.read(uiNotificationProvider))
      '${notice.title}: ${notice.message}',
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Plan > Planetarium keeps the slew quiet', () async {
    expect(await _noticesAfterSlewOn('/planner?tab=planetarium'), isEmpty);
  });

  test('a screen that does not show the mount tells it', () async {
    expect(
      await _noticesAfterSlewOn('/darkroom'),
      ['Mount: Slew completed'],
    );
  });
}
