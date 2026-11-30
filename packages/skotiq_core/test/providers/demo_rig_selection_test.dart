import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/backend/demo_backend/demo_backend.dart';
import 'package:skotiq_core/src/backend/disconnected_backend.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_connection_state.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/demo_rig_provider.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart';

class _MockNetworkBackend extends Mock implements NetworkBackend {}

void main() {
  late ProviderContainer container;
  late BackendNotifier notifier;
  late List<NetworkBackend> hosts;

  setUp(() {
    hosts = [];
    NetworkBackend factory({
      required String serverHost,
      required int serverPort,
      required int webSocketPort,
      required String scheme,
      String? pinnedFingerprint,
      String? authToken,
      required bool autoConnectWebSocket,
    }) => hosts.removeAt(0);

    final database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    container = ProviderContainer(
      overrides: [
        // A backend swap resets the device slots, which reach the database.
        databaseProvider.overrideWithValue(database),
        backendProvider.overrideWith((ref) {
          notifier = BackendNotifier(ref, networkBackendFactory: factory);
          return notifier;
        }),
      ],
    );
    container.read(backendProvider);
  });

  tearDown(() => container.dispose());

  NetworkBackend liveHost() {
    final host = _MockNetworkBackend();
    when(() => host.connect()).thenAnswer((_) async {});
    when(
      () => host.connectionState,
    ).thenReturn(BackendConnectionState.connected);
    when(() => host.isRemoteHost).thenReturn(false);
    when(() => host.eventStream).thenAnswer((_) => const Stream.empty());
    hosts.add(host);
    return host;
  }

  Future<void> want(bool wanted) =>
      notifier.setDemoRigWanted(wanted, latitudeDeg: 40, longitudeDeg: -105);

  test('the demo rig replaces no backend, and turning it off puts no backend '
      'back', () async {
    expect(notifier.currentBackend, isA<DisconnectedBackend>());
    await want(true);
    expect(notifier.currentBackend, isA<DemoBackend>());
    await want(true);
    expect(notifier.currentBackend, isA<DemoBackend>());
    await want(false);
    expect(notifier.currentBackend, isA<DisconnectedBackend>());
  });

  test('a linked phone keeps its host; the demo rig starts when the link is '
      'let go', () async {
    final host = liveHost();
    await notifier.connect('rig', 8080);
    expect(notifier.currentBackend, same(host));

    await want(true);
    expect(
      notifier.currentBackend,
      same(host),
      reason: 'the setting never replaces a linked host',
    );

    await notifier.disconnect();
    expect(notifier.currentBackend, isA<DemoBackend>());
  });

  test('a link replaces the demo rig', () async {
    await want(true);
    final demo = notifier.currentBackend;
    expect(demo, isA<DemoBackend>());
    final host = liveHost();
    await notifier.connect('rig', 8080);
    expect(notifier.currentBackend, same(host));
  });

  group('the setting', () {
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    Future<void> setDemo(bool value) =>
        container.read(appSettingsProvider.notifier).setDemoRig(value);

    test('switches the backend both ways, and the settings still load on the '
        'demo rig', () async {
      container.read(demoRigSelectionProvider);
      await container.read(appSettingsProvider.future);
      expect(notifier.currentBackend, isA<DisconnectedBackend>());

      await setDemo(true);
      await settle(() => notifier.currentBackend is DemoBackend);
      expect(notifier.currentBackend, isA<DemoBackend>());
      final demo = notifier.currentBackend;
      // The settings reload after the swap, from this phone's database.
      final settings = await container.read(appSettingsProvider.future);
      expect(settings.demoRig, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(
        notifier.currentBackend,
        same(demo),
        reason: 'the reload after the swap must not swap again',
      );

      await setDemo(false);
      await settle(() => notifier.currentBackend is DisconnectedBackend);
      expect(notifier.currentBackend, isA<DisconnectedBackend>());
      expect(
        (await container.read(appSettingsProvider.future)).demoRig,
        isFalse,
      );
    });

    test('a site edit while the demo rig is on moves its sky, on the same '
        'demo rig', () async {
      container.read(demoRigSelectionProvider);
      await container.read(appSettingsProvider.future);
      await setDemo(true);
      await settle(() => notifier.currentBackend is DemoBackend);
      final demo = notifier.currentBackend as DemoBackend;

      final settings = container.read(appSettingsProvider.notifier);
      await settings.setLatitude(-33);
      await settings.setLongitude(151);
      await settle(
        () => demo.debugSite == (latitudeDeg: -33.0, longitudeDeg: 151.0),
      );

      expect(notifier.currentBackend, same(demo));
      expect(demo.debugSite, (latitudeDeg: -33.0, longitudeDeg: 151.0));
      // Parked at the pole of its sky: the south pole, 33 degrees up.
      final status = await demo.getMountStatus(DemoDeviceIds.mount);
      expect(status.declination, -90);
      expect(status.altitude, closeTo(33, 1e-6));
    });

    test('a launch with the setting on starts on the demo rig', () async {
      await container.read(appSettingsProvider.future);
      await setDemo(true);
      expect(notifier.currentBackend, isA<DisconnectedBackend>());

      container.read(demoRigSelectionProvider);
      await settle(() => notifier.currentBackend is DemoBackend);
      expect(notifier.currentBackend, isA<DemoBackend>());
    });
  });
}
