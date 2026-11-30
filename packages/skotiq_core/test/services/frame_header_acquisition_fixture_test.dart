import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/frame_header.dart';

import '../harness/fixture.dart';

/// What [header]'s acquisition getters read, by the fixture's names; numbers
/// as doubles.
Map<String, Object> _reads(FrameHeader header) => {
  'instrument': ?header.instrument,
  'filter': ?header.filter,
  'exposureSeconds': ?header.exposureSeconds,
  'setPointC': ?header.setPointC,
  'sensorTempC': ?header.sensorTempC,
  'readMode': ?header.readMode,
  'gain': ?header.gain?.toDouble(),
  'offset': ?header.offset?.toDouble(),
  'binX': ?header.binX?.toDouble(),
  'binY': ?header.binY?.toDouble(),
};

void main() {
  // Rust's skotiq_imaging::acquisition() reads the same cases
  // (imaging/tests/acquisition_cards_fixture.rs).
  final cases =
      (fixture('acquisition_cards/cases.json')! as Map)['cases'] as List;

  test('the shared fixture has cases', () => expect(cases, isNotEmpty));

  for (final raw in cases) {
    final entry = raw as Map<String, Object?>;
    test('FrameHeader reads "${entry['name']}" as Rust does', () {
      final cards = (entry['cards']! as Map).cast<String, Object>();
      final expected = {
        for (final MapEntry(:key, :value)
            in (entry['reads']! as Map<String, Object?>).entries)
          key: value is num ? value.toDouble() : value!,
      };
      expect(_reads(FrameHeader(cards)), expected);
    });
  }
}
