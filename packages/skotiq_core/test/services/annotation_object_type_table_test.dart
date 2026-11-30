import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/src/models/annotation_data.dart';
import 'package:skotiq_core/src/services/annotation_service.dart';

void main() {
  test('every catalog object type has one live-overlay group', () {
    const expected = {
      DsoType.star: ObjectType.star,
      DsoType.doubleStar: ObjectType.doubleStar,
      DsoType.association: ObjectType.asterism,
      DsoType.asterism: ObjectType.asterism,
      DsoType.starCloud: ObjectType.asterism,
      DsoType.openCluster: ObjectType.starCluster,
      DsoType.globularCluster: ObjectType.starCluster,
      DsoType.clusterWithNebulosity: ObjectType.nebula,
      DsoType.clusterWithEmissionNebula: ObjectType.nebula,
      DsoType.clusterWithReflectionNebula: ObjectType.nebula,
      DsoType.nebula: ObjectType.nebula,
      DsoType.emissionNebula: ObjectType.nebula,
      DsoType.reflectionNebula: ObjectType.nebula,
      DsoType.darkNebula: ObjectType.nebula,
      DsoType.hiiRegion: ObjectType.nebula,
      DsoType.supernova: ObjectType.nebula,
      DsoType.planetaryNebula: ObjectType.planetaryNebula,
      DsoType.galaxy: ObjectType.galaxy,
      DsoType.galaxyPair: ObjectType.galaxy,
      DsoType.galaxyTriplet: ObjectType.galaxy,
      DsoType.galaxyGroup: ObjectType.galaxy,
      DsoType.nova: ObjectType.unknown,
      DsoType.other: ObjectType.unknown,
    };
    expect(expected.keys.toSet(), DsoType.values.toSet());
    for (final MapEntry(:key, :value) in expected.entries) {
      expect(AnnotationService.objectTypeFor(key), value, reason: key.name);
    }
  });
}
