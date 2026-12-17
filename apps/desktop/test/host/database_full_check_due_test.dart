import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_desktop/host/host_steps.dart';

void main() {
  // The field night of 2026-12-16: the full check passed at 21:41:05, the
  // update restarted the app, and it read the 360 MB database again from
  // 21:41:22 to 21:41:31.
  final passed = DateTime(2026, 12, 16, 21, 41, 5);
  final restart = DateTime(2026, 12, 16, 21, 41, 22);

  test('runs at every start while the skip is zero', () {
    expect(
      databaseFullCheckDue(
        lastOk: passed,
        now: restart,
        skippedWithin: Duration.zero,
      ),
      isTrue,
    );
  });

  test('skips a start soon after one passed, and runs once it is old', () {
    const day = Duration(hours: 24);
    expect(
      databaseFullCheckDue(lastOk: passed, now: restart, skippedWithin: day),
      isFalse,
    );
    expect(
      databaseFullCheckDue(
        lastOk: passed,
        now: passed.add(day),
        skippedWithin: day,
      ),
      isTrue,
    );
  });

  test('runs when none passed, or the clock went back', () {
    const day = Duration(hours: 24);
    expect(
      databaseFullCheckDue(lastOk: null, now: restart, skippedWithin: day),
      isTrue,
    );
    expect(
      databaseFullCheckDue(lastOk: restart, now: passed, skippedWithin: day),
      isTrue,
    );
  });
}
