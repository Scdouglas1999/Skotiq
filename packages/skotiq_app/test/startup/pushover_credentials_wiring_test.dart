import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/startup/app_overrides.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_plugins/skotiq_plugins.dart';
import 'package:skotiq_core/models.dart' show AppVersionInfo;

void main() {
  test(
      'every process gives the Pushover plugin the notification settings '
      'credentials', () {
    final container = ProviderContainer(
      overrides: appProviderOverrides(
        const AppVersionInfo(version: '9.6.0', buildNumber: 1),
      ),
    );
    addTearDown(container.dispose);

    final store = container.read(pushoverCredentialStoreProvider);
    expect(store, isNotNull);
    expect(store, same(container.read(pushoverPluginCredentialStoreProvider)));
  });
}
