import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/startup/app_overrides.dart';

import 'desktop_logging_init.dart';
import 'desktop_shutdown_safing.dart';
import 'host/host_server_config.dart';
import 'host/host_session_record.dart';
import 'host/host_shutdown.dart';
import 'host/host_pairing.dart';
import 'host/host_startup.dart';
import 'host/host_steps.dart';
import 'launch_arguments.dart';
import 'startup_timeline.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';

const _headlessLogSource = 'HeadlessMain';

/// The headless host: no window, driven by the phone app, a linked desktop or
/// the API. `skotiq --headless --help` lists its options and environment
/// variables. Read elsewhere, and so not in that list: `SKOTIQ_DATA_DIR`
/// (native persistence root), `SKOTIQ_DATABASE_DIR` (database directory, for
/// systemd/Pi installs under /var/lib/skotiq) and `SKOTIQ_BROWSE_ROOTS`
/// (`Name=/path;...` directories a client may browse).
void main(List<String> args) async {
  Log.listen();
  startupTimeline.mark('headless main');
  WidgetsFlutterBinding.ensureInitialized();
  await answerLaunchArguments(
    args,
    LaunchMode.headless,
    version: loadDesktopAppVersion,
  );

  // Operator-facing stdout banner. The LoggingService isn't bootable yet
  // (no ProviderContainer), so write directly to stdout. Once the logger
  // is initialised below, all subsequent diagnostics route through it.
  stdout.writeln('Skotiq - Headless Mode');
  stdout.writeln('==============================');

  LoggingService? logger;
  ProviderContainer? container;
  HostStartup? host;
  HostSessionLog? session;

  Future<void> safeRigForShutdown() async {
    final activeContainer = container;
    if (activeContainer == null) return;
    await safeRigForHostShutdown(
      activeContainer,
      reason: 'Headless host is stopping',
    );
  }

  // Every start-up step registered how it stops; they are undone last
  // started first, and the container goes last of all. That order withdraws
  // discovery, mDNS and the relay before the server's socket closes and
  // detaches the update controller before the server stops.
  List<HostStop> buildTeardownSteps() => [
    ...?host?.teardownSteps,
    HostStop('provider container', () async => container?.dispose()),
  ];

  HostShutdown buildShutdown() => HostShutdown(
    session: session,
    safeRig: safeRigForShutdown,
    stops: buildTeardownSteps,
    releaseDarkroomJobs: () async => container
        ?.read(dawnAutopilotServiceProvider)
        .releaseRunningJobsForShutdown(),
    exitProcess: exit,
    onInfo: (message, {error}) => logger?.info(
      error == null ? message : '$message: $error',
      source: _headlessLogSource,
    ),
    onCritical: (message, {error}) => logger?.critical(
      error == null ? message : '$message: $error',
      source: _headlessLogSource,
    ),
    onStderr: stderr.writeln,
  );

  try {
    final appVersion = await loadDesktopAppVersion();
    stdout.writeln('Initializing native bridge and data directories...');
    final bootPaths = await startDesktopProcess();
    stdout.writeln('[OK] Native bridge initialized');
    stdout.writeln('[OK] Data directory: ${bootPaths.dataDirectory}');
    stdout.writeln('[OK] Profile and settings storage initialized');

    stdout.writeln('Initializing services...');
    final activeContainer = container = ProviderContainer(
      overrides: [
        launchRoleProvider.overrideWithValue(LaunchRole.hostDaemon),
        ...appProviderOverrides(appVersion),
        ...hostPairingOverrides(),
      ],
    );
    final runtimeLogger = activeContainer.read(loggingServiceProvider);
    logger = runtimeLogger;
    await runtimeLogger.ensureInitialized();
    startupTimeline.mark('logger');
    session = _startSessionRecord(
      bootPaths.dataDirectory,
      appVersion,
      runtimeLogger,
    );

    final startup = host = HostStartup(
      kind: HostKind.daemon,
      container: activeContainer,
      logger: runtimeLogger,
      logSource: _headlessLogSource,
      appVersion: appVersion,
      args: args,
      daemonServer: HostServerConfig.fromCommandLine(args),
    );
    await runHostStartup(startup, HostStartupPhase.core, hostStartupSteps);
    await runHostStartup(startup, HostStartupPhase.services, hostStartupSteps);
    startupTimeline.mark('running');

    // Operator-facing console message announcing service readiness. Logged
    // through the structured logger too so it shows up in log files alongside
    // the timestamped service-started events.
    stdout.writeln('\nSkotiq is running in headless mode.');
    stdout.writeln('Press Ctrl+C to stop.\n');
    runtimeLogger.info(
      'Headless mode running; waiting for SIGINT/SIGTERM',
      source: _headlessLogSource,
    );
    startupTimeline.log(runtimeLogger, _headlessLogSource, 'Start-up timeline');

    buildShutdown().watchSignals([
      ProcessSignal.sigint,
      if (!Platform.isWindows) ProcessSignal.sigterm,
    ], exitCode: 0);

    // The signal handlers above end the process.
    await Completer<void>().future;
  } catch (e, stackTrace) {
    logger?.critical(
      'Error starting headless mode: $e\n$stackTrace',
      source: _headlessLogSource,
    );
    // Always also surface to stderr — if the logger itself failed to
    // initialise (the path that often triggers this catch), the operator
    // still needs to see why the daemon refused to start.
    stderr.writeln('Error starting headless mode: $e');
    stderr.writeln('Stack trace: $stackTrace');
    // A start-up failure can land after hardware auto-connect and after any
    // subset of network services has started: safe the hardware and stop
    // what started, then exit non-zero.
    await buildShutdown().stop('Startup failed', exitCode: 1);
  }
}

/// Reports how the previous daemon session ended and stamps this one as
/// running.
HostSessionLog _startSessionRecord(
  String dataDirectory,
  AppVersionInfo appVersion,
  LoggingService logger,
) {
  final session = HostSessionLog(
    recordFile: hostSessionRecordFile(dataDirectory, HostKind.daemon),
    onCritical: (message, {error}) => logger.critical(
      error == null ? message : '$message: $error',
      source: _headlessLogSource,
    ),
    version: appVersion.version,
    pid: pid,
  );
  final previous = session.readPreviousSession();
  final report = previousSessionShutdownReport(
    previous,
    thisLaunchOwnsRig: true,
  );
  if (previous != null && report != null) {
    logger.error(
      report.message,
      source: _headlessLogSource,
      fields: {
        'endedAt': previous.at.toIso8601String(),
        if (previous.version != null) 'version': previous.version!,
        'lastError': previous.lastError ?? 'none recorded',
      },
    );
  }
  session.markRunning();
  session.recordFrameworkErrors();
  return session;
}
