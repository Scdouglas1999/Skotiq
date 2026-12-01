// The camera card's "Set cooling target" dialog cools through the one cool-to
// command: a target past the cooler's reported range is sent as its nearest
// end, and the dialog says the range.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/screens/equipment/widgets/connected_device_card.dart';
import 'package:skotiq_app/screens/equipment/widgets/device_tile_width.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

const _deviceId = 'asi:2600mm';

const _caps = CameraCapabilities(
  maxWidth: 6248,
  maxHeight: 4176,
  bitDepth: 16,
  canSetCcdTemperature: true,
  canSetCooler: true,
  canGetCoolerPower: true,
  coolerMinTempC: -25,
  coolerMaxTempC: 20,
);

class _CoolerBackend extends DisconnectedBackend {
  final sent = <double?>[];

  @override
  Future<CameraCapabilities?> getCameraCapabilities(String deviceId) async =>
      _caps;

  @override
  Future<void> cameraSetCooling({
    required String deviceId,
    required bool enabled,
    double? targetTemp,
  }) async {
    sent.add(targetTemp);
  }
}

class _BackendNotifier extends BackendNotifier {
  _BackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

Future<_CoolerBackend> _pump(WidgetTester tester) async {
  final backend = _CoolerBackend();
  final container = ProviderContainer(
    overrides: [
      inMemoryDatabaseOverride(),
      backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
      equipmentCameraCapabilitiesProvider
          .overrideWith((ref, id) async => _caps),
      cameraCapabilitiesProvider.overrideWith((ref, id) async => _caps),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        localizationsDelegates: SkotiqLocalizations.localizationsDelegates,
        supportedLocales: SkotiqLocalizations.supportedLocales,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: DeviceTileWidth(
              width: 520,
              child: ConnectedDeviceCard(type: DeviceType.camera),
            ),
          ),
        ),
      ),
    ),
  );
  container.read(cameraStateProvider.notifier)
    ..setConnecting(_deviceId, 'ASI2600MM')
    ..setConnected();
  await tester.pumpAndSettle();
  return backend;
}

void main() {
  testWidgets(
      'a target colder than the cooler takes is sent as its coldest end',
      (tester) async {
    final backend = await _pump(tester);
    await tester.longPress(find.textContaining('Cool to'));
    await tester.pumpAndSettle();
    expect(find.text('Set cooling target'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '-60');
    await tester.tap(find.text('Set'));
    await tester.pumpAndSettle();

    expect(backend.sent, [-25.0]);
    expect(find.text('Set cooling target'), findsNothing);
  });

  testWidgets('the dialog says the range the cooler takes', (tester) async {
    await _pump(tester);
    await tester.longPress(find.textContaining('Cool to'));
    await tester.pumpAndSettle();
    expect(find.text('The cooler takes -25°C to 20°C.'), findsOneWidget);
  });
}
