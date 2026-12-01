import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/framing_handlers.dart';
import 'package:skotiq_desktop/headless_api/job_manager.dart';

import 'handler_test_helpers.dart';

DeviceInfo _mount(String id) => DeviceInfo(
  id: id,
  name: id,
  deviceType: DeviceType.mount,
  driverType: DriverType.simulator,
  description: '',
  driverVersion: '1.0',
);

/// Two mounts connected; records which one a sync went to.
class _TwoMountBackend implements DeviceBackend {
  final synced = <String>[];

  @override
  Future<List<DeviceInfo>> getConnectedDevices() async => [
    _mount('other_rig_mount'),
    _mount('profile_mount'),
  ];

  @override
  Future<void> mountSync(String deviceId, double ra, double dec) async =>
      synced.add(deviceId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_TwoMountBackend> syncWith({EquipmentProfileModel? profile}) async {
    final backend = _TwoMountBackend();
    final container = ProviderContainer(
      overrides: [
        deviceBackendProvider.overrideWithValue(backend),
        activeEquipmentProfileProvider.overrideWithValue(profile),
      ],
    );
    addTearDown(container.dispose);
    final handlers = FramingHandlers(
      container,
      jobManager: JobManager(emitEvent: (_) {}),
    );
    final response = await translateHandlerErrors(
      handlers.handleSyncMount(
        Request(
          'POST',
          Uri.parse('http://localhost/api/framing/sync'),
          body: jsonEncode({'ra': 5.5, 'dec': -5.4}),
        ),
      ),
    );
    expect(response.statusCode, 200);
    return backend;
  }

  test('a route that names no mount commands the profile\'s mount', () async {
    final backend = await syncWith(
      profile: const EquipmentProfileModel(
        id: 1,
        name: 'Rig',
        mountId: 'profile_mount',
      ),
    );
    expect(backend.synced, ['profile_mount']);
  });

  test('with no profile mount connected the first mount is used', () async {
    final backend = await syncWith();
    expect(backend.synced, ['other_rig_mount']);
  });
}
