import 'package:skotiq_remote_protocol/codec.dart';

import 'device_types.dart';

/// A device a discovery found, as the host's device rows carry it.
class DeviceInfo {
  final String id;
  final String name;
  final DeviceType deviceType;
  final DriverType driverType;
  final String description;
  final String driverVersion;

  const DeviceInfo({
    required this.id,
    required this.name,
    required this.deviceType,
    required this.driverType,
    required this.description,
    required this.driverVersion,
  });

  /// A device row as the host writes it ([toJson]).
  factory DeviceInfo.fromJson(Map<String, dynamic> json) {
    const row = 'device';
    return DeviceInfo(
      id: requiredString(json, 'id', row),
      name: requiredString(json, 'name', row, allowEmpty: true),
      deviceType: requiredEnum(json, 'deviceType', row, DeviceType.values),
      driverType: requiredEnum(json, 'driverType', row, DriverType.values),
      description: requiredString(json, 'description', row, allowEmpty: true),
      driverVersion: requiredString(
        json,
        'driverVersion',
        row,
        allowEmpty: true,
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'deviceType': deviceType.name,
    'driverType': driverType.name,
    'description': description,
    'driverVersion': driverVersion,
  };

  @override
  String toString() => 'DeviceInfo($name, $deviceType, $driverType)';
}
