// The Dart tables generated from test_fixtures/ are what the generators
// write from the committed fixtures.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/generate_interpolation_catalog.dart' as interpolation;
import '../../tool/generate_node_facts.dart' as node_facts;
import '../../tool/generate_wire_tables.dart';
import '../../tool/src/fixture_codegen.dart';

void main() {
  void expectCurrent(String path, String expected, String tool) {
    expect(
      File(path).readAsStringSync(),
      expected,
      reason:
          '$path is stale: its fixture changed. Regenerate with '
          '`dart run tool/$tool` in packages/skotiq_core.',
    );
  }

  test('the wire tables match their fixtures', () {
    for (final MapEntry(key: path, value: content)
        in generateWireTables().entries) {
      expectCurrent(path, content, 'generate_wire_tables.dart');
    }
  });

  test('the interpolation catalog matches its fixture', () {
    expectCurrent(
      interpolation.kGeneratedPath,
      interpolation.generateInterpolationCatalog(
        File(interpolation.kFixturePath).readAsStringSync(),
      ),
      'generate_interpolation_catalog.dart',
    );
  });

  test('the native step facts match their fixture', () {
    expectCurrent(
      node_facts.kGeneratedPath,
      node_facts.generateNodeFacts(
        File(node_facts.kFixturePath).readAsStringSync(),
      ),
      'generate_node_facts.dart',
    );
  });

  test('wire words become Dart names', () {
    expect(dartName('PlateSolvingAndCentering'), 'plateSolvingAndCentering');
    expect(dartName('hot_pixel_or_cosmic'), 'hotPixelOrCosmic');
    expect(dartName('written'), 'written');
    expect(dartString(r"it's $5 \ day"), r"'it\'s \$5 \\ day'");
  });
}
