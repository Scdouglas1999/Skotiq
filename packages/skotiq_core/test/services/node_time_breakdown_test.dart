// A step's timing card prints the inputs the estimate used, and a step left
// at a default reads the value the native run uses.

import 'package:flutter_test/flutter_test.dart';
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
}
