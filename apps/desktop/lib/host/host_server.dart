import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_app/services/app_update.dart'
    show updateControllerProvider;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_updater/skotiq_updater.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'package:skotiq_remote_protocol/client.dart';

import '../headless/headless_discovery_bootstrap.dart';
import '../headless/headless_relay_bootstrap.dart';
import '../headless/headless_security_advisories.dart';
import '../headless_api/auth_policy.dart';
import '../headless_api/handlers/pairing_handlers.dart' show PairingMode;
import '../headless_api/tls_provisioner.dart';
import '../headless_api_server.dart';
import '../secret_file.dart';
import 'host_pairing.dart';
import 'host_startup.dart';

/// How the remote access server is to be started. The daemon fills this from
/// its command line; the GUI from the Remote Access settings and its stored
/// token.
class HostServerConfig {
  const HostServerConfig({
    required this.port,
    required this.hostMode,
    required this.bindLocalOnly,
    this.authToken,
    this.scopedAuthTokens = const {},
    this.fineGrainedAuthTokens = const {},
    this.requireAuth = false,
    this.allowUnauthenticated = false,
    this.corsAllowedOrigins = const [],
    this.pairingPrintCodes = false,
    this.pairingMode = PairingMode.lanOpen,
    this.tlsEnabled = false,
    this.tlsCertPath,
    this.tlsKeyPath,
    this.showApiCapturesInPreview = false,
    this.relayArgs = const [],
  });

  final int port;
  final SkotiqHostMode hostMode;
  final bool bindLocalOnly;
  final String? authToken;
  final Map<String, ApiScope> scopedAuthTokens;
  final Map<String, HeadlessAuthGrant> fineGrainedAuthTokens;
  final bool requireAuth;
  final bool allowUnauthenticated;
  final List<String> corsAllowedOrigins;
  final bool pairingPrintCodes;
  final PairingMode pairingMode;
  final bool tlsEnabled;
  final String? tlsCertPath;
  final String? tlsKeyPath;

  /// A client's captures also appear in this process's image view (GUI).
  final bool showApiCapturesInPreview;

  /// The launch arguments, read for `--relay-url` and
  /// `--relay-allow-insecure-tls` (the environment is read as well).
  final List<String> relayArgs;
}

/// A started remote access server with everything that hangs off it.
class RunningHostServer {
  RunningHostServer._({
    required this.server,
    required this.advert,
    required this.tls,
    required this.securityAdvisories,
    required this.stopSteps,
  });

  final HeadlessApiServer server;

  /// What the server says about itself in discovery and `/api/info`.
  final HostAdvert advert;

  final TlsProvisionResult? tls;
  final List<String> securityAdvisories;

  /// How this stops, in order: peers stop being told about the server
  /// (discovery, mDNS, relay) before its socket closes, the update controller
  /// is detached before the server stops.
  final List<HostStop> stopSteps;

  final Set<HostStop> _done = {};

  /// Runs every stop step not yet run; one that throws does not skip the rest.
  Future<void> stop(LoggingService logger, String logSource) =>
      _run(stopSteps, logger, logSource);

  /// Tells peers the server is going away (discovery, mDNS, relay) without
  /// stopping anything that can command a device. [stop] runs the rest.
  Future<void> withdraw(LoggingService logger, String logSource) => _run(
    [
      for (final step in stopSteps)
        if (!step.endsRigWork) step,
    ],
    logger,
    logSource,
  );

  Future<void> _run(
    List<HostStop> steps,
    LoggingService logger,
    String logSource,
  ) async {
    for (final step in steps) {
      if (!_done.add(step)) continue;
      try {
        await step.action();
      } catch (e) {
        logger.warning('Stopping ${step.name} failed: $e', source: logSource);
      }
    }
  }
}

/// File in the data directory holding the identity of a host that has no
/// configured admin token.
const hostIdentityKeyFileName = 'host_identity.key';

/// The secret a plain-HTTP host's fingerprint is derived from.
///
/// A configured admin token (the GUI's persistent token, the daemon's
/// `--auth-token`) is the identity clients already pinned, so it stays one.
/// Without one, the identity is a key kept owner-only in [dataDirectory]: a
/// token generated at start (`--require-auth`) or no token at all would give
/// the host a new fingerprint on every start, and every linked client refuses
/// a host whose fingerprint changed.
Future<String> hostIdentitySecret({
  required String? adminToken,
  required Directory dataDirectory,
  required LoggingService logger,
  required String logSource,
}) async {
  final token = adminToken?.trim();
  if (token != null && token.isNotEmpty) {
    logger.info('Host identity: the configured admin token', source: logSource);
    return token;
  }
  final file = File(p.join(dataDirectory.path, hostIdentityKeyFileName));
  final key = await readOrCreateSecretFile(file, generateSecretHex);
  logger.info(
    key.created
        ? 'Host identity: created ${file.path}'
        : 'Host identity: ${file.path}',
    source: logSource,
  );
  return key.value;
}

/// Starts the remote access server and everything a client reaches through
/// it, the same way for the GUI host and the daemon:
///
/// 1. TLS context (when asked for) and the update controller's state, before
///    the bind.
/// 2. The server itself.
/// 3. On a LAN bind: UDP discovery beacons, the mDNS advertisement and the
///    LAN push broadcaster. A loopback-only server has nobody on the LAN to
///    tell.
/// 4. Push notifications to connected phones, and cellular push delivery.
/// 5. The update endpoints.
/// 6. The relay uplink, when a relay URL was given.
///
/// A TLS or bind failure throws. Everything after the bind is best-effort:
/// it is logged and the server keeps running without that part.
Future<RunningHostServer> startHostServer({
  required ProviderContainer container,
  required LoggingService logger,
  required String logSource,
  required HostServerConfig config,
}) async {
  final appVersion = container.read(appVersionProvider);
  final stops = <HostStop>[];

  TlsProvisionResult? tls;
  if (config.tlsEnabled) {
    final appData = await resolveSkotiqDataDirectory();
    try {
      tls = await provisionTlsContext(
        appDataDirectory: appData.path,
        certPath: config.tlsCertPath,
        keyPath: config.tlsKeyPath,
      );
      logger.info(
        'TLS provisioning OK: cert=${tls.certificatePath} '
        'spki_sha256=${tls.publicKeyFingerprintSha256} '
        'validity=${tls.validity.notBefore.toUtc().toIso8601String()}..'
        '${tls.validity.notAfter.toUtc().toIso8601String()}',
        source: logSource,
      );
    } catch (e, st) {
      logger.critical(
        'TLS provisioning failed: $e\n$st — refusing to start the server. '
        'Remove --tls to fall back to plain HTTP, or pass --tls-cert + '
        '--tls-key with a hand-issued PEM pair.',
        source: logSource,
      );
      rethrow;
    }
  }

  // The process's one update controller; the server only exposes it.
  UpdateController? updateController;
  try {
    final controller = container.read(updateControllerProvider);
    await controller.bootstrap();
    updateController = controller;
  } catch (e, st) {
    logger.warning(
      'The update controller could not read its state; '
      '/api/system/update/* will be unavailable for this session',
      source: logSource,
      fields: {'error': '$e', 'stack': '$st'},
    );
  }

  final server = HeadlessApiServer(
    port: config.port,
    container: container,
    authToken: config.authToken,
    scopedAuthTokens: config.scopedAuthTokens,
    fineGrainedAuthTokens: config.fineGrainedAuthTokens,
    requireAuth: config.requireAuth,
    allowUnauthenticated: config.allowUnauthenticated,
    bindLocalOnly: config.bindLocalOnly,
    showApiCapturesInPreview: config.showApiCapturesInPreview,
    hostMode: config.hostMode,
    corsAllowedOrigins: config.corsAllowedOrigins,
    pairingPrintCodes: config.pairingPrintCodes,
    pairingMode: config.pairingMode,
    pairingServiceFactory: () => hostPairingService(container),
    tlsContext: tls?.securityContext,
    tlsPublicKeyFingerprint: tls?.publicKeyFingerprintSha256,
    identitySecret: tls != null
        ? null
        : await hostIdentitySecret(
            adminToken: config.authToken,
            dataDirectory: await resolveSkotiqDataDirectory(),
            logger: logger,
            logSource: logSource,
          ),
  );

  try {
    await server.start();
  } catch (_) {
    await server.stop();
    rethrow;
  }
  logger.info(
    'Remote access server started',
    source: logSource,
    fields: {'port': server.actualPort, 'hostMode': config.hostMode.wire},
  );

  // Registered in start order; the stop order is assembled below.
  final serverStops = <HostStop>[
    HostStop('API server', server.stop, endsRigWork: true),
  ];

  // No authentication, and credentials sent in cleartext, are the two ways an
  // operator exposes a rig by accident.
  final securityAdvisories = headlessSecurityAdvisories(
    bindLocalOnly: config.bindLocalOnly,
    hasAuth: server.isAuthRequired,
    tlsEnabled: tls != null,
  );
  for (final advisory in securityAdvisories) {
    logger.warning('SECURITY: $advisory', source: logSource);
  }

  final scheme = server.isTlsActive ? 'https' : 'http';
  final hostName = hostComputerName();
  final advert = HostAdvert(
    hostName: hostName,
    hostMode: config.hostMode,
    version: appVersion.version,
    scheme: scheme,
    fingerprint: server.serverFingerprint,
    authRequired: server.isAuthRequired,
  );

  if (!config.bindLocalOnly) {
    try {
      final beacons = await SkotiqDiscovery.startBroadcasting(
        advert: advert,
        webPort: server.actualPort,
        signalingPort: server.actualPort,
      );
      stops.add(HostStop('discovery socket', () async => beacons.stop()));
      logger.info(
        'UDP discovery broadcasting on port ${SkotiqDiscovery.discoveryPort} '
        '(advertising ${server.actualPort})',
        source: logSource,
      );
    } catch (e) {
      logger.warning(
        'UDP discovery broadcaster failed to start',
        source: logSource,
        fields: {'error': '$e'},
      );
    }

    // Additive to the UDP beacons: most Wi-Fi access points block
    // client-to-client broadcast, and a VPN segment has no broadcast domain.
    if (config.hostMode == SkotiqHostMode.headless) {
      // The appliance installs a static Avahi service file with port 8080 and
      // http; keep it in step with what was actually bound.
      refreshAvahiServiceFile(
        logger: logger,
        port: server.actualPort,
        advert: advert,
      );
    }
    try {
      final registration = MdnsServiceRegistration(
        name: 'Skotiq on $hostName',
        port: server.actualPort,
        txt: advert.toTxt(),
        onWarning: (msg) => logger.warning(msg, source: logSource),
      );
      await registration.start();
      stops.add(HostStop('mDNS advertisement', registration.stop));
      if (registration.isRegistered) {
        logger.info(
          'mDNS advertisement active',
          source: logSource,
          fields: {
            'service': skotiqMdnsServiceType,
            'port': server.actualPort,
            'scheme': scheme,
            'fingerprint': server.serverFingerprint,
          },
        );
      }
    } catch (e, st) {
      logger.warning(
        'mDNS registration failed unexpectedly: $e\n$st',
        source: logSource,
      );
    }

    // The broadcaster's fingerprint is the one paired phones learned at
    // enrollment; that binding is what stops another LAN host forging alerts.
    try {
      final pushBroadcaster = LanPushBroadcaster(
        serverFingerprint: server.serverFingerprint,
        logger: (level, message, {fields}) {
          switch (level) {
            case LanPushLogLevel.info:
              logger.info(message, source: logSource, fields: fields);
            case LanPushLogLevel.warning:
              logger.warning(message, source: logSource, fields: fields);
            case LanPushLogLevel.error:
              logger.error(message, source: logSource, fields: fields);
          }
        },
      );
      server.setLanPushBroadcaster(pushBroadcaster);
      await pushBroadcaster.start();
      logger.info(
        'LAN push broadcaster started',
        source: logSource,
        fields: {
          'port': pushBroadcaster.port,
          'interfaces': pushBroadcaster.activeSinkCount,
        },
      );
    } catch (e, st) {
      // Phones still get critical pushes over the WebSocket while it is up.
      logger.warning(
        'LAN push broadcaster failed to start: $e\n$st',
        source: logSource,
      );
    }
  } else {
    logger.info(
      'Remote access server is loopback-only; LAN discovery, mDNS and the '
      'LAN push broadcaster are skipped',
      source: logSource,
    );
  }

  // Weather aborts, sequence failures and lost guiding reach connected
  // phones as push_notification envelopes.
  try {
    final pushService = container.read(pushNotificationServiceProvider);
    server.setPushNotificationStream(
      pushService.notifications.map((n) => n.toJson()),
    );
  } catch (e, st) {
    // Logged at error: the operator has to know overnight push is off before
    // relying on it.
    logger.error(
      'Failed to wire push notifications: $e\n$st',
      source: logSource,
    );
  }

  // Cellular (FCM/APNs) delivery reaches a phone hours from the rig, so it is
  // wired whatever the bind. With no cloud channel in push_config.json it
  // stays off.
  try {
    final appSupportDir = await resolveSkotiqDataDirectory();
    final delivery = await server.wireRemotePushDelivery(
      appSupportDir: appSupportDir.path,
      log: (message) => logger.info(message, source: logSource),
    );
    logger.info(
      delivery is MockRemotePushDelivery
          ? 'Cellular push delivery wired (mock — no cloud credentials)'
          : delivery == null
          ? 'Cellular push delivery not wired (no channel configured)'
          : 'Cellular push delivery wired (cloud channel configured)',
      source: logSource,
    );
  } catch (e, st) {
    logger.warning(
      'Cellular push delivery failed to wire: $e\n$st',
      source: logSource,
    );
  }

  if (updateController != null) {
    server.setUpdateController(updateController);
    logger.info(
      'OTA update endpoints wired to the remote access server',
      source: logSource,
      fields: {
        'channel': updateController.channel,
        'updateSource': updateController.updateSourceLabel,
      },
    );
    // A build with an update source but no compiled-in
    // SKOTIQ_UPDATE_PUBLIC_KEY looks live (checks succeed) until a download
    // is attempted, where it fails closed. Say so, so it is not mistaken for
    // working OTA.
    if (!updateController.canAuthenticateUpdates) {
      logger.warning(
        'An OTA update source is configured but this build has no trusted '
        'update public key (SKOTIQ_UPDATE_PUBLIC_KEY) compiled in. Update '
        'checks will run, but downloads will be refused (fail-closed). '
        'Provision the vendor public key at build time to enable signed OTA '
        'updates.',
        source: logSource,
        fields: {
          'update_source': updateController.updateSourceLabel,
          'channel': updateController.channel,
        },
      );
    }
  } else {
    logger.info(
      'No update controller; /api/system/update/* will be '
      'unavailable.',
      source: logSource,
    );
  }

  // Dial out to a self-hosted relay so the rig is reachable with no port
  // forwarding. The relay never sees the pairing token in plaintext. A relay
  // that is down leaves LAN access untouched.
  try {
    final uplink = await startRelayUplink(
      args: config.relayArgs,
      logger: logger,
      localPort: server.actualPort,
      onApplianceId: server.setRelayApplianceId,
    );
    if (uplink != null) {
      stops.add(HostStop('relay uplink', uplink.stop));
    }
  } catch (e, st) {
    logger.warning('Relay uplink failed to start: $e\n$st', source: logSource);
  }

  return RunningHostServer._(
    server: server,
    advert: advert,
    tls: tls,
    securityAdvisories: securityAdvisories,
    stopSteps: [
      ...stops,
      HostStop(
        'update controller detach',
        () async => server.setUpdateController(null),
      ),
      ...serverStops,
    ],
  );
}

/// The LAN address a phone on the same network would use, when there is one.
Future<String?> firstLanAddress() async =>
    pickLanAddress(await NetworkInterface.list());

/// The address of [interfaces] the connect banner names: a LAN address before
/// a tailnet one, which only devices on the tailnet reach.
@visibleForTesting
String? pickLanAddress(List<NetworkInterface> interfaces) =>
    LocalAddresses.lanIpv4(interfaces, skipTailnet: true) ??
    LocalAddresses.lanIpv4(interfaces, skipTailnet: false);
