// Tonight's cooler action cools and stops through the same cool-to and
// cooler-off commands as every other screen.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/services/night_actions/night_rig_ops.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

class _MockDeviceService extends Mock implements DeviceService {}

void main() {
  late _MockDeviceService devices;
  late ProviderContainer container;

  setUp(() {
    devices = _MockDeviceService();
    when(() => devices.coolCamera(any())).thenAnswer((_) async => -10);
    when(() => devices.coolerOff()).thenAnswer((_) async {});
    container = ProviderContainer(
      overrides: [deviceServiceProvider.overrideWithValue(devices)],
    );
    addTearDown(container.dispose);
  });

  test('cooler on cools to the setpoint', () async {
    await container
        .read(nightRigOpsProvider)
        .setCooler(enabled: true, targetTemp: -10);
    verify(() => devices.coolCamera(-10)).called(1);
  });

  test('cooler off turns it off through the one cooler-off command', () async {
    await container.read(nightRigOpsProvider).setCooler(enabled: false);
    verify(() => devices.coolerOff()).called(1);
  });
}
