import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart'
    show SequenceExecutionStateCapabilities;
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
    onEvent: (event) => unawaited(_onEvent(container, guard, logger, event)),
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

/// Logs every event. During a run whose executor holds no watch of its own
/// (one loaded and started over the API), the run's reaction runs here.
Future<void> _onEvent(
  ProviderContainer container,
  DiskSpaceGuardService guard,
  LoggingService logger,
  DiskSpaceWatchdogEvent event,
) async {
  final message = '[disk-watchdog] ${event.message}';
  switch (event.severity) {
    case DiskSpaceSeverity.blocking:
      logger.critical(message, source: _headlessLogSource);
    case DiskSpaceSeverity.warning:
      logger.warning(message, source: _headlessLogSource);
    case DiskSpaceSeverity.info:
      logger.info(message, source: _headlessLogSource);
  }
  if (guard.runIsWatching) return;
  if (!container.read(sequenceExecutionStateProvider).ownsHardware) return;
  await container.read(diskSpaceRunReactionProvider)(event);
}
