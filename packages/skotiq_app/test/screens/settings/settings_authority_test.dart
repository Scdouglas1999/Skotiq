import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/settings_authority.dart';
import 'package:skotiq_core/backend.dart' show DemoBackend;
import 'package:skotiq_core/providers.dart';

import '../../harness/harness.dart';

SettingsAuthority _authority({required bool linked, required bool client}) {
  final container = ProviderContainer(
    overrides: [
      isRemoteModeProvider.overrideWithValue(linked),
      isRemoteClientProvider.overrideWithValue(client),
    ],
  );
  addTearDown(container.dispose);
  return container.read(settingsAuthorityProvider);
}

void main() {
  test('the authority answers both remote flags as they read', () {
    final thisDevice = _authority(linked: false, client: false);
    expect(thisDevice, SettingsAuthority.thisDevice);
    expect((thisDevice.isLinked, thisDevice.isClient), (false, false));

    final host = _authority(linked: true, client: true);
    expect(host, SettingsAuthority.host);
    expect((host.isLinked, host.isClient), (true, true));
  });

  test('a client launch that is not linked reaches no host', () {
    final unreachable = _authority(linked: false, client: true);
    expect(unreachable, SettingsAuthority.unreachable);
    expect((unreachable.isLinked, unreachable.isClient), (false, true));
  });

  test('the phone demo rig is its own authority, not an unreachable host', () {
    final demo = DemoBackend(latitudeDeg: 40, longitudeDeg: -105);
    addTearDown(demo.dispose);
    final container = ProviderContainer(
      overrides: [
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        backendProvider.overrideWith((ref) => TestBackendNotifier(ref, demo)),
      ],
    );
    addTearDown(container.dispose);

    final authority = container.read(settingsAuthorityProvider);
    expect(authority, SettingsAuthority.demo);
    expect((authority.isLinked, authority.isClient), (false, true));
  });
}
