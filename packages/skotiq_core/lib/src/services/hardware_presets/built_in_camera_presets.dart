import '../../models/hardware_presets/hardware_preset_models.dart';
import '../sensor_specs/camera_sensor_database.dart';

// Built-in camera-defaults catalog. A camera's pixel size, array and sensor
// part come from its curated sensor row (manufacturer specs); a preset only
// adds its set-points. Gain/offset defaults are the community-standard
// set-points (e.g. ASI1600 unity gain 139/21; ZWO IMX571-class 100/50).
// Cooled CMOS get a -10 °C set-point; the DSLR has none.

/// A built-in preset whose geometry is the curated row [model] or one of
/// [aliases] names. A camera with no row is a data error.
CameraDefaultsPreset _curated({
  required String id,
  required String brand,
  required String model,
  required List<String> aliases,
  required bool isColor,
  required int recommendedGain,
  required int recommendedOffset,
  int? broadbandGain,
  int? broadbandOffset,
  int? narrowbandGain,
  int? narrowbandOffset,
  double? recommendedCoolingTempC,
}) {
  final row = CameraSensorDatabase.curated.lookupAny([model, ...aliases]);
  if (row == null) {
    throw StateError('Built-in camera $model has no curated sensor row');
  }
  return CameraDefaultsPreset(
    id: id,
    brand: brand,
    model: model,
    aliases: aliases,
    pixelSizeMicrons: row.pixelSizeMicrons,
    sensorWidthPx: row.widthPx,
    sensorHeightPx: row.heightPx,
    sensorName: row.sensor,
    isColor: isColor,
    recommendedGain: recommendedGain,
    recommendedOffset: recommendedOffset,
    broadbandGain: broadbandGain,
    broadbandOffset: broadbandOffset,
    narrowbandGain: narrowbandGain,
    narrowbandOffset: narrowbandOffset,
    recommendedCoolingTempC: recommendedCoolingTempC,
    isBuiltIn: true,
  );
}

final List<CameraDefaultsPreset> builtInCameraDefaultsPresets = [
  _curated(
    id: 'cam.zwo.asi2600mm',
    brand: 'ZWO',
    model: 'ASI2600MM Pro',
    aliases: ['ASI2600MM', 'ASI2600MM Pro', 'ZWO ASI2600MM'],
    isColor: false,
    recommendedGain: 100,
    recommendedOffset: 50,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.zwo.asi2600mc',
    brand: 'ZWO',
    model: 'ASI2600MC Pro',
    aliases: ['ASI2600MC', 'ASI2600MC Pro', 'ZWO ASI2600MC'],
    isColor: true,
    recommendedGain: 100,
    recommendedOffset: 50,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.zwo.asi533mm',
    brand: 'ZWO',
    model: 'ASI533MM Pro',
    aliases: ['ASI533MM', 'ASI533MM Pro', 'ZWO ASI533MM'],
    isColor: false,
    recommendedGain: 100,
    recommendedOffset: 50,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.zwo.asi533mc',
    brand: 'ZWO',
    model: 'ASI533MC Pro',
    aliases: ['ASI533MC', 'ASI533MC Pro', 'ZWO ASI533MC'],
    isColor: true,
    recommendedGain: 100,
    recommendedOffset: 50,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.zwo.asi1600mm',
    brand: 'ZWO',
    model: 'ASI1600MM Pro',
    aliases: [
      'ASI1600MM',
      'ASI1600MM Pro',
      'ASI1600MM-Pro',
      'ASI1600MM-Cool',
      'ZWO ASI1600MM',
    ],
    isColor: false,
    // 139/21 is the well-known unity-gain set-point for the MN34230.
    recommendedGain: 139,
    recommendedOffset: 21,
    // Owner-provided broadband/narrowband acquisition recipes.
    broadbandGain: 76,
    broadbandOffset: 15,
    narrowbandGain: 139,
    narrowbandOffset: 21,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.zwo.asi294mc',
    brand: 'ZWO',
    model: 'ASI294MC Pro',
    aliases: ['ASI294MC', 'ASI294MC Pro', 'ZWO ASI294MC'],
    isColor: true,
    recommendedGain: 120,
    recommendedOffset: 30,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.zwo.asi183mm',
    brand: 'ZWO',
    model: 'ASI183MM Pro',
    aliases: ['ASI183MM', 'ASI183MM Pro', 'ZWO ASI183MM'],
    isColor: false,
    recommendedGain: 111,
    recommendedOffset: 8,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.zwo.asi6200mm',
    brand: 'ZWO',
    model: 'ASI6200MM Pro',
    aliases: ['ASI6200MM', 'ASI6200MM Pro', 'ZWO ASI6200MM'],
    isColor: false,
    recommendedGain: 100,
    recommendedOffset: 50,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.qhy.qhy268m',
    brand: 'QHYCCD',
    model: 'QHY268M',
    aliases: ['QHY268M', 'QHY268M Pro', 'QHY 268M'],
    isColor: false,
    recommendedGain: 56,
    recommendedOffset: 30,
    recommendedCoolingTempC: -10,
  ),
  _curated(
    id: 'cam.qhy.qhy183m',
    brand: 'QHYCCD',
    model: 'QHY183M',
    aliases: ['QHY183M', 'QHY 183M'],
    isColor: false,
    recommendedGain: 11,
    recommendedOffset: 30,
    recommendedCoolingTempC: -10,
  ),
  // No curated row: Player One's published geometry, kept here.
  const CameraDefaultsPreset(
    id: 'cam.playerone.poseidonm',
    brand: 'Player One',
    model: 'Poseidon-M Pro',
    aliases: ['Poseidon-M', 'Poseidon M', 'Player One Poseidon-M'],
    pixelSizeMicrons: 3.76,
    sensorWidthPx: 6248,
    sensorHeightPx: 4176,
    sensorName: 'Sony IMX571',
    isColor: false,
    recommendedGain: 100,
    recommendedOffset: 50,
    recommendedCoolingTempC: -10,
    isBuiltIn: true,
  ),
  _curated(
    id: 'cam.canon.eosra',
    brand: 'Canon',
    model: 'EOS Ra',
    aliases: ['EOS Ra', 'Canon EOS Ra'],
    isColor: true,
    // A stock DSLR exposes ISO-mapped gain; 0/0 is the neutral baseline and
    // there is no regulated cooling, so the set-point stays null.
    recommendedGain: 0,
    recommendedOffset: 0,
  ),
];
