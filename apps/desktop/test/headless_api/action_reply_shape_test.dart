import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api_server.dart';

import 'handler_test_helpers.dart';

/// An action POST answers what it did; it carries no command id, and the
/// events that follow carry none either (only a settings write names one,
/// from its `x-skotiq-command-id` header).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);

  late ProviderContainer container;
  late HeadlessApiServer server;
  late HttpClient client;
  late Uri baseUri;

  setUp(() async {
    container = createHeadlessTestContainer(
      overrides: [
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: '6.0.0', buildNumber: 1),
        ),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, _MountBackend()),
        ),
      ],
    );
    server = HeadlessApiServer(
      port: 0,
      container: container,
      bindLocalOnly: true,
      authToken: 'admin-token',
    );
    await server.start();
    client = HttpClient();
    baseUri = Uri.parse('http://127.0.0.1:${server.actualPort}');
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    container.dispose();
  });

  Future<(int, Map<String, dynamic>)> post(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final request = await client.postUrl(baseUri.resolve(path));
    request.headers.set('x-skotiq-version', '6.0.0');
    request.headers.contentType = ContentType.json;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer admin-token');
    request.write(jsonEncode(payload));
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    final decoded = body.isEmpty ? null : jsonDecode(body);
    return (
      response.statusCode,
      decoded is Map<String, dynamic> ? decoded : <String, dynamic>{},
    );
  }

  for (final (path, payload) in [
    (
      '/api/mount/slew',
      const <String, dynamic>{
        'deviceId': 'sim_mount_1',
        'ra': 5.5,
        'dec': 30.0,
      },
    ),
    ('/api/mount/park', const <String, dynamic>{'deviceId': 'sim_mount_1'}),
  ]) {
    test('POST $path answers no command id', () async {
      final (status, body) = await post(path, payload);
      expect(status, HttpStatus.ok, reason: '$body');
      expect(body, isNot(contains('commandId')));
    });
  }
}

class _MountBackend extends DisconnectedBackend {
  @override
  Future<List<DeviceInfo>> getConnectedDevices() async => const [
    DeviceInfo(
      id: 'sim_mount_1',
      name: 'Simulated Mount',
      deviceType: DeviceType.mount,
      driverType: DriverType.simulator,
      description: '',
      driverVersion: '',
    ),
  ];

  @override
  Future<MountCapabilities?> getMountCapabilities(String deviceId) async =>
      const MountCapabilities(canFindHome: true, canPark: true);

  @override
  Future<GuiderForMove> mountSlewToCoordinates(
    String deviceId,
    double ra,
    double dec, {
    bool guiderSilentOk = false,
  }) async => GuiderForMove.idle;

  @override
  Future<GuiderForMove> mountPark(
    String deviceId, {
    bool forSafety = false,
  }) async => GuiderForMove.idle;
}

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}
