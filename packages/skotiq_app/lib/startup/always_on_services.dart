import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';

import '../services/depthlock_hint_dismissal.dart';
import '../services/run_critical_alerts.dart';
import 'location_sync_service.dart';
import '../services/night_session/night_scheduler_picks.dart';

const _everyRole = {
  LaunchRole.hostGui,
  LaunchRole.hostDaemon,
  LaunchRole.linkedClient,
  LaunchRole.mobile,
};

/// Roles with a screen and a person in front of it.
const _windows = {
  LaunchRole.hostGui,
  LaunchRole.linkedClient,
  LaunchRole.mobile
};

/// Roles that own the hardware and the database.
const _hosts = {LaunchRole.hostGui, LaunchRole.hostDaemon};

/// A provider that does its work only while something listens to it, and
/// which must therefore be listened to for the life of the app.
class AlwaysOnService {
  const AlwaysOnService(this.name, this.provider, this.roles, this.does);

  final String name;
  final ProviderListenable<Object?> provider;
  final Set<LaunchRole> roles;

  /// What stops happening when this is not running.
  final String does;
}

/// Every always-on service and the roles that run it.
///
/// This table is the only place a side-effect provider is switched on for the
/// life of the app. A provider that is merely defined, or watched by one
/// screen, runs only while that screen is open: that is how the USB
/// disconnect log, hotplug refresh and the recovery alerts came to exist
/// without ever running.
///
/// Stopping: each entry is held by a container subscription, closed by
/// [AlwaysOnServices.stop]; the provider's own `onDispose` releases what it
/// holds when the container is disposed.
final List<AlwaysOnService> alwaysOnServices = [
  AlwaysOnService(
    'run configuration',
    runConfigSyncProvider,
    _hosts,
    'the sequencer, and frames saved by hand, follow the settings: the file '
        'format and camera raw file, dither, autofocus, park, retries, '
        'grading, recovery and the rest a run reads',
  ),
  // Notifications and alerts.
  AlwaysOnService(
    'notification router',
    notificationRouterProvider,
    _everyRole,
    'in-app banners everywhere; Discord, email, Telegram, Pushover, MQTT and '
        'webhook delivery on a host',
  ),
  AlwaysOnService(
    'push notification queue',
    pushNotificationServiceProvider,
    _everyRole,
    'the queue the remote access server delivers to paired phones',
  ),
  AlwaysOnService(
    'plugin events',
    pluginHostEventsProvider,
    // Plugins run where the hardware is.
    _hosts,
    'weather readings and focuser moves reach the plugins that listen for '
        'them (the Weather Logger, when it is turned on)',
  ),
  AlwaysOnService(
    'error toasts',
    errorNotificationBridgeProvider,
    _windows,
    'backend errors and warnings shown as toasts on every screen',
  ),
  AlwaysOnService(
    'critical run alerts',
    runCriticalAlertsProvider,
    _everyRole,
    "Tonight's critical banner, and the alerts the sound and the phone push "
        'follow',
  ),
  AlwaysOnService(
    'critical alert sound',
    runCriticalAlertSoundProvider,
    _windows,
    'the alert sound on a critical run event (Settings: audible alerts)',
  ),
  AlwaysOnService(
    'critical alert push',
    runCriticalAlertPushProvider,
    // Phones are paired with the host; a client has no queue to deliver from.
    _hosts,
    'the phone alert on a critical run event (Settings: push critical alerts)',
  ),
  AlwaysOnService(
    'mount guard alarm',
    mountGuardAlarmProvider,
    _windows,
    'the alarm when the mount moves on its own or loses its position',
  ),
  AlwaysOnService(
    'mount guard settings',
    mountGuardSettingsSyncProvider,
    _hosts,
    "the native guard following the operator's solve-sync-resume choice",
  ),

  AlwaysOnService(
    'catalog download source',
    catalogDownloadSourceSyncProvider,
    _everyRole,
    'catalog downloads using the mirror set in Settings > Catalogs',
  ),

  // Recovery.
  AlwaysOnService(
    'recovery events',
    recoveryEventBridgeProvider,
    _everyRole,
    'the recovery banner, the recovering run state and the recovery history '
        'the session record keeps',
  ),
  AlwaysOnService(
    'recovery sound',
    recoveryAudibleBridgeProvider,
    // A daemon has nobody in front of it to hear a sound.
    _windows,
    'the alert sound when a run enters recovery (Settings: audible alerts)',
  ),
  AlwaysOnService(
    'recovery push',
    recoveryPushBridgeProvider,
    // Phones are paired with the host; a client has no queue to deliver from.
    _hosts,
    'the phone alert when a run enters and leaves recovery '
        '(Settings: push critical alerts)',
  ),

  // Equipment.
  AlwaysOnService(
    'device events',
    deviceServiceProvider,
    // On a client too: it was built only when a screen first read it, so
    // which screens had been opened decided whether a disconnect was shown.
    _everyRole,
    'device disconnects, reconnects and heartbeat health reaching the '
        'device cards, and a mount command showing its result at once',
  ),
  AlwaysOnService(
    'USB disconnect log',
    usbDisconnectEventBridgeProvider,
    _everyRole,
    'the disconnect count in session diagnostics, equipment health and '
        "Tonight's session numbers",
  ),
  AlwaysOnService(
    'connect check marks',
    unverifiedDeviceFieldsProvider,
    _everyRole,
    'the device cards marking what the connect check could not verify',
  ),
  AlwaysOnService(
    'hotplug discovery refresh',
    hotplugEventBridgeProvider,
    _everyRole,
    'device lists refreshing when a device is plugged in or removed',
  ),
  AlwaysOnService(
    'capability refresh on connect',
    capabilityRefreshOnConnectProvider,
    _hosts,
    'fresh device capabilities after a reconnect',
  ),
  AlwaysOnService(
    'camera preset seed',
    cameraPresetsSeedOnConnectProvider,
    _hosts,
    'the unity gain preset seeded the first time a camera connects',
  ),
  AlwaysOnService(
    'science camera values',
    scienceCameraAutoConfigProvider,
    _everyRole,
    'read noise, gain and saturation kept in step with the connected camera',
  ),
  AlwaysOnService(
    'focuser temperature compensation',
    focuserTempCompensationProvider,
    _hosts,
    'focus following temperature outside a sequence (off until enabled)',
  ),
  AlwaysOnService(
    'run autofocus outcomes',
    runAutofocusOutcomeRecorderProvider,
    _hosts,
    "each focus a run's autofocus finds joining its filter's temperature "
        'focus model',
  ),
  AlwaysOnService(
    'cover and panel status',
    coverCalibratorStatusPollerProvider,
    _everyRole,
    'cover and flat panel state, which no driver reports on its own',
  ),
  AlwaysOnService(
    'switch channels',
    switchChannelPollerProvider,
    _everyRole,
    'switch channel state, which no driver reports on its own',
  ),

  // Meridian flip.
  AlwaysOnService(
    'meridian flip telemetry',
    meridianFlipTelemetryProvider,
    _hosts,
    'native flip steps on the shared flip state',
  ),
  AlwaysOnService(
    'meridian flip disconnect guard',
    meridianFlipDisconnectGuardProvider,
    _everyRole,
    'an in-flight flip ending when the mount drops offline',
  ),
  AlwaysOnService(
    'standalone meridian monitor',
    meridianFlipStandaloneMonitorProvider,
    _everyRole,
    'the meridian alert outside a sequence (off until enabled)',
  ),

  // Guiding.
  AlwaysOnService(
    'guide calibration record',
    guideCalibrationRecordProvider,
    _hosts,
    'the age of the guide calibration, and a calibration made on another '
        'setup or site, read before the guide panel or the API asks',
  ),
  AlwaysOnService(
    'site marked new',
    siteMarkedNewAtProvider,
    _hosts,
    'the pre-flight check that a polar alignment was made before the rig '
        'moved, read before the first check',
  ),
  AlwaysOnService(
    'guider stop reason',
    guidingStopReasonProvider,
    _hosts,
    'why the guider is stopped, for the run status and linked clients, '
        'with no guiding screen built',
  ),

  // Run and session.
  AlwaysOnService(
    'session frames seed',
    sessionNightSeedProvider,
    _everyRole,
    "the night's frames list rebuilt from the database after a restart",
  ),
  AlwaysOnService(
    'autofocus and centering frames',
    autofocusPreviewFeederProvider,
    _everyRole,
    'autofocus, centering and polar alignment frames reaching the main image',
  ),
  AlwaysOnService(
    'run grading',
    runGradingProvider,
    _windows,
    "the run's frame verdicts and reject streak from the run's first frame, "
        'whether or not a screen showing them was open',
  ),
  AlwaysOnService(
    'run exposure decisions',
    runAdaptiveExposureProvider,
    _windows,
    "the run's sky-brightness exposure decisions from the run's start",
  ),
  AlwaysOnService(
    'night narrator',
    narratorServiceProvider,
    // Narration is written for a screen; a daemon's clients run their own.
    _windows,
    'the Night Narrator detectors for the active session',
  ),
  AlwaysOnService(
    'night-end automation',
    nightEndCoordinatorProvider,
    _everyRole,
    'the night-end build, delivery and morning message when a run ends',
  ),
  AlwaysOnService(
    'end-of-night calibration',
    endOfNightCalibrationCoordinatorProvider,
    _everyRole,
    "calibration frames starting when the night's imaging ends",
  ),
  AlwaysOnService(
    'scheduler re-evaluation',
    schedulerAutoReevalProvider,
    _windows,
    'the target queue re-scoring when targets, goals or constraints change',
  ),
  AlwaysOnService(
    'scheduler picks',
    schedulerPicksProvider,
    _windows,
    "Tonight naming the Target Scheduler's pick after the event history "
        'has moved past it',
  ),
  AlwaysOnService(
    'co-imaging baton',
    coImagingBatonSchedulerProvider,
    _everyRole,
    'a shared session handing the night east as the target sets',
  ),
  AlwaysOnService(
    'live stacking kill switch',
    liveStackingKillSwitchBridgeProvider,
    _hosts,
    '"Disable broadcast everywhere" applying from the first moment',
  ),
  AlwaysOnService(
    'Home Assistant discovery',
    homeAssistantDiscoveryProvider,
    _hosts,
    'the observatory published as Home Assistant entities (off until enabled)',
  ),
  AlwaysOnService(
    'open plan kept',
    openPlanLifecycleProvider,
    // A daemon's plan is the one its clients opened on it.
    _hosts,
    'the plan open in the editor coming back after a restart',
  ),

  // Host and client kept in step.
  AlwaysOnService(
    'runtime mirror',
    hostRuntimeMirrorProvider,
    // A host GUI linked to another rig publishes nothing; the provider waits
    // for its own rig to be back.
    _hosts,
    'devices, guider, open plan, solves, centering, autofocus and the frame '
        'on screen published to linked clients',
  ),
  AlwaysOnService(
    'runtime reports (client)',
    clientRuntimeReporterProvider,
    _windows,
    'results a client computes reaching the host and the other clients',
  ),
  AlwaysOnService(
    'camera exposure',
    hostExposureFollowProvider,
    _hosts,
    'the camera card and countdown showing the frames of a run and captures '
        'a client or the API started, on the host and on its clients',
  ),
  AlwaysOnService(
    'host local sync',
    hostLocalSyncProvider,
    // It refreshes what a host window shows after a client changed it.
    _windows,
    "a host window following changes a client made through the server",
  ),
  AlwaysOnService(
    'remote session sync',
    remoteSessionSyncProvider,
    _windows,
    "a client mirroring the host's profiles, devices and run",
  ),
  AlwaysOnService(
    'sequence library sync',
    sequenceLibrarySyncProvider,
    _windows,
    "a client's saved plans list following the host's",
  ),
  AlwaysOnService(
    'sequence editor sync (client)',
    remoteSequenceEditorSyncProvider,
    _windows,
    "a client's Builder following the host's open plan",
  ),
  AlwaysOnService(
    'DepthLock tip dismissal',
    depthLockHintDismissalSyncProvider,
    _windows,
    'a dismissed DepthLock tip staying dismissed on both ends of a link',
  ),

  AlwaysOnService(
    'location sync',
    locationSyncProvider,
    // The native sequencer and mounts read the site from the native store,
    // on a daemon too; the sync itself runs only where the rig is.
    _everyRole,
    "the host's native site following the site in Settings",
  ),
  AlwaysOnService(
    'weather notices',
    weatherNoticesProvider,
    _hosts,
    'unsafe weather, its end, and clouds coming and clearing told once each',
  ),
];

/// The always-on services running in one container.
class AlwaysOnServices {
  AlwaysOnServices._(this.role, this._subscriptions, this.running);

  final LaunchRole role;
  final List<ProviderSubscription<Object?>> _subscriptions;

  /// Names of the services that started, in table order.
  final List<String> running;

  /// Stops keeping the services alive. Safe to call more than once.
  void stop() {
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    _subscriptions.clear();
  }
}

/// Starts every service [role] runs, plus [platformServices] (for services
/// that live in an app and cannot be named from this package).
///
/// Each is listened to, not read: a provider that was only read is not rebuilt
/// when what it watches changes (a backend swap), and would quietly stop.
/// One service failing to start is logged and does not stop the others.
AlwaysOnServices startAlwaysOnServices(
  ProviderContainer container,
  LaunchRole role, {
  List<AlwaysOnService>? services,
  List<AlwaysOnService> platformServices = const [],
}) {
  final logger = container.read(loggingServiceProvider);
  final subscriptions = <ProviderSubscription<Object?>>[];
  final running = <String>[];

  for (final service in [
    ...services ?? alwaysOnServices,
    ...platformServices
  ]) {
    if (!service.roles.contains(role)) continue;
    void failed(Object error, StackTrace stack) {
      logger.error(
        'Always-on service "${service.name}" failed: $error. Not running: '
        '${service.does}.',
        source: 'AlwaysOnServices',
        fields: {'stack': '$stack'},
      );
    }

    try {
      subscriptions.add(
        container.listen<Object?>(
          service.provider,
          (_, __) {},
          onError: failed,
        ),
      );
      running.add(service.name);
    } catch (error, stack) {
      failed(error, stack);
    }
  }

  logger.info(
    'Always-on services started',
    source: 'AlwaysOnServices',
    fields: {'role': role.name, 'count': running.length},
  );
  return AlwaysOnServices._(role, subscriptions, running);
}
