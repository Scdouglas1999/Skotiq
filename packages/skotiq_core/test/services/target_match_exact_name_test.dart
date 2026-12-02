import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show CatalogSearchResult;
import 'package:skotiq_core/src/services/target_resolver.dart';

void main() {
  const vega = CatalogSearchResult(
    name: 'Vega',
    catalogId: 'HIP91262',
    ra: 279.2347,
    dec: 38.7837,
    type: 'Star',
  );

  test('a star id typed with its usual space is the star', () {
    expect(TargetMatch.fromCatalogSearch(vega, 'HIP 91262').exact, isTrue);
    expect(TargetMatch.fromCatalogSearch(vega, 'vega').exact, isTrue);
  });

  test('another number is not the star', () {
    expect(TargetMatch.fromCatalogSearch(vega, 'HIP 9126').exact, isFalse);
  });
}
