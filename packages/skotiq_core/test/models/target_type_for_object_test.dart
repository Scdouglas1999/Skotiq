import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/models.dart';

void main() {
  test('a catalog object has the same target type found by search or named '
      'in a suggestion', () {
    for (final type in DsoType.values) {
      expect(
        targetTypeForObjectType(type.displayName),
        targetTypeForDso(type),
        reason: type.displayName,
      );
    }
  });

  test('the target type follows the object kind', () {
    expect(targetTypeForDso(DsoType.starCloud), TargetType.cluster);
    expect(targetTypeForDso(DsoType.asterism), TargetType.cluster);
    expect(targetTypeForDso(DsoType.clusterWithNebulosity), TargetType.nebula);
    expect(targetTypeForDso(DsoType.supernova), TargetType.nebula);
    expect(targetTypeForDso(DsoType.planetaryNebula), TargetType.nebula);
    expect(targetTypeForDso(DsoType.galaxyPair), TargetType.galaxy);
    expect(targetTypeForDso(DsoType.doubleStar), TargetType.star);
    expect(targetTypeForDso(DsoType.nova), TargetType.other);
  });

  test('a type text no catalog names reads by its words', () {
    expect(targetTypeForObjectType('Spiral galaxy'), TargetType.galaxy);
    expect(targetTypeForObjectType('Comet'), TargetType.comet);
    expect(targetTypeForObjectType('Planet'), TargetType.planet);
    expect(targetTypeForObjectType('Something'), TargetType.other);
    expect(targetTypeForObjectType(' '), isNull);
    expect(targetTypeForObjectType(null), isNull);
  });
}
