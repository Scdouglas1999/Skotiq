// The web pages' node tests load the route script the host serves as
// `js/routes.js` from a committed copy. This keeps that copy equal to what the
// host serves. Regenerate with:
//
//     SKOTIQ_REGENERATE=1 flutter test test/headless_api/routes_script_fixture_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire.dart' show apiRoutesJavaScript;

void main() {
  test('the node tests load the routes the host serves', () {
    final fixture = File('web_dashboard/test/fixtures/routes.js');
    final served = apiRoutesJavaScript();
    if (Platform.environment['SKOTIQ_REGENERATE'] == '1') {
      fixture.writeAsStringSync(served);
    }
    expect(
      fixture.readAsStringSync(),
      served,
      reason: 'run with SKOTIQ_REGENERATE=1 to refresh the fixture',
    );
  });
}
