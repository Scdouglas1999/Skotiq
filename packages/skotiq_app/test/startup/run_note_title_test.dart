// The post-run journal note is titled with the time on the operator's clock:
// a site clock set to another zone than this machine's names the site's time.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/startup/run_end_reports.dart';
import 'package:skotiq_core/providers.dart';

/// A site clock five hours ahead of UTC, stopped at [at].
class _StoppedSiteClock extends FixedOffsetClock {
  const _StoppedSiteClock(this.at)
      : super(utcOffset: const Duration(hours: 5), label: 'UTC+05:00');

  final DateTime at;

  @override
  DateTime nowUtc() => at;
}

void main() {
  test('the run note title names the time on the site clock', () {
    final clock = _StoppedSiteClock(DateTime.utc(2026, 11, 15, 18, 47, 12));
    expect(runNoteTitle(clock), 'Run on 2026-11-15 23:47');
  });
}
