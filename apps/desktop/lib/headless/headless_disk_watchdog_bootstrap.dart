import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart' show RunStopOrigin;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';

const _headlessLogSource = 'HeadlessMain';

/// The daemon's always-on disk-space watch on the configured capture path,
/// so the operator's logs show a disk filling overnight even with no run.
/// Follows the capture path setting. Returns how to stop it, or null when no
/// capture path is set.
Future<Future<void> Function()?> startDiskSpaceWatchdog({
  required ProviderContainer container,
  required DiskSpaceGuardService guard,
  required LoggingService logger,
}) async {
  final settings = await container.read(appSettingsProvider.future);
  final initialPath = settings.imageOutputPath;
  if (initialPath.isEmpty) {
    logger.warning(
      'Disk-space watchdog disabled: no capture directory configured. '
      'Set the capture path in App Settings to enable overnight disk-fill '
      'protection.',
      source: _headlessLogSource,
    );
    return null;
  }

  DiskSpaceWatch watchPath(String path) => guard.watch(
    capturePath: path,
    onEvent: (event) => unawaited(_onEvent(container, logger, event)),
  );

  var watch = watchPath(initialPath);
  logger.info(
    'Disk-space watchdog started for capturePath=$initialPath',
    source: _headlessLogSource,
  );

  var currentPath = initialPath;
  final settingsSubscription = container.listen(appSettingsProvider, (
    previous,
    next,
  ) {
    final path = next.valueOrNull?.imageOutputPath;
    if (path == null || path.isEmpty || path == currentPath) return;
    currentPath = path;
    watch.release();
    watch = watchPath(path);
    logger.info(
      'Disk-space watchdog re-targeted to capturePath=$path after a '
      'capture-directory settings change',
      source: _headlessLogSource,
    );
  });

  return () async {
    settingsSubscription.close();
    watch.release();
  };
}

Future<void> _onEvent(
  ProviderContainer container,
  LoggingService logger,
  DiskSpaceWatchdogEvent event,
) async {
  switch (event.severity) {
    case DiskSpaceSeverity.blocking:
      logger.critical(
        '[disk-watchdog] BLOCKING: ${event.message} — '
        'commanding sequencer to stop.',
        source: _headlessLogSource,
      );
      try {
        final backend = container.read(sequencerBackendProvider);
        // A disk-full abort is nobody's press: the origin keeps the
        // executor from recording (unsilenceably) 'Operator: stop' on
        // an appliance where nobody is at the keyboard.
        await backend.sequencerStop(origin: RunStopOrigin.diskWatchdog.wire);
        logger.info(
          '[disk-watchdog] Sequencer stop command issued successfully',
          source: _headlessLogSource,
        );
      } catch (e, st) {
        logger.error(
          '[disk-watchdog] Sequencer stop failed: $e\n$st — '
          'the next exposure will likely write a truncated FITS frame '
          'before the OS fails the write outright.',
          source: _headlessLogSource,
        );
      }
    case DiskSpaceSeverity.warning:
      logger.warning(
        '[disk-watchdog] ${event.message}',
        source: _headlessLogSource,
      );
    case DiskSpaceSeverity.info:
      logger.info(
        '[disk-watchdog] ${event.message}',
        source: _headlessLogSource,
      );
  }
}
