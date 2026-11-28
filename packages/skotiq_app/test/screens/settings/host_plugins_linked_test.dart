// A linked phone turns the imaging host's plugins on or off on the host,
// with an admin link only.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/integrations_settings.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_plugins/skotiq_plugins.dart';
import 'package:skotiq_remote_protocol/wire.dart' show RemotePluginManifest;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';

class _MockNetworkBackend extends Mock implements NetworkBackend {}

class _HostStore extends Mock implements HostRigSettings {
  _HostStore({required this.adminAccess});

  final bool adminAccess;

  @override
  Future<HostSettingsRows> getSettingsStore() async =>
      HostSettingsRows(const {}, adminAccess: adminAccess);
}

/// The host's plugin routes.
class _HostPlugins extends Mock implements HostPlugins {
  final enabled = <String, bool>{'discord': true, 'pushover': false};
  final calls = <String>[];

  RemotePluginManifest _row(String id) => RemotePluginManifest(
        id: id,
        name: id == 'discord' ? 'Discord webhook' : 'Pushover',
        version: '1.0.0',
        enabled: enabled[id]!,
        signed: false,
        signatureValid: false,
        source: 'bundled',
        runtimeLoaded: true,
        canEnable: true,
      );

  @override
  Future<List<RemotePluginManifest>> listPlugins() async {
    calls.add('list');
    return [
      _row('discord'),
      _row('pushover'),
      const RemotePluginManifest(
        id: 'old-archive',
        name: 'Old archive',
        version: '0.1.0',
        enabled: false,
        signed: false,
        signatureValid: false,
      ),
    ];
  }

  @override
  Future<RemotePluginManifest> enablePlugin(String pluginId) async {
    calls.add('enable $pluginId');
    enabled[pluginId] = true;
    return _row(pluginId);
  }

  @override
  Future<RemotePluginManifest> disablePlugin(String pluginId) async {
    calls.add('disable $pluginId');
    enabled[pluginId] = false;
    return _row(pluginId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_HostPlugins> pumpLinked(
    WidgetTester tester, {
    required bool adminAccess,
  }) async {
    final remote = _MockNetworkBackend();
    when(() => remote.eventStream).thenAnswer((_) => const Stream.empty());
    final store = HostSettingsStore(
      _HostStore(adminAccess: adminAccess),
      () => const Stream.empty(),
    );
    addTearDown(store.dispose);
    final plugins = _HostPlugins();
    await pumpAppScreen(
      tester,
      const IntegrationsSettings(),
      size: const Size(1200, 1600),
      settle: false,
      extraOverrides: [
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith((ref) => TestBackendNotifier(ref, remote)),
        hostSettingsStoreProvider.overrideWithValue(store),
        linkedHostPluginsProvider.overrideWithValue(plugins),
        pluginRegistrationProvider.overrideWith(
          (ref) => throw StateError('a client registers no local plugins'),
        ),
      ],
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return plugins;
  }

  Finder switchOf(String name) => find.descendant(
        of: find.ancestor(
            of: find.text(name), matching: find.byType(SettingRow)),
        matching: find.byType(SkotiqSwitch),
      );

  testWidgets('an admin-linked phone turns a host plugin on and off', (
    tester,
  ) async {
    final plugins = await pumpLinked(tester, adminAccess: true);

    expect(find.text('Managed on the imaging host'), findsNothing);
    expect(
        tester.widget<SkotiqSwitch>(switchOf('Discord webhook')).value, true);
    expect(tester.widget<SkotiqSwitch>(switchOf('Pushover')).value, false);
    expect(
      find.text('Old archive'),
      findsNothing,
      reason: 'an archive an older build left cannot run',
    );

    await tester.tap(switchOf('Pushover'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(plugins.calls, contains('enable pushover'));
    expect(tester.widget<SkotiqSwitch>(switchOf('Pushover')).value, true);

    await tester.tap(switchOf('Discord webhook'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(plugins.calls, contains('disable discord'));
    expect(
      tester.widget<SkotiqSwitch>(switchOf('Discord webhook')).value,
      false,
    );
  });

  testWidgets('a control-linked phone is told it takes an admin link', (
    tester,
  ) async {
    final plugins = await pumpLinked(tester, adminAccess: false);

    expect(find.text('Turning plugins on or off'), findsOneWidget);
    expect(find.byKey(const ValueKey('adminOnly.notice')), findsOneWidget);
    expect(find.byType(SkotiqSwitch), findsNothing);
    expect(plugins.calls, isEmpty);
  });
}
