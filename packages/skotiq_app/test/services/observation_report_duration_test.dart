// The observation report's Duration row follows the History list's rule for a
// session: a session left open (the app was killed mid-run) is not "now minus
// its start", which reads a day or more the next morning.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/observation_report_service.dart';
import 'package:skotiq_core/database.dart';

ImagingSession _session({DateTime? end}) => ImagingSession(
      id: 7,
      name: 'Night: M31',
      startTime: DateTime.utc(2026, 11, 14, 21),
      endTime: end,
      totalExposures: 40,
      successfulExposures: 40,
      failedExposures: 0,
      totalIntegrationSecs: 7200,
      autofocusCount: 1,
      status: 'running',
    );

void main() {
  final nextDay = DateTime.utc(2026, 11, 15, 16);

  test('a closed session reads its real span', () {
    expect(
      reportDuration(
        _session(end: DateTime.utc(2026, 11, 15, 2, 30)),
        isLive: false,
        now: nextDay,
      ),
      '5h 30m',
    );
  });

  test('a session left open reads up to its last frame, and says so', () {
    expect(
      reportDuration(
        _session(),
        isLive: false,
        lastFrameAt: DateTime.utc(2026, 11, 15, 1, 10),
        now: nextDay,
      ),
      '4h 10m (to last frame)',
    );
  });

  test('a session left open with no frame has no duration to give', () {
    expect(
      reportDuration(_session(), isLive: false, now: nextDay),
      'Not known (never closed)',
    );
  });

  test('the session running now reads its time so far', () {
    expect(
      reportDuration(
        _session(),
        isLive: true,
        lastFrameAt: DateTime.utc(2026, 11, 14, 22),
        now: DateTime.utc(2026, 11, 14, 22, 15),
      ),
      '1h 15m (so far)',
    );
  });
}
