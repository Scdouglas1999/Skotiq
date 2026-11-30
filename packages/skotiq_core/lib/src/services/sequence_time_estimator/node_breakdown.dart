part of '../sequence_time_estimator.dart';

/// One input that sets a step's time, as the step's timing card lists it.
typedef NodeTimeInput = ({String label, String value});

extension _SequenceTimeEstimatorNodeBreakdown on SequenceTimeEstimator {
  List<NodeTimeInput>? _breakdown(SequenceNode node) {
    String seconds(double value) => '${QuantityFormat.trimmed(value)}s';
    final download = overhead.downloadOverheadPerExposureSecs;
    return switch (node) {
      ExposureNode() => [
        (
          label: 'Exposures',
          value:
              '${node.count} x ${QuantityFormat.exposure(node.durationSecs, space: false)}',
        ),
        (
          label: 'Download overhead',
          value: '~${(node.count * download).toStringAsFixed(0)}s',
        ),
      ],
      AutofocusNode() => () {
        final run = AutofocusRun.ofNode(autofocus, node);
        return <NodeTimeInput>[
          (label: 'Focuser positions', value: '${run.points}'),
          (
            label: 'At each',
            value:
                '${run.exposuresPerPoint} x ${seconds(run.exposureSecs)}'
                ' after ${seconds(run.focuserSettleSecs)} settle',
          ),
          (
            label: 'Download overhead',
            value: '~${seconds(run.points * run.exposuresPerPoint * download)}',
          ),
          (
            label: 'Source',
            value: node.useSettingsDefaults
                ? 'Autofocus settings'
                : 'This step',
          ),
        ];
      }(),
      DelayNode() => [
        (
          label: 'Delay',
          value: DurationFormat.of(
            Duration(milliseconds: (node.seconds * 1000).round()),
            style: DurationStyle.short,
          ),
        ),
      ],
      WaitTimeNode() => switch ((node.waitUntil, node.waitForTwilight)) {
        (final DateTime until, _) => [(label: 'Wait until', value: _hm(until))],
        (null, final TwilightType twilight) => [
          (
            label: 'Wait for',
            value: switch (twilight) {
              TwilightType.civil => 'Civil twilight',
              TwilightType.nautical => 'Nautical twilight',
              TwilightType.astronomical => 'Astronomical twilight',
            },
          ),
        ],
        (null, null) => null,
      },
      CenterNode() => [(label: 'Max attempts', value: '${node.maxAttempts}')],
      MeridianFlipNode() => [
        (label: 'Auto-center', value: node.autoCenter ? 'Yes' : 'No'),
        (label: 'Settle time', value: '${node.settleTime.toStringAsFixed(0)}s'),
      ],
      CoolCameraNode() => [
        (
          label: 'Max cooling time',
          value:
              '${(node.durationMins ?? _defaultCoolingMins).toStringAsFixed(0)}m',
        ),
      ],
      WarmCameraNode() => [
        (label: 'Warming rate', value: '${node.ratePerMin}C/min'),
        (label: 'Target temp', value: '${node.targetTemp.toStringAsFixed(1)}C'),
      ],
      // A dither that sets no settle time is counted at the Sequencer's
      // dither time.
      DitherNode() when node.settleTime <= 0 => [
        (label: 'Settle time', value: 'None set'),
        (label: 'Counted', value: seconds(overhead.ditherSecs)),
      ],
      DitherNode() => [
        (label: 'Settle time', value: '${node.settleTime.toStringAsFixed(0)}s'),
      ],
      StartGuidingNode() => [
        (
          label: 'Settle timeout',
          value: '${node.settleTimeout.toStringAsFixed(0)}s',
        ),
      ],
      PolarAlignmentNode() => const [
        (label: 'Note', value: '3 plate solves + adjustment'),
      ],
      ScriptNode() => [
        (label: 'Timeout', value: '${node.effectiveTimeoutSecs}s'),
      ],
      SciencePhotometryNode() => [
        (
          label: 'Frames',
          value:
              '${node.count} x ${QuantityFormat.exposure(node.exposureSecs, space: false)}',
        ),
        (label: 'Filter', value: node.filter),
        (
          label: 'Download overhead',
          value: '~${(node.count * download).toStringAsFixed(0)}s',
        ),
      ],
      _ => null,
    };
  }
}
