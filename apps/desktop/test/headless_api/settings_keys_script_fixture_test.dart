// The dashboard's node tests load the settings key script the host serves as
// `js/settings-keys.js` from a committed copy. This keeps that copy equal to
// what the host serves, and every key the dashboard reads declared. Regenerate
// with:
//
//     SKOTIQ_REGENERATE=1 flutter test test/headless_api/settings_keys_script_fixture_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/settings.dart' show settingsKeysJavaScript;

void main() {
  test('the node tests load the settings keys the host serves', () {
    final fixture = File('web_dashboard/test/fixtures/settings-keys.js');
    final served = settingsKeysJavaScript();
    if (Platform.environment['SKOTIQ_REGENERATE'] == '1') {
      fixture.writeAsStringSync(served);
    }
    expect(
      fixture.readAsStringSync(),
      served,
      reason: 'run with SKOTIQ_REGENERATE=1 to refresh the fixture',
    );
  });

  test('every setting the dashboard reads is in the settings table', () {
    final served = settingsKeysJavaScript();
    final app = File('web_dashboard/js/app.js').readAsStringSync();
    final read = RegExp(
      r"setting\('(\w+)'\)",
    ).allMatches(app).map((m) => m.group(1)!).toList();
    expect(read, isNotEmpty);
    for (final field in read) {
      expect(served, contains('"$field":'), reason: '$field is read by app.js');
    }
  });
}
