// The `.skrecipe` reader against test_fixtures/darkroom_sidecar/, the sidecar
// the Rust export writes (processing/src/darkroom/tests.rs,
// darkroom_sidecar_fixture). Exported recipes stay on disk across releases.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

import '../../harness/fixture.dart';

void main() {
  test('the sidecar an export writes decodes', () {
    final sidecar = decodeDarkroomSidecar(
      fixtureText('darkroom_sidecar/final.fits.skrecipe'),
    );
    expect(sidecar.steps, [
      {
        'enabled': true,
        'opId': 'stretch',
        'opVersion': 1,
        'params': {'blackPoint': 800.0, 'd': 1.5, 'whitePoint': 3000.0},
      },
    ]);
    expect(sidecar.masterPath, '/fixture/M31_L.fits');
    expect(sidecar.fingerprint, 'ca9ca2e320957dcbf080a40ad4b05210');
    expect(sidecar.schemaVersion, recipeSchemaVersion);
  });

  test('a sidecar written before the rebrand decodes', () {
    final sidecar = decodeDarkroomSidecar(
      '{"kind":"nsrecipe","recipe":{"baseMasterRef":"/m.fits","steps":[]}}',
    );
    expect(sidecar.steps, isEmpty);
    expect(sidecar.masterPath, '/m.fits');
    expect(sidecar.fingerprint, isNull);
    expect(sidecar.schemaVersion, isNull);
  });

  test('a document of another kind is refused', () {
    expect(
      () => decodeDarkroomSidecar('{"kind":"something-else"}'),
      throwsA(isA<DarkroomRecipeFormatException>()),
    );
  });
}
