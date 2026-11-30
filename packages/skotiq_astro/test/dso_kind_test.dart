import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:test/test.dart';

void main() {
  test('every DsoType has one kind', () {
    const expected = {
      DsoType.star: DsoKind.star,
      DsoType.doubleStar: DsoKind.doubleStar,
      DsoType.association: DsoKind.starGroup,
      DsoType.asterism: DsoKind.starGroup,
      DsoType.starCloud: DsoKind.starGroup,
      DsoType.openCluster: DsoKind.cluster,
      DsoType.globularCluster: DsoKind.cluster,
      DsoType.clusterWithNebulosity: DsoKind.nebula,
      DsoType.clusterWithEmissionNebula: DsoKind.nebula,
      DsoType.clusterWithReflectionNebula: DsoKind.nebula,
      DsoType.nebula: DsoKind.nebula,
      DsoType.emissionNebula: DsoKind.nebula,
      DsoType.reflectionNebula: DsoKind.nebula,
      DsoType.darkNebula: DsoKind.nebula,
      DsoType.hiiRegion: DsoKind.nebula,
      DsoType.supernova: DsoKind.nebula,
      DsoType.planetaryNebula: DsoKind.planetaryNebula,
      DsoType.galaxy: DsoKind.galaxy,
      DsoType.galaxyPair: DsoKind.galaxy,
      DsoType.galaxyTriplet: DsoKind.galaxy,
      DsoType.galaxyGroup: DsoKind.galaxy,
      DsoType.nova: DsoKind.other,
      DsoType.other: DsoKind.other,
    };
    expect(expected.keys.toSet(), DsoType.values.toSet());
    for (final MapEntry(:key, :value) in expected.entries) {
      expect(key.kind, value, reason: key.name);
    }
  });

  test('a kind parses from its name in any case and spacing', () {
    expect(DsoKind.parse('Galaxy'), DsoKind.galaxy);
    expect(DsoKind.parse(' cluster '), DsoKind.cluster);
    expect(DsoKind.parse('Planetary Nebula'), DsoKind.planetaryNebula);
    expect(DsoKind.parse('Star Group'), DsoKind.starGroup);
    expect(DsoKind.parse('comet'), isNull);
  });
}
