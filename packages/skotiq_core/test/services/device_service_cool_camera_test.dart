// The operator's "cool to" on every screen: a warm-up gives way, a target
// past the cooler's reported range is sent as the nearest end, and the
// cooling settings and camera state record what was sent.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/disconnected_backend.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/device_service_providers.dart';
import 'package:skotiq_core/src/providers/equipment_provider.dart';
import 'package:skotiq_core/src/providers/imaging_provider.dart';
import 'package:skotiq_core/src/services/camera_warmup_controller.dart';

void main() {
  late _CoolerBackend backend;
  late ProviderContainer container;

  setUp(() {
    backend = _CoolerBackend();
    container = ProviderContainer(
      overrides: [
        backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
      ],
    );
    addTearDown(container.dispose);
    container.read(cameraStateProvider.notifier)
      ..setConnecting('cam-1', 'Cam')
      ..setConnected();
  });

  test(
    'a target colder than the cooler takes is sent as its coldest end',
    () async {
      backend.range = (min: -25.0, max: 20.0);
      final sent = await container.read(deviceServiceProvider).coolCamera(-40);
      expect(sent, -25);
      expect(backend.calls, [(enabled: true, targetTemp: -25.0)]);
    },
  );

  test('a target inside the range is sent as entered', () async {
    backend.range = (min: -25.0, max: 20.0);
    await container.read(deviceServiceProvider).coolCamera(-10);
    expect(backend.calls, [(enabled: true, targetTemp: -10.0)]);
  });

  test('a camera reporting no range gets the target as entered', () async {
    await container.read(deviceServiceProvider).coolCamera(-40);
    expect(backend.calls, [(enabled: true, targetTemp: -40.0)]);
  });

  test('a capabilities read that fails still cools to the target', () async {
    backend.capabilitiesFail = true;
    await container.read(deviceServiceProvider).coolCamera(-15);
    expect(backend.calls, [(enabled: true, targetTemp: -15.0)]);
  });

  test('the cooling settings and camera state record the setpoint', () async {
    backend.range = (min: -25.0, max: 20.0);
    await container.read(deviceServiceProvider).coolCamera(-30);
    final settings = container.read(coolingSettingsProvider);
    expect(settings.enabled, isTrue);
    expect(settings.targetTemp, -25);
    final camera = container.read(cameraStateProvider);
    expect(camera.targetTemp, -25);
    expect(camera.coolerOn, isTrue);
    expect(container.read(cameraCoolingGoalProvider), -25);
  });

  test('a warm-up in progress gives way to the new setpoint', () async {
    container.read(cameraStateProvider.notifier)
      ..setCooling(true)
      ..updateTemperature(-10, 80);
    final devices = container.read(deviceServiceProvider);
    expect(await devices.warmCamera(), CameraWarmupOutcome.started);
    expect(container.read(cameraStateProvider).isWarming, isTrue);
    await devices.coolCamera(-10);
    expect(container.read(cameraStateProvider).isWarming, isFalse);
  });

  test('cooler off stops a warm-up and records the cooler off', () async {
    container.read(cameraStateProvider.notifier)
      ..setCooling(true)
      ..updateTemperature(-10, 80);
    final devices = container.read(deviceServiceProvider);
    await devices.warmCamera();
    backend.calls.clear();
    await devices.coolerOff();
    expect(backend.calls, [(enabled: false, targetTemp: null)]);
    final camera = container.read(cameraStateProvider);
    expect(camera.isWarming, isFalse);
    expect(camera.coolerOn, isFalse);
    expect(container.read(coolingSettingsProvider).enabled, isFalse);
  });

  test('a non-finite target is refused before anything is sent', () async {
    await expectLater(
      container.read(deviceServiceProvider).coolCamera(double.nan),
      throwsA(isA<ArgumentError>()),
    );
    expect(backend.calls, isEmpty);
  });
}

typedef _CoolingCall = ({bool enabled, double? targetTemp});

class _CoolerBackend extends DisconnectedBackend {
  final calls = <_CoolingCall>[];
  ({double min, double max})? range;
  var capabilitiesFail = false;

  @override
  Future<CameraCapabilities?> getCameraCapabilities(String deviceId) async {
    if (capabilitiesFail) throw StateError('no answer');
    return CameraCapabilities(
      maxWidth: 100,
      maxHeight: 100,
      bitDepth: 16,
      canSetCooler: true,
      coolerMinTempC: range?.min,
      coolerMaxTempC: range?.max,
    );
  }

  @override
  Future<void> cameraSetCooling({
    required String deviceId,
    required bool enabled,
    double? targetTemp,
  }) async {
    calls.add((enabled: enabled, targetTemp: targetTemp));
  }
}

class _BackendNotifier extends BackendNotifier {
  _BackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}
