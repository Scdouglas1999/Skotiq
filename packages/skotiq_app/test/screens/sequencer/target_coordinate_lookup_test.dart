import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/target_node_properties.dart'
    show TargetCoordinateMatch, targetCoordinateLookupProvider;
import 'package:skotiq_astro/skotiq_astro.dart'
    show CelestialCoordinate, DeepSkyObject, DsoType;
import 'package:skotiq_core/database.dart' show DbTarget;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart'
    show loadedDsosProvider;

const _ngc7000 = DeepSkyObject(
  id: 'NGC7000',
  name: 'NGC7000',
  coordinates: CelestialCoordinate(ra: 20.979, dec: 44.33),
  type: DsoType.emissionNebula,
  magnitude: 4.0,
  commonNames: 'North America Nebula',
);

DbTarget _row(String name, {String? catalogId}) => DbTarget(
      id: 9,
      name: name,
      catalogId: catalogId,
      ra: 0.712,
      dec: 41.2,
      minAltitude: 30,
      priority: 5,
      totalPlannedSubs: 0,
      capturedSubs: 0,
      totalIntegrationSecs: 0,
      goalIntegrationSecs: 0,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      isFavorite: false,
    );

class _Library implements TargetLibraryService {
  _Library(this.rows);
  final List<DbTarget> rows;

  @override
  Future<List<DbTarget>> searchTargets(String query) async => rows;

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Sesame extends SesameNameResolver {
  _Sesame({this.answer, this.unreachable = false});
  final ResolvedTargetName? answer;
  final bool unreachable;
  final asked = <String>[];

  @override
  Future<ResolvedTargetName?> resolve(String name) async {
    asked.add(name);
    if (unreachable) {
      throw const TargetNameLookupUnavailable('no network');
    }
    return answer;
  }
}

Future<List<TargetCoordinateMatch>> _lookUp(
  String query, {
  List<DeepSkyObject> catalog = const [],
  List<DbTarget> library = const [],
  required _Sesame sesame,
}) async {
  final container = ProviderContainer(
    overrides: [
      loadedDsosProvider.overrideWith((ref) async => catalog),
      targetLibraryServiceProvider.overrideWithValue(_Library(library)),
      sesameNameResolverProvider.overrideWithValue(sesame),
    ],
  );
  addTearDown(container.dispose);
  final subscription =
      container.listen(targetCoordinateLookupProvider(query), (_, __) {});
  addTearDown(subscription.close);
  final matches = await container.read(
    targetCoordinateLookupProvider(query).future,
  );
  return matches;
}

void main() {
  test('a name in the loaded catalog resolves without asking SIMBAD', () async {
    final sesame = _Sesame();
    final names = await _lookUp(
      'North America Nebula',
      catalog: [_ngc7000],
      sesame: sesame,
    );
    expect([for (final m in names) m.name], ['NGC7000']);
    expect(sesame.asked, isEmpty);
  });

  test('a name only SIMBAD knows resolves through SIMBAD', () async {
    final names = await _lookUp(
      'Sh2-129',
      sesame: _Sesame(
        answer: const ResolvedTargetName(
          mainId: 'SH 2-129',
          raHours: 21.196667,
          decDegrees: 59.95,
        ),
      ),
    );
    expect([for (final m in names) m.name], ['SH 2-129']);
  });

  test('an unreachable SIMBAD still shows what was found locally', () async {
    final sesame = _Sesame(unreachable: true);
    final names = await _lookUp(
      'M31',
      library: [_row('M31 mosaic')],
      sesame: sesame,
    );
    expect(sesame.asked, ['M31']);
    expect([for (final m in names) m.name], ['M31 mosaic']);
  });

  test('a saved target the catalog also knows keeps its library row', () async {
    final matches = await _lookUp(
      'NGC7000',
      catalog: [_ngc7000],
      library: [_row('North America', catalogId: 'NGC7000')],
      sesame: _Sesame(),
    );
    expect(matches, hasLength(1));
    expect(matches.single.libraryTargetId, 9);
  });

  test('offline with nothing local, the lookup says SIMBAD was unreachable',
      () async {
    await expectLater(
      _lookUp('Sh2-129', sesame: _Sesame(unreachable: true)),
      throwsA(isA<TargetNameLookupUnavailable>()),
    );
  });
}
