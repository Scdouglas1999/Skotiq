import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/services/night_actions/night_action_controller.dart'
    show nightActionStateProvider;
import 'package:skotiq_app/skotiq_app.dart'
    show
        androidNotificationsAuthorizedProvider,
        iosBackgroundBannerProvider,
        iosCriticalAlertsAuthorizedProvider;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart'
    show NotificationPresentation, PushNotificationConfig;
import 'package:skotiq_core/settings.dart' show AppSettingsState;
import 'package:skotiq_remote_protocol/client.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'foreground_service.dart';
import 'lan_push_notification_receiver.dart';
import 'mobile_event_notifier.dart';
import 'notification_service.dart';
import 'power_service.dart';
import 'saved_servers_service.dart';
import 'package:skotiq_core/utils.dart';

/// Whether the host's Settings → Notifications let [category] reach this
/// phone. [pushConfig] and [settings] count only while [readsHostStore]: until
/// then they are the phone's own store, which no screen edits. A store that
/// has not loaded lets it through.
@visibleForTesting
bool phoneAlertAllowed(
  NotificationCategory category, {
  required bool readsHostStore,
  PushNotificationConfig? pushConfig,
  AppSettingsState? settings,
}) => NotificationPresentation.of(category).reachesPhone(
  pushConfig: readsHostStore ? pushConfig : null,
  settings: readsHostStore ? settings : null,
);

/// Mobile-specific hooks for sequence execution
/// This class listens to sequence state changes and manages foreground service,
/// notifications, and power management for mobile devices
class MobileSequenceHooks {
  final Ref _ref;
  final ImagingForegroundService _foregroundService =
      ImagingForegroundService();
  final MobileNotificationService _notificationService =
      MobileNotificationService();
  final PowerService _powerService = PowerService();
  StreamSubscription<Map<String, dynamic>>? _pushNotificationSubscription;
  MobileEventNotifier? _eventNotifier;
  ProviderSubscription<SkotiqBackend>? _backendSubscription;
  ProviderSubscription<HostNotifications?>? _hostNotificationsSubscription;
  ProviderSubscription<DiscoveredServer?>? _connectedRigSubscription;
  // Held so the host's notification switches stay loaded for [_allows].
  ProviderSubscription<AsyncValue<PushNotificationConfig>>? _pushConfig;
  ProviderSubscription<AsyncValue<AppSettingsState>>? _settings;

  // LAN UDP push notification receiver. Lifecycle is tied to the
  // backend — created when the mobile pairs (NetworkBackend with a saved
  // server fingerprint) and torn down on unpair / disconnect. The
  // receiver feeds verified frames into the same `notifyPush` path used
  // by the WebSocket-delivered copies; the dedup window keyed by frame
  // `id` keeps the OS from showing the same alert twice.
  LanPushNotificationReceiver? _lanPushReceiver;
  StreamSubscription<PushNotificationFrame>? _lanPushSubscription;

  /// Set true once [initialize] has wired up all listeners. Code that
  /// reads this provider for event-driven work should `await
  /// waitUntilInitialized()` before assuming notifications/foreground
  /// service are ready.
  bool _initialized = false;
  final Completer<void> _initializedCompleter = Completer<void>();

  /// Whether [initialize] has finished its full setup.
  bool get initialized => _initialized;

  /// Resolves when [initialize] finishes. Throws the same error that
  /// [initialize] threw if setup failed — callers must handle that
  /// rather than silently proceeding with a half-initialised pipeline.
  Future<void> waitUntilInitialized() => _initializedCompleter.future;

  MobileSequenceHooks(this._ref);

  Future<void> initialize() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      // On desktop / tests there's no foreground service to wire up;
      // the provider is still a valid value so resolve the completer
      // so anything awaiting it doesn't hang.
      _initialized = true;
      if (!_initializedCompleter.isCompleted) {
        _initializedCompleter.complete();
      }
      return;
    }

    await _foregroundService.initialize();
    await _notificationService.initialize();
    await _powerService.initialize();

    // Sync the initial Android POST_NOTIFICATIONS authorization state
    // into the Riverpod provider so the dashboard banner reflects the
    // grant decision from the system prompt that main() triggered.
    // Skipped on iOS — the iOS Critical Alerts state has its own provider
    // and is refreshed by [_refreshCriticalAlertsAuthorization] below.
    if (Platform.isAndroid) {
      final authorized = _notificationService.androidNotificationsAuthorized;
      final notifier = _ref.read(
        androidNotificationsAuthorizedProvider.notifier,
      );
      if (notifier.state != authorized) {
        notifier.state = authorized;
      }
    }

    _powerService.onCriticalBattery = _handleCriticalBattery;
    _powerService.onBatteryWarning = _handleBatteryWarning;

    _ref.listen<SequenceExecutionState>(
      sequenceExecutionStateProvider,
      (previous, next) => _handleExecutionStateChange(previous, next),
    );

    _ref.listen<SequenceProgress>(
      sequenceProgressProvider,
      (previous, next) => _handleProgressUpdate(previous, next),
    );

    // A manual action's hold, or the host's pause reason, comes and goes
    // without a progress change.
    _ref.listen<String?>(
      ongoingPausedForProvider,
      (_, _) =>
          _handleProgressUpdate(null, _ref.read(sequenceProgressProvider)),
    );

    // Build the mobile-direct event notifier and (re)subscribe whenever the
    // backend changes — the FfiBackend stream and the NetworkBackend stream
    // are different controllers, so a reconnect (or a `disconnect` followed
    // by `connect`) needs a fresh subscription.
    _pushConfig = _ref.listen(pushNotificationConfigProvider, (_, _) {});
    _settings = _ref.listen(appSettingsProvider, (_, _) {});
    await _setupEventNotifier();
    _backendSubscription = _ref.listen<SkotiqBackend>(backendProvider, (
      previous,
      next,
    ) {
      _setupEventNotifier();
    });
    // The host's pushes follow its notifications half: a backend listener
    // runs before the half is rebuilt and would still see the old host.
    _hostNotificationsSubscription = _ref.listen<HostNotifications?>(
      linkedHostNotificationsProvider,
      (_, next) => _setupPushNotificationListener(next),
    );

    _setupPushNotificationListener(_ref.read(linkedHostNotificationsProvider));

    // The backend is swapped before the connect flow records the rig it
    // linked to, so the receiver is rebuilt again once it does: its frames
    // are verified against that rig's fingerprint.
    _connectedRigSubscription = _ref.listen<DiscoveredServer?>(
      connectedRigProvider,
      (previous, next) {
        if (previous?.fingerprint == next?.fingerprint) return;
        unawaited(_rebuildLanPushReceiver());
      },
    );

    // A run already under way when the listeners went in changes nothing
    // they would hear.
    _syncImagingSession();

    // Mark fully wired so anything awaiting [waitUntilInitialized] can
    // safely proceed. Code that depends on the foreground service or
    // event notifier being live must gate on this.
    _initialized = true;
    if (!_initializedCompleter.isCompleted) {
      _initializedCompleter.complete();
    }
  }

  /// (Re)build the mobile-direct critical-event subscriber.
  ///
  /// The notifier reads the current backend's `eventStream` so it must be
  /// rebuilt whenever the backend instance changes.
  Future<void> _setupEventNotifier() async {
    await _eventNotifier?.stop();
    final backend = _ref.read(backendProvider);
    // The demo rig raises no alerts worth a phone notification.
    if (backend.hostPlace.offersLink) {
      _eventNotifier = null;
      return;
    }
    final notifier = MobileEventNotifier(
      eventStream: backend.eventStream,
      allows: _allows,
      notificationService: _notificationService,
    );
    notifier.start();
    _eventNotifier = notifier;
  }

  bool _allows(NotificationCategory category) => phoneAlertAllowed(
    category,
    readsHostStore: _ref.read(hostSettingsStoreProvider) != null,
    pushConfig: _pushConfig?.read().valueOrNull,
    settings: _settings?.read().valueOrNull,
  );

  /// Subscribe to push notifications from the desktop server.
  ///
  /// Only activates when connected via NetworkBackend (i.e., mobile controlling
  /// a remote desktop). Push notifications are displayed as local notifications.
  void _setupPushNotificationListener(HostNotifications? hostNotifications) {
    _pushNotificationSubscription?.cancel();
    _pushNotificationSubscription = null;
    if (hostNotifications != null) {
      _pushNotificationSubscription = hostNotifications.pushNotificationStream
          .listen(
            (data) {
              Log.info(
                'Received push notification: ${data['title']}',
                source: 'MobileSequenceHooks',
              );
              // Inform the mobile-direct notifier so it can suppress a duplicate
              // for the same eventType within its dedupe window.
              final eventType = data['eventType'] as String?;
              if (eventType != null) {
                _eventNotifier?.recordPushReceived(eventType);
              }
              // record the WS-delivered frame id so the LAN UDP copy
              // (which carries the same id) is suppressed. The desktop side
              // generates the id during the broadcaster fan-out and stamps
              // BOTH copies with it; without this dedup the user would see two
              // OS notifications for every critical alert.
              final id = data['id'] as String?;
              if (id != null && id.isNotEmpty) {
                _lanPushReceiver?.recordSeenFrameId(id);
              }
              _notificationService.notifyPush(data);
            },
            onError: (error) {
              // Caught + degraded: stream errors mean we miss push notifications
              // until the backend reconnects. Warn so the gap is visible.
              Log.warning(
                'Push notification stream error: $error',
                source: 'MobileSequenceHooks',
              );
            },
          );
    }
    // rebuild the LAN UDP receiver. Lifecycle follows the same
    // backend-change trigger as the WS listener — disconnect tears it
    // down, a paired NetworkBackend starts it. Fire-and-forget because
    // the start() handles its own logging and the rest of the hook
    // wiring should not block on socket bind.
    unawaited(_rebuildLanPushReceiver());
  }

  /// (Re)build the LAN UDP push receiver. Reads the linked rig's
  /// fingerprint (else the saved one), the same fingerprint the desktop's
  /// broadcaster stamps into every frame and derives its HMAC key from. Without a fingerprint we can't verify
  /// anything, so we skip the start entirely instead of running a
  /// receiver that would reject every frame.
  Future<void> _rebuildLanPushReceiver() async {
    await _lanPushSubscription?.cancel();
    _lanPushSubscription = null;
    final existing = _lanPushReceiver;
    _lanPushReceiver = null;
    if (existing != null) {
      await existing.dispose();
    }

    if (!_ref.read(isRemoteModeProvider)) {
      // Local backend (FfiBackend) or DisconnectedBackend — no remote
      // server to listen to. Receiver stays null until the user pairs.
      return;
    }

    final fingerprint = lanPushFingerprint(
      connected: _ref.read(connectedRigProvider),
      saved: await _ref.read(savedServersServiceProvider).current(),
    );
    if (fingerprint == null || fingerprint.isEmpty) {
      Log.warning(
        '[LanPushReceiver] No saved-server fingerprint; LAN UDP push '
        'will not start. Re-pair to capture the fingerprint or fetch it '
        'via /api/info on the next connect.',
        source: 'MobileSequenceHooks',
      );
      return;
    }

    final receiver = LanPushNotificationReceiver(
      serverFingerprint: fingerprint,
    );
    _lanPushSubscription = receiver.incoming.listen(
      (frame) {
        Log.info(
          '[LanPushReceiver] Frame ${frame.id} (${frame.severity}) — '
          '${frame.title}',
          source: 'MobileSequenceHooks',
        );
        // Build the legacy data shape that notifyPush expects.
        final eventType = frame.data['eventType'] as String?;
        final category = frame.data['category'] as String?;
        // Carried through because the UDP copy and the WebSocket copy of one
        // push must open the same screen: the dedup below suppresses whichever
        // arrives second, so a deep link dropped here would be lost outright
        // whenever the LAN frame wins the race.
        final deepLink = frame.data['deepLink'] as String?;
        final priority = switch (frame.severity) {
          'critical' => 'critical',
          'warning' => 'high',
          _ => 'normal',
        };
        // Suppress the mobile-direct notifier's own fire for this event
        // type — the OS notification we're about to surface IS the user
        // signal.
        if (eventType != null) {
          _eventNotifier?.recordPushReceived(eventType);
        }
        _notificationService.notifyPush(<String, dynamic>{
          'title': frame.title,
          'body': frame.body,
          'priority': priority,
          if (eventType != null) 'eventType': eventType,
          if (category != null) 'category': category,
          if (deepLink != null) 'deepLink': deepLink,
          'timestamp': frame.timestamp.millisecondsSinceEpoch,
          'id': frame.id,
          'source': 'lan_udp',
        });
      },
      onError: (Object e, StackTrace st) {
        Log.error(
          '[LanPushReceiver] frame stream error: $e',
          source: 'MobileSequenceHooks',
          error: e,
          stackTrace: st,
        );
      },
    );
    _lanPushReceiver = receiver;
    await receiver.start();
  }

  void _handleExecutionStateChange(
    SequenceExecutionState? previous,
    SequenceExecutionState next,
  ) {
    if (next == SequenceExecutionState.running &&
        previous == SequenceExecutionState.paused &&
        _sessionHeld) {
      unawaited(_powerService.acquireWakeLock());
    }
    // The banner stays up while the run executes, holds, recovers or has not
    // settled its stop.
    _setIosBackgroundBanner(switch (next) {
      SequenceExecutionState.running ||
      SequenceExecutionState.paused ||
      SequenceExecutionState.stopping ||
      SequenceExecutionState.finalizing => Platform.isIOS,
      SequenceExecutionState.recovering ||
      SequenceExecutionState.stopFailed ||
      SequenceExecutionState.cleanupFailed => true,
      SequenceExecutionState.idle ||
      SequenceExecutionState.completed ||
      SequenceExecutionState.failed => false,
    });
    _syncImagingSession();
  }

  /// Whether this phone holds the run's imaging session: the wake lock and,
  /// on Android, the foreground service with its ongoing notification.
  bool _sessionHeld = false;
  Future<void> _sessionWork = Future<void>.value();

  /// Brings the imaging session in line with the run as the phone sees it now,
  /// whatever it saw before: a phone that starts, restarts or relinks while a
  /// run is under way takes the session up just as one that saw it start.
  void _syncImagingSession() {
    _sessionWork = _sessionWork.then((_) => _applyImagingSession()).catchError((
      Object e,
      StackTrace st,
    ) {
      Log.error(
        'Imaging session update failed: $e',
        source: 'MobileSequenceHooks',
        error: e,
        stackTrace: st,
      );
    });
  }

  Future<void> _applyImagingSession() async {
    final exec = _ref.read(sequenceExecutionStateProvider);
    final progress = _ref.read(sequenceProgressProvider);
    final sequence = _ref.read(currentSequenceProvider);
    switch (imagingSessionChange(held: _sessionHeld, exec: exec)) {
      case ImagingSessionChange.start:
        _sessionHeld = true;
        await _startImagingSession(
          name: sequence?.name ?? progress.currentTarget ?? 'Skotiq run',
          totalExposures: progress.totalExposures > 0 || sequence == null
              ? progress.totalExposures
              : sequence.totalExposures,
        );
      case ImagingSessionChange.finish:
        _sessionHeld = false;
        await _stopImagingSession(
          sequenceCompleted: true,
          completedExposures: progress.completedExposures,
          targetName: progress.currentTarget ?? sequence?.name ?? 'Unknown',
        );
      case ImagingSessionChange.end:
        _sessionHeld = false;
        await _stopImagingSession(sequenceCompleted: false);
      case ImagingSessionChange.keep:
        break;
    }
    if (_foregroundService.isRunning) {
      _foregroundService.updateProgress(
        exec,
        progress,
        pausedFor: _ref.read(ongoingPausedForProvider),
      );
    }
  }

  /// Toggle the iOS-only "honest banner" advisory. No-op on Android (where
  /// the foreground service keeps monitoring alive).
  ///
  /// Also refreshes the Critical Alerts authorization state so the banner
  /// can adapt its copy: if Critical Alerts are granted, safety events will
  /// still wake the device even while the app is suspended; if not, the
  /// banner needs to warn the operator that alerts may be silenced by
  /// Focus / DnD / the ringer switch.
  void _setIosBackgroundBanner(bool visible) {
    final desired = Platform.isIOS && visible;
    final notifier = _ref.read(iosBackgroundBannerProvider.notifier);
    if (notifier.state != desired) {
      notifier.state = desired;
    }
    if (Platform.isIOS && desired) {
      // Fire-and-forget: surface the current authorization state into the
      // provider as soon as the platform answers. We don't await because
      // banner visibility shouldn't block on a platform channel call.
      unawaited(_refreshCriticalAlertsAuthorization());
    }
  }

  Future<void> _refreshCriticalAlertsAuthorization() async {
    try {
      final authorized = await _notificationService
          .refreshCriticalAlertsAuthorization();
      final notifier = _ref.read(iosCriticalAlertsAuthorizedProvider.notifier);
      if (notifier.state != authorized) {
        notifier.state = authorized;
      }
    } catch (e, st) {
      // Don't swallow — surface so we know if the platform channel is
      // misbehaving. We still let the banner stay in its default (worst-
      // case "not authorized") state.
      Log.error(
        'Failed to refresh iOS critical-alerts authorization: $e',
        source: 'MobileSequenceHooks',
        error: e,
        stackTrace: st,
      );
    }
  }

  /// Re-query the Android POST_NOTIFICATIONS permission and update the
  /// banner-state provider. Call this on app resume so the banner
  /// disappears when the user grants the permission from system settings
  /// and returns to the app. No-op on non-Android.
  Future<void> refreshAndroidNotificationsAuthorization() async {
    if (!Platform.isAndroid) return;
    try {
      final authorized = await _notificationService
          .refreshAndroidNotificationsAuthorization();
      final notifier = _ref.read(
        androidNotificationsAuthorizedProvider.notifier,
      );
      if (notifier.state != authorized) {
        notifier.state = authorized;
      }
    } catch (e, st) {
      Log.error(
        'Failed to refresh Android notifications authorization: $e',
        source: 'MobileSequenceHooks',
        error: e,
        stackTrace: st,
      );
    }
  }

  void _handleProgressUpdate(
    SequenceProgress? previous,
    SequenceProgress next,
  ) {
    if (_foregroundService.isRunning) {
      _foregroundService.updateProgress(
        _ref.read(sequenceExecutionStateProvider),
        next,
        pausedFor: _ref.read(ongoingPausedForProvider),
      );
    }
  }

  Future<void> _startImagingSession({
    required String name,
    required int totalExposures,
  }) async {
    Log.info(
      'Starting imaging session for $name',
      source: 'MobileSequenceHooks',
    );

    // Start power management (wake lock + battery monitoring)
    await _powerService.startImagingSession();

    // Start foreground service (keeps app alive in background)
    if (Platform.isAndroid) {
      await _foregroundService.startService(
        targetName: name,
        totalExposures: totalExposures,
      );
    }
  }

  /// A failed run is told by [MobileEventNotifier] from the run's `Failed`
  /// event, with its reason; only a finished run is told here.
  Future<void> _stopImagingSession({
    required bool sequenceCompleted,
    String? targetName,
    int? completedExposures,
  }) async {
    Log.info(
      'Stopping imaging session (completed: $sequenceCompleted)',
      source: 'MobileSequenceHooks',
    );

    await _powerService.stopImagingSession();

    // Stop foreground service and show completion notification
    if (Platform.isAndroid) {
      await _foregroundService.stopService(
        sequenceCompleted: sequenceCompleted,
      );
    } else if (sequenceCompleted) {
      // On iOS, manually send notification since we don't have foreground service
      await _notificationService.notifySequenceComplete(
        targetName ?? 'Unknown',
        completedExposures ?? 0,
      );
    }
  }

  /// The critical-battery callback, for tests.
  @visibleForTesting
  Future<void> handleCriticalBatteryForTesting() => _handleCriticalBattery();

  /// The phone's battery reached critical. That says nothing about the rig,
  /// so nothing is paused or stopped (owner decision 2026-10-06: only a risk
  /// to the hardware pauses a run by itself). PowerService has
  /// already shown the low-battery notification.
  Future<void> _handleCriticalBattery() async {
    Log.warning(
      'Critical phone battery; the run is left running',
      source: 'MobileSequenceHooks',
    );
  }

  void _handleBatteryWarning(BatteryWarningLevel level) {
    // Warnings are already sent by PowerService via MobileNotificationService
    // This callback is for any additional handling
    Log.warning('Battery warning: $level', source: 'MobileSequenceHooks');
  }

  Future<void> dispose() async {
    await _pushNotificationSubscription?.cancel();
    _pushNotificationSubscription = null;
    _backendSubscription?.close();
    _backendSubscription = null;
    _connectedRigSubscription?.close();
    _connectedRigSubscription = null;
    _hostNotificationsSubscription?.close();
    _hostNotificationsSubscription = null;
    _pushConfig?.close();
    _pushConfig = null;
    _settings?.close();
    _settings = null;
    await _eventNotifier?.stop();
    _eventNotifier = null;
    // tear down the LAN UDP receiver. dispose() closes the
    // controller so any caller still listening on `incoming` gets a
    // done event instead of dangling.
    await _lanPushSubscription?.cancel();
    _lanPushSubscription = null;
    final lanReceiver = _lanPushReceiver;
    _lanPushReceiver = null;
    if (lanReceiver != null) {
      await lanReceiver.dispose();
    }
    await _powerService.dispose();
  }
}

/// `initialize()` is fire-and-forget here, so its failures are routed
/// explicitly to [LoggingService.error] and `developer.log` — a bare
/// `hooks.initialize()` would let the foreground service, notifications and
/// power management fail with no signal at all. Consumers see the failure
/// through [MobileSequenceHooks.waitUntilInitialized]'s timeout.
final mobileSequenceHooksProvider = Provider<MobileSequenceHooks>((ref) {
  final hooks = MobileSequenceHooks(ref);

  // Initialise on creation. Errors are logged, then propagated via the
  // completer so anyone awaiting [waitUntilInitialized] sees them too.
  unawaited(
    hooks.initialize().then(
      (_) {
        Log.debug(
          'MobileSequenceHooks initialized',
          source: 'MobileSequenceHooks',
        );
      },
      onError: (error, stackTrace) {
        Log.error(
          'MobileSequenceHooks initialize failed: $error',
          source: 'MobileSequenceHooks',
          error: error,
          stackTrace: stackTrace is StackTrace ? stackTrace : null,
        );
        // Propagate to anyone awaiting the completer so they don't hang.
        if (!hooks._initializedCompleter.isCompleted) {
          hooks._initializedCompleter.completeError(
            error,
            stackTrace is StackTrace ? stackTrace : StackTrace.current,
          );
        }
      },
    ),
  );

  ref.onDispose(() {
    hooks.dispose();
  });

  return hooks;
});

/// The fingerprint LAN push frames are verified against: the rig this phone
/// is linked to. The saved server's stands in only when it is the same rig
/// and the link did not carry one (a relay link saves no server, and a phone
/// that switched rigs still holds the previous rig's).
@visibleForTesting
String? lanPushFingerprint({
  required DiscoveredServer? connected,
  required DiscoveredServer? saved,
}) {
  if (connected == null) return saved?.fingerprint;
  if (connected.fingerprint case final fingerprint?
      when fingerprint.isNotEmpty) {
    return fingerprint;
  }
  final sameRig =
      saved != null &&
      saved.host == connected.host &&
      saved.webPort == connected.webPort;
  return sameRig ? saved.fingerprint : null;
}

/// What the phone's imaging session does next.
enum ImagingSessionChange {
  /// Take it up for a run that is under way.
  start,

  /// Leave it as it is.
  keep,

  /// Release it for a run that finished, and say so.
  finish,

  /// Release it for a run that ended any other way.
  end,
}

/// The session is held while the run executes, holds or recovers, and kept
/// until a stop settles; a finished run releases it with its completion
/// notice, a failed or stopped one without.
@visibleForTesting
ImagingSessionChange imagingSessionChange({
  required bool held,
  required SequenceExecutionState exec,
}) {
  if (exec.isLive) {
    return held ? ImagingSessionChange.keep : ImagingSessionChange.start;
  }
  if (!held) return ImagingSessionChange.keep;
  return switch (exec) {
    SequenceExecutionState.completed => ImagingSessionChange.finish,
    SequenceExecutionState.idle ||
    SequenceExecutionState.failed => ImagingSessionChange.end,
    _ => ImagingSessionChange.keep,
  };
}

/// What a paused run is paused for, for the ongoing notification: the manual
/// action that holds it, else why it paused in the host's words, as the run
/// band shows it. Null while the run is not paused.
final ongoingPausedForProvider = Provider<String?>((ref) {
  if (ref.watch(sequenceExecutionStateProvider) !=
      SequenceExecutionState.paused) {
    return null;
  }
  return ongoingHoldText(
        held: ref.watch(runHeldByActionProvider),
        action: ref.watch(nightActionStateProvider.select((s) => s.active)),
      ) ??
      ref.watch(runPauseReasonProvider);
});
