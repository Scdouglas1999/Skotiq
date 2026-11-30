import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../../harness/in_memory_database.dart';

/// A catalog that lists one star at RA 10, Dec 20 and cannot be read
/// anywhere south of the equator.
class _Catalog extends PhotometricCatalogService {
  _Catalog(Ref ref)
    : super(
        logger: () => ref.read(loggingServiceProvider),
        settingsDao: () => ref.read(settingsDaoProvider),
        catalogs: ref.read(installedCatalogsProvider),
      );

  @override
  Future<PhotometricConeResult> coneSearch({
    required double raDegrees,
    required double decDegrees,
    required double radiusDegrees,
    double maxMagnitude = 16.0,
  }) async {
    if (decDegrees < 0) throw StateError('catalog file unreadable');
    return const PhotometricConeResult(
      source: PhotometricCatalogSource.localHyg,
      stars: [
        PhotometricCatalogStar(
          raDegrees: 10,
          decDegrees: 20,
          magV: 9,
          colorIndexBv: 0.6,
        ),
      ],
    );
  }
}

PhotometryAnchor _anchor(String id, double ra, double dec) =>
    PhotometryAnchor(objectId: id, label: id, raDegrees: ra, decDegrees: dec);

void main() {
  late ProviderContainer container;
  late _Catalog catalog;

  setUp(() {
    container = ProviderContainer(overrides: [inMemoryDatabaseOverride()]);
    addTearDown(container.dispose);
    catalog = _Catalog(container.read(Provider((ref) => ref)));
  });

  test('a catalog that cannot be read is reported, not taken for a star '
      'with no color', () async {
    final colors = await ScienceProcessingService.catalogColorIndices(
      anchors: [_anchor('listed', 10, 20), _anchor('unreadable', 10, -20)],
      catalog: catalog,
      logger: container.read(loggingServiceProvider),
    );

    expect(colors.byObject, {'listed': 0.6});
    expect(colors.catalogUnavailable, isTrue);
  });

  test('a star the catalog does not list is not a catalog failure', () async {
    final colors = await ScienceProcessingService.catalogColorIndices(
      anchors: [_anchor('listed', 10, 20), _anchor('unlisted', 40, 20)],
      catalog: catalog,
      logger: container.read(loggingServiceProvider),
    );

    expect(colors.byObject, {'listed': 0.6});
    expect(colors.catalogUnavailable, isFalse);
  });
}
