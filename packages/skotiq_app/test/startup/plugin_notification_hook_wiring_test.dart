import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/startup/app_overrides.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_plugins/skotiq_plugins.dart';
import 'package:skotiq_core/models.dart' show AppVersionInfo;

void main() {
  test('every process sends plugin alerts through the app senders', () {
    final container = ProviderContainer(
      overrides: appProviderOverrides(
        const AppVersionInfo(version: '9.6.0', buildNumber: 1),
      ),
    );
    addTearDown(container.dispose);

    final hook = container.read(pluginNotificationHookProvider);
    expect(hook, isNotNull);
    expect(hook, same(container.read(pluginNotificationSenderProvider)));
  });
}
