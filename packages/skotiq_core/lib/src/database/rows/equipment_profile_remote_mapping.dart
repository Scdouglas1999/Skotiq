import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:skotiq_remote_protocol/codec.dart';

import '../database.dart' as db;
import '../../models/equipment_profile_model.dart';

// The REST `/api/profiles` body of an equipment profile, written and read
// here only: the host writes its stored rows and reads a client's body as
// the row it describes; a linked client reads the host's rows the same way
// and saves its model.

// BEGIN GENERATED equipment-profile remote
// dart format off
/// The REST body of a stored row: GET /api/profiles, the
/// active-profile endpoint and the host row a partial save lays
/// its fields over.
Map<String, dynamic> profileRowToWire(db.DbEquipmentProfile row) => <String, dynamic>{
  'id': row.id.toString(),
  'name': row.name,
  'description': row.description,
  'cameraId': row.cameraId,
  'mountId': row.mountId,
  'focuserId': row.focuserId,
  'filterWheelId': row.filterWheelId,
  'guiderId': row.guiderId,
  'guideCameraId': row.guideCameraId,
  'guideFocalLength': row.guideFocalLength,
  'rotatorId': row.rotatorId,
  'domeId': row.domeId,
  'weatherId': row.weatherId,
  'safetyMonitorId': row.safetyMonitorId,
  'switchId': row.switchId,
  'coverCalibratorId': row.coverCalibratorId,
  'focalLength': row.focalLength,
  'aperture': row.aperture,
  'focalRatio': row.focalRatio,
  'defaultGain': row.defaultGain,
  'defaultOffset': row.defaultOffset,
  'defaultReadoutMode': row.defaultReadoutMode,
  'defaultBinX': row.defaultBinX,
  'defaultBinY': row.defaultBinY,
  'defaultCoolingTemp': row.defaultCoolingTemp,
  'coolOnConnect': row.coolOnConnect,
  'defaultCenteringExposure': row.defaultCenteringExposure,
  'filterNames': row.filterNames,
  'filterFocusOffsets': row.filterFocusOffsets,
  'meridianFlipOverrides': row.meridianFlipOverrides,
  'cameraName': row.cameraName,
  'mountName': row.mountName,
  'focuserName': row.focuserName,
  'filterWheelName': row.filterWheelName,
  'guiderName': row.guiderName,
  'guideCameraName': row.guideCameraName,
  'rotatorName': row.rotatorName,
  'safetyMonitorName': row.safetyMonitorName,
  'switchName': row.switchName,
  'telescopeName': row.telescopeName,
  'telescopeFocalLength': row.telescopeFocalLength ?? 0.0,
  'telescopeAperture': row.telescopeAperture ?? 0.0,
  'profileIcon': row.profileIcon,
  'profileColor': row.profileColor,
  'sortOrder': row.sortOrder,
  'isDefault': row.isDefault,
  'createdAt': row.createdAt.toIso8601String(),
  'updatedAt': row.updatedAt.toIso8601String(),
  'isActive': row.isActive,
  'pixelSize': null,
};

extension EquipmentProfileModelWire on EquipmentProfileModel {
  /// The REST body a linked client saves this profile with.
  Map<String, dynamic> toWire() => <String, dynamic>{
    'id': id?.toString() ?? '',
    'name': name,
    'description': description,
    'cameraId': cameraId,
    'mountId': mountId,
    'focuserId': focuserId,
    'filterWheelId': filterWheelId,
    'guiderId': guiderId,
    'guideCameraId': guideCameraId,
    'guideFocalLength': guideFocalLength,
    'rotatorId': rotatorId,
    'domeId': domeId,
    'weatherId': weatherId,
    'safetyMonitorId': safetyMonitorId,
    'switchId': switchId,
    'coverCalibratorId': coverCalibratorId,
    'focalLength': focalLength,
    'aperture': aperture,
    'focalRatio': focalRatio,
    'defaultGain': defaultGain,
    'defaultOffset': defaultOffset,
    'defaultReadoutMode': defaultReadoutMode,
    'defaultBinX': defaultBinX,
    'defaultBinY': defaultBinY,
    'defaultCoolingTemp': defaultCoolingTemp,
    'coolOnConnect': coolOnConnect,
    'defaultCenteringExposure': defaultCenteringExposure,
    'filterNames': filterNames.isNotEmpty ? jsonEncode(filterNames) : null,
    'filterFocusOffsets': filterFocusOffsets.isNotEmpty ? jsonEncode(filterFocusOffsets) : null,
    'meridianFlipOverrides': meridianFlipOverrides,
    'cameraName': cameraName,
    'mountName': mountName,
    'focuserName': focuserName,
    'filterWheelName': filterWheelName,
    'guiderName': guiderName,
    'guideCameraName': guideCameraName,
    'rotatorName': rotatorName,
    'safetyMonitorName': safetyMonitorName,
    'switchName': switchName,
    'telescopeName': telescopeName,
    'telescopeFocalLength': telescopeFocalLength ?? 0.0,
    'telescopeAperture': telescopeAperture ?? 0.0,
    'profileIcon': profileIcon,
    'profileColor': profileColor,
    'sortOrder': sortOrder,
    'isDefault': isDefault,
    'createdAt': createdAt?.toIso8601String(),
    'updatedAt': (updatedAt ?? DateTime.now()).toIso8601String(),
    'isActive': isActive,
    'pixelSize': null,
  };
}

/// The stored row a REST body describes, for
/// `dao.updateProfile` (a full-row replace) and the linked
/// client's reading of the host's profiles.
///
/// With [existing] (the host update path) the sort order, the
/// default and active flags and `createdAt` stay the host
/// row's, so a client's save cannot reorder profiles or clear
/// the flags; those change through their own endpoints
/// (`/api/profiles/<id>/default`, `/api/profiles/reorder`, load).
/// A field the body omits that keeps the host value does so
/// too. Without it (the linked client) the body is carried
/// through, so the client's rows equal the host's.
db.DbEquipmentProfile profileRowFromWire(
  Map<String, dynamic> json, {
  db.DbEquipmentProfile? existing,
  DateTime? now,
}) {
  final id = json['id'] as String;
  final name = json['name'] as String;
  final description = json['description'] as String?;
  final cameraId = json['cameraId'] as String?;
  final mountId = json['mountId'] as String?;
  final focuserId = json['focuserId'] as String?;
  final filterWheelId = json['filterWheelId'] as String?;
  final guiderId = json['guiderId'] as String?;
  final guideCameraId = json['guideCameraId'] as String?;
  final guideFocalLength = (json['guideFocalLength'] as num?)?.toDouble();
  final rotatorId = json['rotatorId'] as String?;
  final domeId = json['domeId'] as String?;
  final weatherId = json['weatherId'] as String?;
  final safetyMonitorId = json['safetyMonitorId'] as String?;
  final switchId = json['switchId'] as String?;
  final coverCalibratorId = json['coverCalibratorId'] as String?;
  final focalLength = (json['focalLength'] as num?)?.toDouble() ?? 0.0;
  final aperture = (json['aperture'] as num?)?.toDouble() ?? 0.0;
  final focalRatio = (json['focalRatio'] as num?)?.toDouble();
  final defaultGain = (json['defaultGain'] as num?)?.toInt();
  final defaultOffset = (json['defaultOffset'] as num?)?.toInt();
  final defaultReadoutMode = json['defaultReadoutMode'] as String?;
  final defaultBinX = (json['defaultBinX'] as num?)?.toInt() ?? 1;
  final defaultBinY = (json['defaultBinY'] as num?)?.toInt() ?? 1;
  final defaultCoolingTemp = (json['defaultCoolingTemp'] as num?)?.toDouble();
  final coolOnConnect = json['coolOnConnect'] as bool? ?? false;
  final defaultCenteringExposure = (json['defaultCenteringExposure'] as num?)?.toDouble();
  final filterNames = json['filterNames'] as String?;
  final filterFocusOffsets = json['filterFocusOffsets'] as String?;
  final meridianFlipOverrides = json['meridianFlipOverrides'] as String?;
  final cameraName = json['cameraName'] as String?;
  final mountName = json['mountName'] as String?;
  final focuserName = json['focuserName'] as String?;
  final filterWheelName = json['filterWheelName'] as String?;
  final guiderName = json['guiderName'] as String?;
  final guideCameraName = json['guideCameraName'] as String?;
  final rotatorName = json['rotatorName'] as String?;
  final safetyMonitorName = json['safetyMonitorName'] as String?;
  final switchName = json['switchName'] as String?;
  final telescopeName = json['telescopeName'] as String?;
  final telescopeFocalLength = (json['telescopeFocalLength'] as num?)?.toDouble() ?? 0.0;
  final telescopeAperture = (json['telescopeAperture'] as num?)?.toDouble() ?? 0.0;
  final profileIcon = json['profileIcon'] as String?;
  final profileColor = (json['profileColor'] as num?)?.toInt();
  final sortOrder = (json['sortOrder'] as num?)?.toInt() ?? 0;
  final isDefault = json['isDefault'] as bool? ?? false;
  final createdAt = json['createdAt'] == null ? null : parseInstant(json['createdAt'] as String, offsetless: Offsetless.local);
  final updatedAt = json['updatedAt'] == null ? null : parseInstant(json['updatedAt'] as String, offsetless: Offsetless.local);
  final isActive = json['isActive'] as bool? ?? false;
  final writeStamp = now ?? DateTime.now().toUtc();
  return db.DbEquipmentProfile(
    id: int.tryParse(id) ?? 0,
    name: name,
    description: description,
    cameraId: cameraId,
    mountId: mountId,
    focuserId: focuserId,
    filterWheelId: filterWheelId,
    guiderId: guiderId,
    guideCameraId: guideCameraId,
    guideFocalLength: guideFocalLength,
    rotatorId: rotatorId,
    domeId: domeId,
    weatherId: weatherId,
    safetyMonitorId: safetyMonitorId,
    switchId: switchId,
    coverCalibratorId: coverCalibratorId,
    focalLength: focalLength,
    aperture: aperture,
    focalRatio: focalRatio,
    defaultGain: defaultGain,
    defaultOffset: defaultOffset,
    defaultReadoutMode: defaultReadoutMode,
    defaultBinX: defaultBinX,
    defaultBinY: defaultBinY,
    defaultCoolingTemp: defaultCoolingTemp,
    coolOnConnect: coolOnConnect,
    defaultCenteringExposure: defaultCenteringExposure,
    filterNames: filterNames,
    filterFocusOffsets: filterFocusOffsets,
    meridianFlipOverrides: meridianFlipOverrides ?? existing?.meridianFlipOverrides,
    cameraName: cameraName,
    mountName: mountName,
    focuserName: focuserName,
    filterWheelName: filterWheelName,
    guiderName: guiderName,
    guideCameraName: guideCameraName,
    rotatorName: rotatorName,
    safetyMonitorName: safetyMonitorName,
    switchName: switchName,
    telescopeName: telescopeName,
    telescopeFocalLength: telescopeFocalLength,
    telescopeAperture: telescopeAperture,
    profileIcon: profileIcon,
    profileColor: profileColor,
    sortOrder: existing?.sortOrder ?? sortOrder,
    isDefault: existing?.isDefault ?? isDefault,
    isActive: existing?.isActive ?? isActive,
    createdAt:
        existing?.createdAt ??
        createdAt ??
        DateTime.fromMillisecondsSinceEpoch(0),
    updatedAt: updatedAt ?? writeStamp,
  );
}
// dart format on
// END GENERATED equipment-profile remote

/// The camera pixel size (microns) a REST body may carry; no row keeps it,
/// but a save is checked with it.
double? profileWirePixelSize(Map<String, dynamic> json) =>
    (json['pixelSize'] as num?)?.toDouble();

/// The row `dao.createProfile` inserts for a REST body. The DAO decides the
/// first row's default and active flags, SQLite assigns the id, and the
/// timestamps are the insert's.
db.EquipmentProfilesCompanion profileCompanionFromWire(
  Map<String, dynamic> json,
) => profileRowFromWire(json)
    .toCompanion(false)
    .copyWith(
      id: const Value.absent(),
      isDefault: const Value.absent(),
      isActive: const Value.absent(),
      createdAt: const Value.absent(),
      updatedAt: const Value.absent(),
    );
