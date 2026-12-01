import 'package:skotiq_core/models.dart';

extension RejectAlgorithmLabels on RejectAlgorithm {
  /// The name in pickers, readouts and settings summaries.
  String get label => switch (this) {
        RejectAlgorithm.auto => 'Auto (by sub count)',
        RejectAlgorithm.none => 'No rejection',
        RejectAlgorithm.sigmaClip => 'Sigma clip',
        RejectAlgorithm.winsorizedSigma => 'Winsorized sigma',
        RejectAlgorithm.linearFit => 'Linear fit',
        RejectAlgorithm.percentile => 'Percentile clip',
        RejectAlgorithm.minMax => 'Min/max',
        RejectAlgorithm.generalizedEsd => 'Generalized ESD',
      };

  /// The compact token in a one-line recipe summary.
  String get shortLabel => switch (this) {
        RejectAlgorithm.auto => 'auto',
        RejectAlgorithm.none => 'none',
        RejectAlgorithm.sigmaClip => 'sigma',
        RejectAlgorithm.winsorizedSigma => 'winsorized',
        RejectAlgorithm.linearFit => 'linear-fit',
        RejectAlgorithm.percentile => 'percentile',
        RejectAlgorithm.minMax => 'min/max',
        RejectAlgorithm.generalizedEsd => 'ESD',
      };
}
