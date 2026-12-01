import '../database.dart' show DbCapturedImage;
import 'frame_type_record.dart';
import 'integration_by_filter.dart';

/// A session's night as its frames tell it: the light frames the grader kept
/// and rejected, the integration they add up to, and their mean HFR and guide
/// RMS. The session report and the session export both read it, so the two
/// agree for the same frames whatever the session's running counters say.
class SessionSummary {
  const SessionSummary({
    required this.lights,
    required this.accepted,
    required this.integrationSecs,
    required this.meanHfr,
    required this.hfrFrames,
    required this.meanGuidingRms,
    required this.guidingRmsFrames,
  });

  factory SessionSummary.of(Iterable<DbCapturedImage> frames) {
    var lights = 0;
    final kept = <DbCapturedImage>[];
    for (final frame in frames) {
      if (!frame.isLight) continue;
      lights++;
      if (frame.isAccepted) kept.add(frame);
    }
    final hfr = [
      for (final f in kept)
        if (f.hfr case final v? when v.isFinite) v,
    ];
    final rms = [
      for (final f in kept)
        if (f.guidingRmsTotal case final v? when v.isFinite) v,
    ];
    double? mean(List<double> values) =>
        values.isEmpty ? null : values.reduce((a, b) => a + b) / values.length;
    return SessionSummary(
      lights: lights,
      accepted: kept.length,
      integrationSecs: acceptedIntegrationSecs(kept),
      meanHfr: mean(hfr),
      hfrFrames: hfr.length,
      meanGuidingRms: mean(rms),
      guidingRmsFrames: rms.length,
    );
  }

  /// Light frames on record.
  final int lights;

  /// Light frames the grader kept.
  final int accepted;

  /// Exposure seconds of the kept light frames.
  final double integrationSecs;

  /// Mean HFR of the kept light frames that measured one; null when none did.
  final double? meanHfr;
  final int hfrFrames;

  /// Mean guide RMS (total) of the kept light frames that recorded one.
  final double? meanGuidingRms;
  final int guidingRmsFrames;

  /// Light frames the grader rejected.
  int get rejected => lights - accepted;

  /// Percentage kept, or null when there is no light frame to have an opinion
  /// about: never 0.0 or 100.0 over an empty population.
  double? get keptPercent => lights == 0 ? null : accepted / lights * 100.0;
}
