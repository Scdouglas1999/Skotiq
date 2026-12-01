// The guide RMS every screen shows is the one PHD2 shows under its graph for
// the same steps. The cases and PHD2's numbers are shared with the Rust
// client's test (test_fixtures/guide_rms/phd2_graph_window.json); each PHD2
// event is fed as the GuidingEvent the bridge publishes for it.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';

import '../harness/event_wire.dart';
import '../harness/fixture.dart';

class _MockNetworkBackend extends Mock implements NetworkBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

/// The GuidingEvent the bridge publishes for a PHD2 event line, or null for
/// one it does not forward to the stats.
bridge.GuidingEvent? _published(Map<String, Object?> line) {
  double number(String key) => (line[key]! as num).toDouble();
  return switch (line['Event']) {
    'GuideStep' => bridge.GuidingEvent.correction(
      ra: number('RADistanceRaw'),
      dec: number('DECDistanceRaw'),
      raRaw: number('RADistanceRaw'),
      decRaw: number('DECDistanceRaw'),
    ),
    'GuidingDithered' => const bridge.GuidingEvent.ditherStarted(pixels: 3),
    'SettleBegin' || 'Settling' => const bridge.GuidingEvent.settling(),
    'SettleDone' => const bridge.GuidingEvent.settled(),
    'StartGuiding' => const bridge.GuidingEvent.guidingStarted(),
    'GuidingStopped' => const bridge.GuidingEvent.guidingStopped(),
    _ => null,
  };
}

void main() {
  final doc = fixture('guide_rms/phd2_graph_window.json')! as Map;
  for (final rawCase in doc['cases'] as List) {
    final testCase = rawCase as Map;
    test('${testCase['name']}', () async {
      final events = StreamController<SkotiqEvent>.broadcast();
      addTearDown(events.close);
      final backend = _MockNetworkBackend();
      when(() => backend.eventStream).thenAnswer((_) => events.stream);
      final container = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          loggingServiceProvider.overrideWithValue(LoggingService()),
        ],
      );
      addTearDown(container.dispose);
      container.read(guideStatsProvider);

      for (final line in testCase['lines'] as List) {
        final event = _published((line as Map).cast<String, Object?>());
        if (event == null) continue;
        events.add(
          wireEventOver(EventPath.ffi, bridge.EventPayload.guiding(event)),
        );
      }
      await Future<void>.delayed(Duration.zero);

      final stats = container.read(guideStatsProvider);
      final expected = testCase['expected'] as Map;
      expect(stats.rmsRa, closeTo(expected['raPx'] as num, 1e-5));
      expect(stats.rmsDec, closeTo(expected['decPx'] as num, 1e-5));
      expect(stats.rmsTotal, closeTo(expected['totalPx'] as num, 1e-5));
    });
  }
}
