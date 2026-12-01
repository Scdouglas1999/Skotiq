import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart' show RunConfigSync;
import 'package:skotiq_core/src/models/settings/app_settings.dart';
import 'package:skotiq_core/src/models/weather/weather_safety_state.dart';

import '../../harness/fixture.dart';

/// The no-data fail-mode table is the sequencer's
/// (`safety_fail_mode_no_data_resolution`), pinned in
/// `wire_words/safety_no_data_resolution.json` by the sequencer's
/// `safety_fail_mode_no_data_resolution_truth_table`.
void main() {
  test('every fail mode resolves missing data as the sequencer does', () {
    final pinned = fixture('wire_words/safety_no_data_resolution.json') as Map;
    expect(
      {
        for (final mode in SafetyFailMode.values)
          RunConfigSync.safetyFailModeWire(mode): noDataFailModeResolution(
            mode,
          ).name,
      },
      {
        for (final MapEntry(:key, :value) in pinned.entries)
          key: (value as String).toLowerCase(),
      },
    );
  });

  group('no-data resolution drives the pushed verdict (safety-monotone)', () {
    // Pins the link between the shared resolution and the executor-facing
    // verdict semantics documented in weather_safety_provider.dart: only the
    // `unsafe` resolution asserts UNSAFE to the executor; the permissive
    // resolutions (`safe` / `preserve`) ABSTAIN (push None) so a permissive
    // policy can never gag a hardware-unsafe device. The Rust side mirrors this:
    // `safe` => weather_safe=true (does not OR-in unsafe), `preserve` => no
    // change. Both are non-asserting on the verdict channel.
    bool? verdictForResolution(NoDataResolution resolution) {
      switch (resolution) {
        case NoDataResolution.unsafe:
          return true;
        case NoDataResolution.safe:
        case NoDataResolution.preserve:
          return null;
      }
    }

    test('only failClosed asserts UNSAFE on the verdict channel', () {
      expect(
        verdictForResolution(
          noDataFailModeResolution(SafetyFailMode.failClosed),
        ),
        isTrue,
      );
    });

    test('failOpen and warnOnly ABSTAIN (push null), never assert SAFE', () {
      expect(
        verdictForResolution(noDataFailModeResolution(SafetyFailMode.failOpen)),
        isNull,
      );
      expect(
        verdictForResolution(noDataFailModeResolution(SafetyFailMode.warnOnly)),
        isNull,
      );
    });
  });
}
