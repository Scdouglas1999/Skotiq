import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  test('the host stack summary carries the settings the host stacks with', () {
    const host = LiveStackingConfig(
      sigmaClipThreshold: 3.25,
      maxHfrPx: 4.0,
      separateByFilter: false,
      framing: LiveStackFraming.reference,
      sensorMode: SensorMode.osc,
      bayerPattern: 'GRBG',
    );
    final summary = LiveStackSummary.of(
      const LiveStackingState(
        status: LiveStackingStatus.running,
        isArmed: true,
        config: host,
      ),
    )!;
    final read = LiveStackSummary.fromJson(
      jsonDecode(jsonEncode(summary.toJson())) as Map<String, dynamic>,
    );
    expect(read.config.toWireJson(), host.toWireJson());
  });

  test(
    'missing framing defaults to intersection and old previews cover their reference',
    () {
      const c = LiveStackingConfig();
      final wire = c.toWireJson()..remove('framing');
      final summary = LiveStackSummary.fromJson({
        'armed': true,
        'slots': [
          {
            'filterKey': 'B',
            'stats': const LiveStackingStats().toJson(),
            'width': 7,
            'height': 4,
            'channels': 1,
            'revision': 2,
          },
        ],
        'config': wire,
      });
      expect(summary.config.framing, LiveStackFraming.intersection);
      expect(summary.slots.single.originX, 0);
      expect(summary.slots.single.referenceWidth, 7);
    },
  );

  test('a summary without the host settings is refused', () {
    expect(
      () => LiveStackSummary.fromJson({'armed': true, 'slots': <Object?>[]}),
      throwsFormatException,
    );
  });
}
