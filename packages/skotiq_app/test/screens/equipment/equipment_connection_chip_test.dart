import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/equipment/equipment_screen.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

RigDevice _device(
  DeviceType type, {
  bool assigned = true,
  bool connected = true,
  bool sessionOnly = false,
}) =>
    RigDevice(
      type: type,
      assigned: assigned,
      connected: connected,
      sessionOnly: sessionOnly,
    );

void main() {
  test('every profile device connected is green', () {
    final chip = equipmentConnectionChip(
      RigDevices([_device(DeviceType.camera), _device(DeviceType.mount)]),
    );
    expect(chip.label, '2 connected');
    expect(chip.tone, ChipTone.success);
  });

  test('a profile device still offline is a warning', () {
    final chip = equipmentConnectionChip(
      RigDevices([
        _device(DeviceType.camera),
        _device(DeviceType.mount, connected: false),
      ]),
    );
    expect(chip.label, '1 connected · 1 offline');
    expect(chip.tone, ChipTone.warning);
  });

  test('a session-only connection does not hide an offline device', () {
    final chip = equipmentConnectionChip(
      RigDevices([
        _device(DeviceType.camera),
        _device(DeviceType.mount, connected: false),
        _device(DeviceType.rotator, assigned: false, sessionOnly: true),
      ]),
    );
    expect(chip.label, '2 connected · 1 offline · 1 unsaved');
    expect(chip.tone, ChipTone.warning);
  });
}
