// An address typed without a scheme reaches a TLS-only host: the phone's
// reader asks over http, the host refuses plain http, and the retry over https
// finds it.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_desktop/host/host_pairing.dart';
import 'package:skotiq_desktop/host/host_server.dart';
import 'package:skotiq_desktop/host/host_server_config.dart';
import 'package:skotiq_remote_protocol/client.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart' show SkotiqHostMode;

import '../headless_api/handler_test_helpers.dart';

const _token = 'tls-host-test-token';

/// Trusts the test host's self-signed certificate, as a client trusts a
/// tailnet host's issued one.
class _TrustTestHost extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..badCertificateCallback = (cert, host, port) => host == '127.0.0.1';
}

void main() {
  test('a bare typed address of a TLS-only host links over https', () async {
    final dataDir = await Directory.systemTemp.createTemp('kp6_tls_host_');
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
    final running = await startHostServer(
      container: container,
      logger: logger,
      logSource: 'TlsHostTest',
      config: const HostServerConfig(
        hostMode: SkotiqHostMode.headless,
        port: 0,
        authToken: _token,
        requireAuth: true,
        tlsEnabled: true,
      ),
    );
    addTearDown(() => running.stop(logger, 'TlsHostTest'));
    expect(running.server.isTlsActive, isTrue);

    final schemes = <String>[];
    final read = await HttpOverrides.runZoned(
      () => readTypedAddress(
        DiscoveredServer(
          name: 'Skotiq Server',
          host: '127.0.0.1',
          webPort: running.server.actualPort,
          mode: 'headless',
          scheme: RigAddress.parse('127.0.0.1').scheme,
          authToken: _token,
          pairingSupported: true,
        ),
        schemeTyped: false,
        read: (server) {
          schemes.add(server.scheme);
          return EnhancedSkotiqDiscovery.readServer(server);
        },
      ),
      createHttpClient: _TrustTestHost().createHttpClient,
    );

    expect(schemes, ['http', 'https']);
    expect(read.answered, isTrue);
    expect(read.server.scheme, 'https');
  });
}
