// What this machine's cover-calibrator reader returns: presence and range from
// the capabilities, the states and brightness from the status read.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/models/equipment/equipment_models.dart';
import 'package:skotiq_core/src/providers/equipment/device_capability_provider.dart';
import 'package:skotiq_core/src/providers/host_role.dart';

class _Native extends Mock implements bridge.RustLibApi {
  bool statusFails = false;

  @override
  Future<bridge.CoverCalibratorCapabilities>
  crateApiDiagnosticsApiGetCoverCalibratorCapabilities({
    required String deviceId,
  }) async => const bridge.CoverCalibratorCapabilities(
    maxBrightness: 255,
    coverPresent: true,
    calibratorPresent: true,
  );

  @override
  Future<bridge.CoverCalibratorStatus>
  crateApiDevicesCoverCalibratorApiCoverCalibratorGetStatus({
    required String deviceId,
  }) async {
    if (statusFails) throw StateError('status read failed');
    return const bridge.CoverCalibratorStatus(
      connected: true,
      coverState: bridge.CoverStatus.open,
      calibratorState: bridge.CalibratorStatus.ready,
      brightness: 120,
      maxBrightness: 255,
    );
  }
}

void main() {
  final native = _Native();
  setUpAll(() => bridge.RustLib.initMock(api: native));

  Future<CoverCalibratorCapabilitySnapshot?> read() {
    final container = ProviderContainer(
      overrides: [
        remoteHostProvider.overrideWithValue(null),
        unlinkedHostProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    return container.read(coverCalibratorCapabilityFetcherProvider)('cover-1');
  }

  test('the states and brightness come from the status read', () async {
    native.statusFails = false;
    final snapshot = (await read())!;
    expect(snapshot.coverPresent, isTrue);
    expect(snapshot.calibratorPresent, isTrue);
    expect(snapshot.maxBrightness, 255);
    expect(snapshot.coverStatus, CoverStatus.open);
    expect(snapshot.calibratorStatus, CalibratorStatus.ready);
    expect(snapshot.brightness, 120);
  });

  test('an unreadable status leaves the states unknown', () async {
    native.statusFails = true;
    final snapshot = (await read())!;
    expect(snapshot.coverPresent, isTrue);
    expect(snapshot.maxBrightness, 255);
    expect(snapshot.coverStatus, isNull);
    expect(snapshot.calibratorStatus, isNull);
    expect(snapshot.brightness, isNull);
  });
}
