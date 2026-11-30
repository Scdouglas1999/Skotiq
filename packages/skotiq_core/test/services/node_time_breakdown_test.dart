// A step's timing card prints the inputs the estimate used, and a step left
// at a default reads the value the native run uses.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

void main() {
  const estimator = SequenceTimeEstimator();

  String? row(SequenceNode node, String label) => estimator
      .breakdown(node)
      ?.firstWhere((input) => input.label == label)
      .value;

  test(
    'a script with no timeout is shown and estimated at the run default',
    () {
      final script = ScriptNode();
      expect(nativeScriptTimeoutSecs, 300);
      expect(row(script, 'Timeout'), '${nativeScriptTimeoutSecs}s');
      expect(
        estimator.nodeDuration(script),
        const Duration(seconds: nativeScriptTimeoutSecs),
      );
    },
  );

  test(
    'a dither that sets no settle time shows the time the estimate counts',
    () {
      final dither = DitherNode(settleTime: 0);
      final counted = estimator.overhead.ditherSecs;
      expect(estimator.nodeDuration(dither).inMilliseconds, counted * 1000);
      expect(row(dither, 'Settle time'), 'None set');
      expect(row(dither, 'Counted'), '${QuantityFormat.trimmed(counted)}s');
      expect(row(DitherNode(settleTime: 10), 'Settle time'), '10s');
    },
  );

  test('a plugin step with no timeout is shown at the run default', () {
    PluginInstructionNode plugin(int? secs) => PluginInstructionNode(
      pluginId: 'p',
      nodeTypeId: 'n',
      timeoutSecs: secs,
    );
    expect(nativePluginTimeoutSecs, 600);
    expect(plugin(null).effectiveTimeoutSecs, nativePluginTimeoutSecs);
    expect(plugin(0).effectiveTimeoutSecs, nativePluginTimeoutSecs);
    expect(plugin(90).effectiveTimeoutSecs, 90);
    // The estimate bounds a plugin step by a timeout it sets, not the default.
    expect(estimator.nodeDuration(plugin(null)), Duration.zero);
  });

  test('a cooling step with no time of its own shows the estimate\'s time', () {
    const slow = SequenceTimeEstimator(
      overhead: SequenceOverheadConfig(coolingSecs: 1200),
    );
    final cool = CoolCameraNode(durationMins: null);
    expect(slow.nodeDuration(cool), const Duration(minutes: 20));
    expect(slow.breakdown(cool)!.single, (
      label: 'Max cooling time',
      value: '20m',
    ));
  });
}
