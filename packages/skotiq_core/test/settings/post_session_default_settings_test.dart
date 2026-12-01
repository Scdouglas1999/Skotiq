import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/src/providers/host_settings/settings_key_scope.dart';

void main() {
  test('the saved integration default keeps its row and lives on the host', () {
    const setting = StoreSettings.postSessionDefaultSettings;
    expect(setting.key, 'post_session.default_settings');
    expect(setting.sync, SettingSync.hostStore);
    expect(isDeviceLocalSettingKey(setting.key), isFalse);
    expect(setting.valueIn(const {}), '');
    const stored = '{"rejectionAlgorithm":"winsorized"}';
    expect(
      setting.valueIn(const {'post_session.default_settings': stored}),
      stored,
    );
  });
}
