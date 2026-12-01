// A process reads its time zone once, from TZ, when it starts; a test cannot
// change it. Tests whose subject is how a time without an offset is read only
// tell two readings apart off UTC, which is where CI runs, so they run in a
// child `flutter test` with TZ set.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The zone [testsInTimeZone] runs in: nine hours from UTC all year.
const String kTestTimeZone = 'Asia/Tokyo';

/// Declares the tests [body] declares, run in [kTestTimeZone].
///
/// In any other zone this declares one test that runs [testFile] (relative to
/// the package) again with TZ set, and passes when every test of that run
/// passes. In the zone, a first test checks the clock is off UTC.
void testsInTimeZone(String testFile, void Function() body) {
  if (Platform.environment['TZ'] == kTestTimeZone) {
    test('the clock reads $kTestTimeZone', () {
      expect(
        DateTime.utc(2026, 11, 12).toLocal().timeZoneOffset,
        const Duration(hours: 9),
      );
    });
    body();
    return;
  }
  test('in $kTestTimeZone', () async {
    final result = await Process.run(
      'flutter',
      ['test', '--no-pub', '--reporter', 'expanded', testFile],
      environment: {'TZ': kTestTimeZone},
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect('${result.stdout}', contains('the clock reads $kTestTimeZone'));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
