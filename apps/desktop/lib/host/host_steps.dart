import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/skotiq_app.dart';
import 'package:skotiq_app/startup/always_on_services.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart' show EventSeverity;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_updater/skotiq_updater.dart';

import 'package:skotiq_app/services/night_session/night_guide_samples.dart';

import '../desktop_app_bootstrap.dart';
import '../headless/headless_disk_watchdog_bootstrap.dart';
import '../headless_api/handlers/pairing_handlers.dart'
    show operatorPairingCodePath;
import '../headless_api/update_wiring.dart';
import 'host_auto_connect.dart';
import 'host_checkpoint_directory.dart';
import 'host_server.dart';
import 'host_startup.dart';

const _gui = HostKind.gui;
const _daemon = HostKind.daemon;
const _core = HostStartupPhase.core;
const _services = HostStartupPhase.services;

/// How a process that owns the hardware starts, GUI and daemon alike.
///
/// A step runs on both unless it names the one host it is for and says why.
final List<HostStartupStep> hostStartupSteps = [
  HostStartupStep(
    name: 'local backend',
    phase: _core,
    run: (host) async {
      final ready = host.container
          .read(backendProvider.notifier)
          .useLocalBackend();
      host.backendReady = ready;
      // The steps that need the backend wait on [HostStartup.backendReady]
      // and report its failure themselves.
      unawaited(ready.then((_) {}, onError: (_) {}));
    },
  ),
  HostStartupStep(
    name: 'database',
    phase: _core,
    // The daemon refuses to serve without one. The GUI goes on to its window,
    // where the database recovery notice explains what happened.
    fatalFor: {_daemon},
    run: (host) async {
      // Constructing the database opens nothing; one real query makes a
      // missing sqlite runtime or an unreadable file fail here, not as a
      // request that hangs later.
      await host.container
          .read(databaseProvider)
          .customSelect('SELECT 1')
          .getSingle();
    },
  ),
  HostStartupStep(
    name: 'interrupted-work recovery',
    phase: _core,
    needs: ['database'],
    run: _recoverInterruptedWork,
  ),
  HostStartupStep(
    name: 'plugin runtime',
    phase: _core,
    needs: ['database'],
    // Plugin sequence nodes run on the host, so the bundled plugins are
    // registered before anything can start a sequence.
    run: (host) => initializeBundledPluginRuntime(host.container),
  ),
  HostStartupStep(
    name: 'catalog manager',
    phase: _core,
    run: (host) => initializeCatalogManager(host.logger),
  ),
  HostStartupStep(
    name: 'sequencer checkpoints',
    phase: _core,
    // Before the window: its shell asks for an interrupted run as soon as it
    // shows, and the executor finds one only in the directory set here.
    needs: ['local backend', 'database'],
    fatalFor: {_daemon},
    run: (host) async {
      final checkpointDir = await resolveHostCheckpointDirectory(
        logger: host.logger,
      );
      await host.backendReady;
      await host.container
          .read(sequenceExecutorProvider)
          .initializeCheckpoints(checkpointDir.path);
    },
  ),

  HostStartupStep(
    name: 'open plan',
    phase: _core,
    only: _daemon,
    because:
        "the GUI's shell puts the plan back after its checkpoint prompt, "
        'which may load the interrupted run instead; a daemon raises no prompt',
    needs: ['database', 'sequencer checkpoints'],
    run: (host) async {
      final restored = await restoreOpenPlan(host.container.read);
      if (restored != null) {
        host.logger.info(
          'Reopened the plan that was open at the last stop',
          source: host.logSource,
          fields: {'plan': restored.sequence.name, 'unsaved': restored.unsaved},
        );
      }
    },
  ),
  HostStartupStep(
    name: 'automatic backups',
    phase: _services,
    needs: ['database'],
    // The GUI must not hold its other services behind the first backup
    // settings read.
    waitedFor: {_daemon},
    run: (host) async {
      final service = await host.container.read(
        autoSaveLifecycleProvider.future,
      );
      host.onStop('auto-save service', () async => service.stop());
    },
  ),
  HostStartupStep(
    name: 'remote access server',
    phase: _services,
    needs: ['database', 'sequencer checkpoints'],
    fatalFor: {_daemon},
    run: (host) async {
      switch (host.kind) {
        case HostKind.daemon:
          await _startDaemonServer(host);
        case HostKind.gui:
          // The operator can switch Remote Access on and off, and change its
          // port, while the app runs; the server follows the settings.
          final remoteAccess = GuiRemoteAccess(
            container: host.container,
            logger: host.logger,
            launchArgs: host.args,
            forceServe: host.forceServe,
          );
          host.onStop(
            'remote access server',
            remoteAccess.stop,
            endsRigWork: true,
          );
          // Undone first: peers stop being told about the server before
          // anything else stops.
          host.onStop('remote access withdrawal', remoteAccess.withdraw);
          await remoteAccess.start();
      }
    },
  ),
  HostStartupStep(
    name: 'always-on services',
    phase: _services,
    only: _daemon,
    because:
        'a window starts them with its widget tree (SkotiqApp), the same way '
        'for a host, a linked client and the phone app',
    needs: ['local backend'],
    run: (host) async {
      final services = startAlwaysOnServices(
        host.container,
        LaunchRole.hostDaemon,
      );
      host.alwaysOn = services;
      host.onStop('always-on services', () async => services.stop());
    },
  ),
  HostStartupStep(
    name: 'QHY discovery switch',
    phase: _services,
    needs: ['local backend', 'database'],
    // Before anything scans: the auto-connect below enumerates the buses, and
    // that is where a misbehaving QHY SDK hangs.
    run: _followQhyDiscoverySetting,
  ),
  HostStartupStep(
    name: 'active profile in the native store',
    phase: _services,
    needs: ['local backend', 'database'],
    // Whether or not auto-connect then activates a start-up profile.
    run: (host) async {
      await host.backendReady;
      await host.container
          .read(equipmentProfilesProvider.notifier)
          .writeActiveProfileToNativeStore();
    },
  ),
  HostStartupStep(
    name: 'equipment auto-connect',
    phase: _services,
    needs: ['local backend', 'remote access server'],
    // The daemon reports itself running only once its equipment has been
    // tried. A window is usable while devices connect.
    waitedFor: {_daemon},
    run: (host) => hostAutoConnect(
      container: host.container,
      logger: host.logger,
      kind: host.kind,
      backendReady: host.backendReady,
    ),
  ),
  HostStartupStep(
    name: 'update receiver',
    phase: _services,
    // A port that is slow to bind must not hold the GUI's Darkroom work.
    waitedFor: {_daemon},
    run: _startUpdateReceiver,
  ),
  HostStartupStep(
    name: 'disk-space watchdog',
    phase: _services,
    only: _daemon,
    because:
        "a window's runs watch the disk themselves; the daemon also watches "
        'with no run, so its log shows a disk filling overnight',
    run: (host) async {
      final stop = await startDiskSpaceWatchdog(
        container: host.container,
        guard: host.container.read(diskSpaceGuardProvider),
        logger: host.logger,
      );
      if (stop != null) host.onStop('disk watchdog', stop);
    },
  ),
  HostStartupStep(
    name: 'Darkroom work',
    phase: _services,
    needs: ['database'],
    // The shutdown hands a running pass back (HostShutdown).
    run: (host) async {
      resumeDarkroomWork(
        container: host.container,
        logger: host.logger,
        logSource: host.logSource,
      );
    },
  ),
  HostStartupStep(
    name: 'database full check',
    phase: _services,
    // After the server step so a daemon's linked clients hear the notice.
    needs: ['database', 'interrupted-work recovery', 'remote access server'],
    waitedFor: {},
    run: _checkDatabaseInBackground,
  ),
  HostStartupStep(
    name: 'backup replace outcome',
    phase: _services,
    // After the server step so a daemon's linked clients hear the notice.
    needs: ['database', 'remote access server'],
    waitedFor: {},
    run: _announceReplaceOutcome,
  ),
  HostStartupStep(
    name: 'device discovery at launch',
    phase: _services,
    only: _gui,
    because:
        "it fills this window's Equipment screen; a daemon's clients scan "
        'through the API when they open theirs',
    needs: ['local backend'],
    waitedFor: {},
    run: _discoverDevicesAtLaunch,
  ),
  HostStartupStep(
    name: 'night guide trace',
    phase: _services,
    needs: ['local backend'],
    // Reading the trace starts its collector. A host that never opens Tonight
    // and has not yet been asked for night-history would otherwise serve an
    // empty guide graph.
    run: (host) async {
      host.container.read(nightGuideSamplesProvider);
    },
  ),
];

/// Closes the runs and sessions, re-queues the Darkroom jobs and rebuilds the
/// session statistics a dead process left behind.
///
/// Once per process, after the database is known to open and before anything
/// starts or reads a run, a session or a Darkroom job: the recovery treats
/// every row still marked live as residue, so a later call would close this
/// process's own work. A linked client owns no runs and does not call it.
Future<void> _recoverInterruptedWork(HostStartup host) =>
    recoverFromPreviousProcessExit(host.container.read(databaseProvider));

/// How long after start-up the full database check waits, so it does not
/// compete with the reads every screen makes as the app comes up.
const Duration _databaseCheckDelay = Duration(seconds: 5);

/// A full check that passed this recently is not run again at start-up.
/// Zero runs it at every start. It reads the whole database, about 10 s for
/// 360 MB, and an update restarts the app moments after the last one passed.
const Duration _databaseFullCheckSkippedWithin = Duration.zero;

/// Where the time of the last full check that passed is kept.
const String _databaseFullCheckOkKey = 'database.full_check_ok_at';

/// Whether the full check runs, when the last one passed at [lastOk].
@visibleForTesting
bool databaseFullCheckDue({
  required DateTime? lastOk,
  required DateTime now,
  required Duration skippedWithin,
}) {
  if (skippedWithin <= Duration.zero || lastOk == null) return true;
  final since = now.difference(lastOk);
  // A clock set back reads as a check in the future: run it.
  return since.isNegative || since >= skippedWithin;
}

/// The full integrity check the start-up `quick_check` leaves out, run on a
/// copy of the database a few seconds after start, and the one notice it
/// gives. See [DatabaseHealthCheck].
Future<void> _checkDatabaseInBackground(HostStartup host) async {
  var stopping = false;
  Future<void>? checking;
  // Shutdown waits for a check under way, so a REINDEX is never cut off by
  // the database closing underneath it.
  host.onStop('database full check', () async {
    stopping = true;
    await checking;
  });
  await Future<void>.delayed(_databaseCheckDelay);
  if (stopping) return;

  final source = host.logSource;
  final settings = host.container.read(settingsDaoProvider);
  if (_databaseFullCheckSkippedWithin > Duration.zero) {
    final lastOk = DateTime.tryParse(
      await settings.getSetting(_databaseFullCheckOkKey) ?? '',
    );
    if (!databaseFullCheckDue(
      lastOk: lastOk,
      now: DateTime.now(),
      skippedWithin: _databaseFullCheckSkippedWithin,
    )) {
      host.logger.info(
        'Database full check skipped: the last one passed at $lastOk',
        source: source,
      );
      return;
    }
  }

  final check = DatabaseHealthCheck(host.container.read(databaseProvider));
  final started = DateTime.now();
  final run = check.run();
  checking = run.then((_) {}, onError: (_) {});
  final outcome = await run;
  final checkMs = DateTime.now().difference(started).inMilliseconds;

  switch (outcome) {
    case DatabaseHealthy():
      host.logger.info(
        'Database full check: ok',
        source: source,
        fields: {'ms': checkMs},
      );
      await settings.setSetting(
        _databaseFullCheckOkKey,
        DateTime.now().toUtc().toIso8601String(),
      );
    case DatabaseNotChecked(:final reason):
      host.logger.warning(
        'Database full check did not run: $reason',
        source: source,
      );
    case DatabaseIndexRepaired(:final findings):
      host.logger.warning(
        'Database full check found indexes out of step with their tables; '
        'rebuilt them with REINDEX and the check now passes',
        source: source,
        fields: {
          'indexes': findings.indexes.join(', '),
          'found': findings.messages.join('; '),
        },
      );
    case DatabaseRepairAtNextStart(:final findings, :final reindexFailure):
      host.logger.error(
        'Database full check found damage it cannot repair while running; '
        'the next start runs the full check and the start-up recovery',
        source: source,
        fields: {
          'found': findings.messages.join('; '),
          if (reindexFailure != null) 'reindex': reindexFailure,
        },
      );
  }

  final notice = outcome.notice;
  if (notice == null) return;
  host.container.read(hostMutationEventHubProvider).announce(notice.toEvent());
  if (host.kind == HostKind.gui) {
    switch (outcome) {
      case DatabaseIndexRepaired():
        host.container
            .read(uiNotificationProvider.notifier)
            .showSuccess(notice.message, title: notice.title);
      case DatabaseRepairAtNextStart():
        // It asks for something before the next restart: a dialog.
        host.container.read(databaseRepairNoticeProvider.notifier).state =
            notice;
      case DatabaseHealthy() || DatabaseNotChecked():
        break;
    }
  }
}

/// Tells the operator and every linked client, once, what this start did
/// with a backup that was waiting to replace the database. The record stays
/// on the Backup screen until dismissed there.
Future<void> _announceReplaceOutcome(HostStartup host) async {
  final service = host.container.read(backupServiceProvider);
  final outcome = await service.replaceOutcome();
  if (outcome == null || outcome.announced) return;
  await service.markReplaceOutcomeAnnounced();
  final notice = DatabaseHealthNotice(
    title: outcome.restored
        ? 'Database replaced from a backup'
        : 'Database not replaced',
    message: outcome.report,
    severity: outcome.restored ? EventSeverity.info : EventSeverity.warning,
  );
  if (outcome.restored) {
    host.logger.info(notice.message, source: 'BackupService');
  } else {
    host.logger.warning(notice.message, source: 'BackupService');
  }
  host.container.read(hostMutationEventHubProvider).announce(notice.toEvent());
  if (host.kind == HostKind.gui) {
    host.container.read(databaseRepairNoticeProvider.notifier).state = notice;
  }
}

Future<void> _startDaemonServer(HostStartup host) async {
  final config = host.daemonServer!;
  final running = await startHostServer(
    container: host.container,
    logger: host.logger,
    logSource: host.logSource,
    config: config,
  );
  // Teardown runs last-registered first.
  for (final stop in running.stopSteps.reversed) {
    host.onStop(stop.name, stop.action, endsRigWork: stop.endsRigWork);
  }
  await _printConnectBanner(
    running,
    config.bindLocalOnly,
    pairingCodePath: operatorPairingCodePath(host.logger),
    pairingPrintCodes: config.pairingPrintCodes,
  );
}

/// The daemon's console is its only screen: say where to connect. The token
/// is redacted because console output is captured to files.
Future<void> _printConnectBanner(
  RunningHostServer running,
  bool bindLocalOnly, {
  required String? pairingCodePath,
  required bool pairingPrintCodes,
}) async {
  final server = running.server;
  final scheme = server.isTlsActive ? 'https' : 'http';
  final tls = running.tls;
  try {
    final localIp = bindLocalOnly ? null : await firstLanAddress();
    if (localIp != null) {
      stdout.writeln('\n  Mobile devices can connect to:');
      stdout.writeln('    $scheme://$localIp:${server.actualPort}');
      final token = server.effectiveAuthToken;
      if (token != null) {
        stdout.writeln('\n  Authentication required:');
        stdout.writeln('    Authorization: Bearer ${_redactToken(token)}');
      }
    } else {
      stdout.writeln('\n  Headless API is available on this computer only:');
      stdout.writeln('    $scheme://127.0.0.1:${server.actualPort}');
      stdout.writeln(
        '  Phones and other computers cannot reach it. Start with '
        '--require-auth\n'
        '  (each device pairs) or --auth-token to serve the local network.',
      );
    }
    if (tls != null) {
      stdout.writeln(
        '  TLS fingerprint (SPKI SHA-256): ${tls.publicKeyFingerprintSha256}',
      );
    }
    if (pairingCodePath != null) {
      // This daemon has no screen: say where the code a computer asks for
      // goes, before anyone asks.
      stdout.writeln(
        localIp == null
            ? '\n  To link Skotiq on this computer, press Link in it. A code '
                  'it asks for'
            : '\n  To link a computer, press Link on it. A code it asks for',
      );
      stdout.writeln('  is written to $pairingCodePath');
      stdout.writeln(
        pairingPrintCodes
            ? '  and printed here.'
            : '  (start with --pairing-print-codes to see codes here too).',
      );
    }
    if (localIp != null) {
      for (final advisory in running.securityAdvisories) {
        stdout.writeln('\n  WARNING: $advisory');
      }
    }
    stdout.writeln('');
  } catch (e) {
    stdout.writeln('  (local IP details unavailable: $e)');
  }
}

String _redactToken(String token) {
  if (token.length <= 8) return '*' * token.length;
  return '${token.substring(0, 4)}...${token.substring(token.length - 4)}';
}

/// Listens for an update pushed over the LAN and answers the pusher's
/// discovery probe, so `push_update` can find this host.
///
/// A received update goes to the process's update controller, which is what
/// the update dialog and `/api/system/update/*` both show. The receiver runs
/// with Remote Access off too. A build with no update key compiled in cannot
/// verify a push, so it neither listens nor answers.
Future<void> _startUpdateReceiver(HostStartup host) async {
  final logger = host.logger;
  final source = host.logSource;
  final controller = host.container.read(updateControllerProvider);
  final receiver = LanUpdateReceiver(
    currentVersion: host.appVersion.version,
    currentBuildNumber: host.appVersion.buildNumber,
    dataDirectory: resolveSkotiqDataDirectory,
    pushSecret: await getOrCreatePushSecret(logger, logSource: source),
  );
  receiver.onUpdateReceived = (manifest, stagingPath) {
    logger.info(
      'Update received via LAN update push',
      source: source,
      fields: {'version': manifest.version},
    );
    controller.lanUpdateReceived(manifest, stagingPath);
  };
  receiver.onProgress = (received, total, progress, message) {
    logger.debug(
      'LAN update push progress',
      source: source,
      fields: {
        'progress_pct': (progress * 100).toStringAsFixed(1),
        'received': received,
        'total': total,
        'message': message,
      },
    );
  };
  receiver.onError = (error) {
    logger.error(
      'LAN update push error',
      source: source,
      fields: {'error': error},
    );
    controller.lanUpdateFailed(error);
  };
  try {
    await receiver.startServer();
  } catch (e) {
    if (e is LanUpdateKeyMissing) {
      // Unsigned local/development builds deliberately disable LAN updates.
      // This is an expected capability state, not an operational failure.
      logger.info(
        'LAN update receiver disabled for this unsigned build',
        source: source,
      );
    } else {
      logger.warning(
        'LAN update receiver did not start. HTTPS pull updates remain '
        'available.',
        source: source,
        fields: {'error': '$e'},
      );
    }
    return;
  }
  host.onStop('LAN update receiver', receiver.stopServer);
  logger.info(
    'LAN update receiver started on port ${LanUpdateReceiver.pushPort}',
    source: source,
  );
  bool isReceiving() => receiver.versionInfo['isReceiving'] == true;

  if (host.daemonServer?.bindLocalOnly == true) {
    // A loopback-only daemon was asked not to announce itself on the LAN.
    return;
  }

  final responder = await UpdatePushDiscovery.startResponding(
    name: 'Skotiq',
    version: host.appVersion.version,
    buildNumber: host.appVersion.buildNumber,
    isReceivingCallback: isReceiving,
  );
  host.onStop('update push responder', () async => responder.release());
  host.logger.info(
    'Update push discovery responder started',
    source: host.logSource,
  );
}

/// Applies "Look for QHY cameras" to the native SDK layer, which forgets it
/// at every start, and again each time the setting changes, from this
/// computer or from a linked client.
Future<void> _followQhyDiscoverySetting(HostStartup host) async {
  await host.backendReady;
  Future<void> apply(bool enabled) async {
    final backend = host.container.read(backendProvider);
    if (backend is! VendorSdkBackend) return;
    await (backend as VendorSdkBackend).setQhyDiscoveryEnabled(enabled);
    if (!enabled) {
      host.logger.info(
        'QHY cameras are left out of device scans (Settings > Connection)',
        source: host.logSource,
      );
    }
  }

  final settings = await host.container.read(appSettingsProvider.future);
  await apply(settings.qhyDiscoveryEnabled);
  final subscription = host.container.listen<bool?>(
    appSettingsProvider.select((s) => s.valueOrNull?.qhyDiscoveryEnabled),
    (previous, next) {
      if (next != null && next != previous) unawaited(apply(next));
    },
  );
  host.onStop('QHY discovery switch', () async => subscription.close());
}

/// Scans for devices once the window is up, when "Discover devices on
/// launch" is on. Queued behind the first frame so the window never waits
/// for a scan.
Future<void> _discoverDevicesAtLaunch(HostStartup host) async {
  final settings = await host.container.read(appSettingsProvider.future);
  if (!settings.autoDiscoverOnLaunch) {
    host.logger.info(
      'Device discovery at launch is off in settings',
      source: host.logSource,
    );
    return;
  }
  await host.backendReady;
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  await host.container
      .read(unifiedDiscoveryProvider.notifier)
      .discoverAll(
        includeIndi: settings.indiAutoConnect,
        includeAlpaca: settings.alpacaAutoDiscover,
      );
}
