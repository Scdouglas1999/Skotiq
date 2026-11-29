// The display name the app gives each id in the shared device-id cases
// (test_fixtures/device_id/cases.json).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/utils.dart'
    show formatDeviceId, friendlyNameFromDeviceId;

import '../harness/fixture.dart';

void main() {
  final cases = (fixture('device_id/cases.json') as List)
      .cast<Map<String, dynamic>>();

  // simulator_names.json is written by the bridge from the names discovery
  // gives its simulators.
  final simulators = (fixture('device_id/simulator_names.json') as Map)
      .cast<String, String>();
  test('every simulator id reads as the name discovery gives it', () {
    expect(simulators, isNotEmpty);
    simulators.forEach((id, name) {
      expect(friendlyNameFromDeviceId(id), name, reason: id);
    });
  });

  for (final testCase in cases) {
    final id = testCase['id'] as String;
    test('display name of ${jsonEncode(id)}', () {
      expect(
        formatDeviceId(id),
        (testCase['dart'] as Map<String, dynamic>)['displayName'],
      );
    });
  }
}
