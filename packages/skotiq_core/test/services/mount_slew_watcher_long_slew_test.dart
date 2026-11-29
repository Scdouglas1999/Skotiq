// A manual GoTo waits as long for arrival as the native bridge waits on a
// long slew (Timeouts::long_slew); both read test_fixtures/timeouts.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/mount_slew_watcher.dart';

import '../harness/fixture.dart';

const _fixturePath = 'timeouts/long_slew.json';

void main() {
  test('the GoTo arrival timeout is the native long-slew timeout', () {
    final pinned = fixture(_fixturePath) as Map<String, dynamic>;
    expect(
      MountSlewWatcher.defaultCompletionTimeout,
      Duration(seconds: pinned['long_slew_seconds'] as int),
    );
  });
}
