import 'package:skotiq_astro/filters.dart';
import 'package:test/test.dart';

import '../../../skotiq_core/test/harness/fixture.dart';

void main() {
  Map<String, dynamic> pinned() =>
      fixture('filter_matching_cases.json') as Map<String, dynamic>;

  // The native rule (`frame/src/filter_name.rs`) is tested against the same
  // file.
  test('a filter name stands for the bands it names', () {
    final cases = (pinned()['bands'] as List).cast<Map<String, dynamic>>();
    expect(cases, isNotEmpty);
    for (final c in cases) {
      final name = c['name'] as String;
      expect(
        filterBands(name).toList()..sort(),
        (c['bands'] as List).cast<String>(),
        reason: '"$name"',
      );
    }
  });

  test('the matcher gives the slot the native wheel gives', () {
    final cases = (pinned()['slots'] as List).cast<Map<String, dynamic>>();
    expect(cases, isNotEmpty);
    for (final c in cases) {
      final names = (c['names'] as List).cast<String>();
      final requested = c['requested'] as String;
      final reason = '"$requested" in $names';
      expect(matchingFilterIndex(requested, names), c['index'], reason: reason);
      expect(
        isAmbiguousFilter(requested, names),
        c['ambiguous'] ?? false,
        reason: reason,
      );
    }
  });

  test('records are the same filter only when they name the same bands', () {
    expect(sameFilter('Ha', 'Ha 7nm'), isTrue);
    expect(sameFilter('Lum', 'L'), isTrue);
    expect(sameFilter('', '  '), isTrue);
    expect(sameFilter('R', 'UV/IR Cut'), isFalse);
    expect(sameFilter('L', 'L-Pro'), isFalse);
    expect(sameFilter('Ha', 'Ha/OIII'), isFalse);
    expect(sameFilter('', 'L'), isFalse);
  });

  test('one physical filter: same bands, bandwidth and product', () {
    expect(filterBandwidthNm('Baader Ha 3nm'), 3);
    expect(filterBandwidthNm('OIII-6.5nm'), 6.5);
    expect(filterBandwidthNm('Ha 3 nm'), 3);
    expect(filterBandwidthNm('Ha7nm'), 7);
    expect(filterBandwidthNm('O37nm'), 7);
    expect(filterBandwidthNm('Ha'), isNull);
    expect(filterBandwidthNm('L'), isNull);
    expect(sameFilterAndBandwidth('Ha 3nm', 'Ha 7nm'), isFalse);
    expect(sameFilterAndBandwidth('Ha 3nm', 'H-alpha 3nm'), isTrue);
    expect(sameFilterAndBandwidth('Ha7nm', 'Ha 7 nm'), isTrue);
    expect(sameFilterAndBandwidth('Ha', 'Ha 7nm'), isFalse);
    expect(sameFilterAndBandwidth('H-alpha', 'ha'), isTrue);
    expect(sameFilterAndBandwidth('Ha 7nm', 'OIII 7nm'), isFalse);
    expect(sameFilterAndBandwidth('', ''), isTrue);
    expect(sameFilterAndBandwidth('', 'L'), isFalse);
    expect(sameFilterAndBandwidth(null, ''), isTrue);
    expect(sameFilterAndBandwidth(null, 'Ha'), isFalse);
    expect(sameFilterAndBandwidth('Optolong L-eXtreme', 'L-Ultimate'), isFalse);
    expect(sameFilterAndBandwidth('L-eXtreme', 'Optolong L-Extreme'), isTrue);
    expect(sameFilterAndBandwidth('L-eXtreme', 'Ha/OIII'), isFalse);
  });

  test('a snippet filter lands on the profile slot the run would use', () {
    expect(matchingFilterIndex('Luminance', ['Lum', 'R']), 0);
    expect(matchingFilterIndex('Ha', ['L', 'Ha 7nm']), 1);
    expect(matchingFilterIndex('Nitrogen', ['L', 'NII']), 1);
    expect(matchingFilterIndex('Nitrogen', ['L', 'Ha']), isNull);
  });

  test('filters sort by band, every spelling with its band', () {
    final names = ['SII', 'Custom', 'H-alpha', 'b', 'Lum', 'OIII', 'Red', 'G']
      ..sort(compareFilterNames);
    expect(names, ['Lum', 'Red', 'G', 'b', 'H-alpha', 'OIII', 'SII', 'Custom']);
    expect(filterRank('Baader Ha 7nm'), filterRank('Ha'));
    expect(filterRank('L-eXtreme'), filterRank('Custom'));
    expect((['beta', 'Alpha']..sort(compareFilterNames)), ['Alpha', 'beta']);
  });
}
