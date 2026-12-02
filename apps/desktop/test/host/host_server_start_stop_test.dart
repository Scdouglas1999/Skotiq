// The GUI host and the daemon start the remote access server through
// startHostServer: it answers once started, stops on stop, and starts again on
// the same app with the pairing database still open.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_desktop/host/host_pairing.dart';
import 'package:skotiq_desktop/host/host_server.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart' show SkotiqHostMode;

import '../headless_api/handler_test_helpers.dart';
import 'package:skotiq_core/models.dart' show AppVersionInfo;

const _token = 'host-server-test-token';

Future<int> _infoStatus(int port) async {
  final client = HttpClient();
  try {
    final request = await client.get('127.0.0.1', port, '/api/info');
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    final response = await request.close();
    await response.transform(utf8.decoder).join();
    return response.statusCode;
  } finally {
    client.close(force: true);
  }
}

void main() {
  test('a host server starts, stops and starts again', () async {
    final dataDir = await Directory.systemTemp.createTemp('kp6_host_server_');
    addTearDown(() => dataDir.delete(recursive: true));
    debugResetSkotiqProcessEnvironment();
    captureSkotiqProcessEnvironment({skotiqDataDirEnv: dataDir.path});
    addTearDown(debugResetSkotiqProcessEnvironment);

    final pairing = PairingDatabase.forTesting(NativeDatabase.memory());
    addTearDown(pairing.close);
    final container = createHeadlessTestContainer(
      overrides: [
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: '9.6.0', buildNumber: 1),
        ),
        hostPairingDatabaseProvider.overrideWithValue(pairing),
      ],
    );
    addTearDown(container.dispose);
    final logger = LoggingService();
    const config = HostServerConfig(
      hostMode: SkotiqHostMode.headless,
      port: 0,
      authToken: _token,
      requireAuth: true,
    );

    Future<RunningHostServer> start() => startHostServer(
      container: container,
      logger: logger,
      logSource: 'HostServerTest',
      config: config,
    );

    final first = await start();
    final port = first.server.actualPort;
    expect(await _infoStatus(port), HttpStatus.ok);

    await first.stop(logger, 'HostServerTest');
    await expectLater(_infoStatus(port), throwsA(isA<SocketException>()));
    await pairing.customSelect('SELECT 1').get();

    final second = await start();
    addTearDown(() => second.stop(logger, 'HostServerTest'));
    expect(await _infoStatus(second.server.actualPort), HttpStatus.ok);
  });
}
