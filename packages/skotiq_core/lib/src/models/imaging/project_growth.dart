import 'package:skotiq_remote_protocol/codec.dart';
import 'integration_curve.dart';

/// One point of an integrated master's multi-night growth: cumulative
/// integration time as of an observing night.
///
/// The x-axis is the observing night [date] of the last sub folded that night;
/// the y-axis is the running [cumulativeIntegrationSeconds] across every sub
/// folded on or before that night. [framesToDate] is the running accepted-frame
/// count.
class IntegrationGrowthPoint {
  /// The observing night this point covers, as a local date-only DateTime
  /// (local midnight). See [SmartProjectService.observingNightOf] for the
  /// noon-to-noon rule that assigns a capture to a night.
  final DateTime date;

  /// Running cumulative integration time (seconds) through this date.
  final double cumulativeIntegrationSeconds;

  /// Running accepted-frame count through this date.
  final int framesToDate;

  const IntegrationGrowthPoint({
    required this.date,
    required this.cumulativeIntegrationSeconds,
    required this.framesToDate,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IntegrationGrowthPoint &&
          other.date == date &&
          other.cumulativeIntegrationSeconds == cumulativeIntegrationSeconds &&
          other.framesToDate == framesToDate;

  @override
  int get hashCode =>
      Object.hash(date, cumulativeIntegrationSeconds, framesToDate);
}

/// The single best night folded into a master: the observing night whose
/// accepted subs carried the highest mean integration weight.
class BestNight {
  /// The observing night, as a local date-only DateTime (local midnight). See
  /// [SmartProjectService.observingNightOf].
  final DateTime date;

  /// Mean integration weight over the night's accepted subs.
  final double meanWeight;

  /// Number of accepted subs folded that night.
  final int frameCount;

  /// Total integration seconds contributed that night.
  final double integrationSeconds;

  const BestNight({
    required this.date,
    required this.meanWeight,
    required this.frameCount,
    required this.integrationSeconds,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BestNight &&
          other.date == date &&
          other.meanWeight == meanWeight &&
          other.frameCount == frameCount &&
          other.integrationSeconds == integrationSeconds;

  @override
  int get hashCode =>
      Object.hash(date, meanWeight, frameCount, integrationSeconds);
}

/// What the imaging host's Report tab shows beyond the night report, for a
/// linked client: the reviewed master (by id; its preview is served by id
/// too), its depth curve, and the project's growth over the nights.
class HostNightReview {
  const HostNightReview({
    this.masterId,
    this.hasPreview = false,
    this.curve,
    this.growth = const [],
    this.bestNight,
  });

  final int? masterId;

  /// The master has a preview the host can serve.
  final bool hasPreview;
  final IntegrationCurve? curve;
  final List<IntegrationGrowthPoint> growth;
  final BestNight? bestNight;

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// A night is a local date: the same calendar day on either side.
  static DateTime _readDay(Object? raw) {
    final parsed = parseInstant(raw! as String, offsetless: Offsetless.local);
    return DateTime(parsed.year, parsed.month, parsed.day);
  }

  Map<String, dynamic> toJson() => {
    if (masterId != null) 'masterId': masterId,
    'hasPreview': hasPreview,
    if (curve != null) 'curve': curve!.toJson(),
    'growth': [
      for (final p in growth)
        {
          'date': _day(p.date),
          'cumulativeIntegrationSeconds': p.cumulativeIntegrationSeconds,
          'framesToDate': p.framesToDate,
        },
    ],
    if (bestNight case final best?)
      'bestNight': {
        'date': _day(best.date),
        'meanWeight': best.meanWeight,
        'frameCount': best.frameCount,
        'integrationSeconds': best.integrationSeconds,
      },
  };

  factory HostNightReview.fromJson(Map<String, dynamic> json) {
    final curve = json['curve'];
    final best = json['bestNight'];
    return HostNightReview(
      masterId: (json['masterId'] as num?)?.toInt(),
      hasPreview: json['hasPreview'] == true,
      curve: curve is Map<String, dynamic>
          ? IntegrationCurve.fromJson(curve)
          : null,
      growth: [
        if (json['growth'] case final List rows)
          for (final p in rows.cast<Map>())
            IntegrationGrowthPoint(
              date: _readDay(p['date']),
              cumulativeIntegrationSeconds:
                  (p['cumulativeIntegrationSeconds'] as num).toDouble(),
              framesToDate: (p['framesToDate'] as num).toInt(),
            ),
      ],
      bestNight: best is Map<String, dynamic>
          ? BestNight(
              date: _readDay(best['date']),
              meanWeight: (best['meanWeight'] as num).toDouble(),
              frameCount: (best['frameCount'] as num).toInt(),
              integrationSeconds: (best['integrationSeconds'] as num)
                  .toDouble(),
            )
          : null,
    );
  }
}
