import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  const focuser = DeviceInfo(
    id: 'zwo_eaf_0',
    name: 'ZWO EAF',
    deviceType: DeviceType.focuser,
    driverType: DriverType.native,
    description: 'Electronic focuser',
    driverVersion: '1.6.2',
  );

  test('a device row reads back as the device the host wrote', () {
    for (final type in DeviceType.values) {
      final device = DeviceInfo(
        id: 'id-${type.name}',
        name: 'Device ${type.name}',
        deviceType: type,
        driverType: DriverType.alpaca,
        description: '',
        driverVersion: '',
      );
      expect(DeviceInfo.fromJson(device.toJson()).toJson(), device.toJson());
    }
    expect(DeviceInfo.fromJson(focuser.toJson()).toJson(), focuser.toJson());
  });

  test('a row in another spelling is refused, not guessed at', () {
    final aliasType = focuser.toJson()
      ..remove('deviceType')
      ..['type'] = 'focuser';
    final spacedType = focuser.toJson()..['deviceType'] = 'Filter Wheel';
    final noDriverType = focuser.toJson()..remove('driverType');
    for (final row in [aliasType, spacedType, noDriverType]) {
      expect(() => DeviceInfo.fromJson(row), throwsFormatException);
    }
  });
}
