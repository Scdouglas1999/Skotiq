import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

import '../harness/in_memory_database.dart';

class _Catalogs extends Mock implements InstalledCatalogs {}

const _solve = PlateSolveData(
  ra: 83.8,
  dec: -5.4,
  pixelScale: 1.5,
  rotation: 0,
  fieldWidth: 1,
  fieldHeight: 1,
  imageWidth: 100,
  imageHeight: 100,
);

void main() {
  late _Catalogs catalogs;
  late List<String> hosts;

  setUp(() {
    hosts = [];
    catalogs = _Catalogs();
    when(() => catalogs.isInitialized).thenReturn(true);
    when(
      () => catalogs.searchDsoNearby(
        ra: any(named: 'ra'),
        dec: any(named: 'dec'),
        radiusDegrees: any(named: 'radiusDegrees'),
        maxMagnitude: any(named: 'maxMagnitude'),
      ),
    ).thenAnswer((_) async => const []);
    when(
      () => catalogs.searchStarsNearby(
        ra: any(named: 'ra'),
        dec: any(named: 'dec'),
        radiusDegrees: any(named: 'radiusDegrees'),
        maxMagnitude: any(named: 'maxMagnitude'),
      ),
    ).thenAnswer((_) async => const []);
  });

  AnnotationService service(http.Client client) {
    final container = ProviderContainer(
      overrides: [inMemoryDatabaseOverride()],
    );
    addTearDown(container.dispose);
    final provider = Provider(
      (ref) => AnnotationService(
        ref,
        catalogs: () => catalogs,
        attachListeners: false,
        catalogClient: client,
      ),
    );
    return container.read(provider);
  }

  http.Client offline() => MockClient((request) async {
    hosts.add(request.url.host);
    throw const SocketException('Network is unreachable');
  });

  test(
    'a click where nothing is installed and the online catalogs cannot be '
    'reached says the catalogs are unavailable, not that nothing is there',
    () async {
      final result = await service(offline()).identifyAtPixel(
        plateSolve: _solve,
        x: 50,
        y: 50,
        searchRadiusArcsec: 30,
      );

      expect(result, isNotNull);
      expect(result!.name, 'Catalog unavailable');
      expect(result.detailedData?.dataSource, 'unavailable');
      expect(result.detailedData?.description, contains('SIMBAD'));
      expect(result.detailedData?.description, contains('Gaia DR3'));
    },
  );

  test('an object in the installed catalogs is still named when the online '
      'catalogs cannot be reached', () async {
    when(
      () => catalogs.searchDsoNearby(
        ra: any(named: 'ra'),
        dec: any(named: 'dec'),
        radiusDegrees: any(named: 'radiusDegrees'),
        maxMagnitude: any(named: 'maxMagnitude'),
      ),
    ).thenAnswer(
      (_) async => const [
        DeepSkyObject(
          id: 'NGC1976',
          name: 'Orion Nebula',
          coordinates: CelestialCoordinate(ra: 83.8 / 15, dec: -5.4),
          type: DsoType.emissionNebula,
          magnitude: 4,
          constellation: 'Orion',
        ),
      ],
    );

    final result = await service(
      offline(),
    ).identifyAtPixel(plateSolve: _solve, x: 50, y: 50, searchRadiusArcsec: 30);

    expect(result?.name, 'Orion Nebula');
  });

  test('the SIMBAD position query goes to the https TAP service', () async {
    await service(
      offline(),
    ).identifyAtPixel(plateSolve: _solve, x: 50, y: 50, searchRadiusArcsec: 30);

    expect(hosts, contains('simbad.cds.unistra.fr'));
    expect(hosts, isNot(contains('simbad.u-strasbg.fr')));
  });
}
