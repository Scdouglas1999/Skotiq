// Small statistics and readings shared by the session providers.

import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/utils.dart' show SampleStats;

/// The fewest values a night median is taken over. One or two frames make a
/// "median" that is just the frame being compared, so the delta says nothing.
const int kNightMedianMinSamples = 3;

/// The median of [values], or null with fewer than [kNightMedianMinSamples].
double? nightMedian(Iterable<double?> values) {
  final samples = <double>[
    for (final v in values)
      if (v != null && v.isFinite) v,
  ];
  if (samples.length < kNightMedianMinSamples) return null;
  return SampleStats.median(samples);
}

/// Whether [state] is an explicit, live connection.
bool nightConnected(DeviceConnectionState state) =>
    state == DeviceConnectionState.connected;
