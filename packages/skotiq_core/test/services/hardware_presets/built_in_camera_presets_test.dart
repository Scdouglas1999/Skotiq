// A built-in camera preset carries the sensor geometry of the curated sensor
// table, so the preset picker, onboarding and plate-solve scale read one
// pixel size and one array for a camera.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

void main() {
  CameraSensorEntry? row(CameraDefaultsPreset preset) =>
      CameraSensorDatabase.curated.lookupAny([preset.model, ...preset.aliases]);

  test('a built-in camera takes its geometry from the curated row', () {
    for (final preset in builtInCameraDefaultsPresets) {
      final entry = row(preset);
      if (entry == null) continue;
      expect(
        (
          preset.pixelSizeMicrons,
          preset.sensorWidthPx,
          preset.sensorHeightPx,
          preset.sensorName,
        ),
        (entry.pixelSizeMicrons, entry.widthPx, entry.heightPx, entry.sensor),
        reason: preset.model,
      );
    }
  });

  test('only the Poseidon-M has no curated row', () {
    expect(
      [
        for (final preset in builtInCameraDefaultsPresets)
          if (row(preset) == null) preset.id,
      ],
      ['cam.playerone.poseidonm'],
    );
  });
}
