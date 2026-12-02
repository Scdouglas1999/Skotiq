import 'dart:async';

import 'package:skotiq_core/backend.dart' show typedEventFromWire;
import 'package:skotiq_core/bridge_events.dart'
    show EventPayload_PolarAlignmentStatus;
import 'package:skotiq_core/models.dart';

import 'notification_service.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/wire.dart' show SessionOwnershipEvent;
import 'package:skotiq_remote_protocol/wire_models.dart' show JobOperation;

/// Subscribes to the backend's `SkotiqEvent` stream and converts critical
/// events into local OS notifications via [MobileNotificationService].
///
/// This is the mobile-direct path. The desktop also runs a
/// `PushNotificationService` that ships pre-formatted alerts over the
/// WebSocket; that path remains for advisory pings the mobile cannot
/// reconstruct (e.g., a server admin firing a manual test). But all
/// critical-event coverage now goes through this notifier so the mobile
/// app surfaces alarms even when desktop push is disabled or the desktop
/// crashes mid-publish.
///
/// Each alert obeys the host's Settings → Notifications: its phone-push row
/// and its built-in alert switch ([NotificationPresentation.reachesPhone]).
class MobileEventNotifier {
  MobileEventNotifier({
    required Stream<SkotiqEvent> eventStream,
    bool Function(NotificationCategory category)? allows,
    MobileNotificationSink? notificationService,
  }) : _eventStream = eventStream,
       _allows = allows ?? _allowAll,
       _notifications = notificationService ?? MobileNotificationService();

  final Stream<SkotiqEvent> _eventStream;

  /// Whether the host's switches let a [NotificationCategory] reach the
  /// phone.
  final bool Function(NotificationCategory category) _allows;

  static bool _allowAll(NotificationCategory _) => true;
  final MobileNotificationSink _notifications;

  StreamSubscription<SkotiqEvent>? _subscription;

  /// The last time each notification category fired, so a repeat inside
  /// its window does not buzz the phone twice (a device that reconnects and
  /// drops again at once sends two disconnects).
  final Map<String, DateTime> _lastFired = <String, DateTime>{};

  /// The events the phone has told, by [SkotiqEvent.identity], with when. A
  /// direct alert is not raised for an event the host's push already told
  /// (their order is not fixed); a push after the direct alert posts under
  /// the same notification id and replaces it with the host's wording.
  final Map<String, DateTime> _told = <String, DateTime>{};

  /// The last host push per category storage key among pushes that name no
  /// event (a notice the host raised from its own state, not from one event):
  /// a direct alert of that category inside [_pushDedupeWindow] is skipped.
  final Map<String, DateTime> _lastEventlessPush = <String, DateTime>{};

  final ConnectingDevices _connecting = ConnectingDevices();
  final GuideStarEpisodes _guideStar = GuideStarEpisodes();

  static const Duration _repeatWindow = Duration(seconds: 5);

  /// How long an event stays remembered as told.
  static const Duration _toldMemory = Duration(minutes: 10);
  static const Duration _pushDedupeWindow = Duration(seconds: 10);

  void start() {
    _subscription?.cancel();
    _subscription = _eventStream.listen(
      _handle,
      onError: (Object error, StackTrace st) {
        // Stream errors mean we miss critical events until the backend
        // reconnects. Log loudly; we already get a synthetic
        // `BackendReconnected` event when the WS comes back.
        Log.error(
          '[MobileEventNotifier] Event stream error: $error',
          source: 'MobileEventNotifier',
          error: error,
          stackTrace: st,
        );
      },
    );
    Log.info(
      '[MobileEventNotifier] Subscribed to backend event stream',
      source: 'MobileEventNotifier',
    );
  }

  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
  }

  /// Called by the push listener for every host push: the event the push
  /// names ([sourceEvent]) is told. A push that names none is remembered by
  /// its [eventType], the category storage key the host fills in.
  void recordPushReceived(String? sourceEvent, {String? eventType}) {
    if (sourceEvent != null) {
      _markTold(sourceEvent);
    } else if (eventType != null && eventType.isNotEmpty) {
      _lastEventlessPush[eventType] = DateTime.now();
    }
  }

  bool _eventlessPushCovers(String key) {
    final last = _lastEventlessPush[key];
    return last != null && DateTime.now().difference(last) < _pushDedupeWindow;
  }

  /// Remembers [identity] as told; false when it already was.
  bool _markTold(String identity) {
    final now = DateTime.now();
    _told.removeWhere((_, at) => now.difference(at) > _toldMemory);
    if (_told.containsKey(identity)) return false;
    _told[identity] = now;
    return true;
  }

  bool _firedRecently(String key, Duration window) {
    final last = _lastFired[key];
    if (last == null) return false;
    return DateTime.now().difference(last) < window;
  }

  void _markFired(String key) {
    _lastFired[key] = DateTime.now();
  }

  Future<void> _handle(SkotiqEvent event) async {
    try {
      // Followed for every event: a device's `Connecting` decides whether
      // its later `Error` is a failed connect or a lost device.
      final failedConnect = _connecting.isFailedConnect(event);
      final guideStar = _guideStar.observe(event);
      if (guideStar != null) {
        await _notifyCategory(guideStar, event);
        return;
      }
      switch (event.category) {
        case EventCategory.job:
          await _handleJob(event);
          return;
        case EventCategory.polarAlignment:
          await _handlePolarAlignment(event);
          return;
        case EventCategory.session:
          await _handleSession(event);
          return;
        default:
      }
      // Whoever asked for the connect is told why it failed.
      if (failedConnect) return;
      final classified = NotificationEventClassifier.classify(event);
      if (classified != null) await _notifyCategory(classified, event);
    } catch (e, st) {
      // Catching here keeps a malformed event from killing the subscriber.
      // We log loudly because a missed notification IS a failure mode.
      Log.error(
        '[MobileEventNotifier] Failed to dispatch ${event.eventType}: $e',
        source: 'MobileEventNotifier',
        error: e,
        stackTrace: st,
      );
    }
  }

  /// Wake the phone for [classified] when its category is one the phone
  /// alerts on directly and the host's switches let it through. The title and
  /// body are the ones the host's own notifications use for the category.
  Future<void> _notifyCategory(
    ClassifiedNotification classified,
    SkotiqEvent event,
  ) async {
    final category = classified.category;
    final presentation = NotificationPresentation.of(category);
    // The rest reach the phone through the host's push, or on screens of
    // their own.
    if (presentation.phone?.direct != true) return;
    final context = NotificationContext(classified.context);
    final title = renderNotificationTemplate(presentation.title, context);
    final body = renderNotificationTemplate(presentation.body, context);
    final values = classified.context;
    final sink = _notifications;
    final (window, send) = switch (category) {
      NotificationCategory.weatherUnsafe => (
        _repeatWindow,
        () => sink.notifySafety(title: title, body: body),
      ),
      NotificationCategory.guidingLost => (
        _repeatWindow,
        () => sink.notifyGuidingLost(body),
      ),
      NotificationCategory.guidingRecovered => (
        _repeatWindow,
        () => sink.notifyGuidingRecovered(body),
      ),
      NotificationCategory.exposureFailed => (
        _repeatWindow,
        () => sink.notifyExposureFailed(body),
      ),
      NotificationCategory.equipmentDisconnected => (
        _repeatWindow,
        () => sink.notifyEquipmentDisconnected(
          values['equipment.device_type'] ?? '',
          values['equipment.device_name'] ?? '',
        ),
      ),
      NotificationCategory.autofocusFailed ||
      NotificationCategory.autofocusContinued => (
        _repeatWindow,
        sink.notifyAutofocusFailed,
      ),
      NotificationCategory.targetCompleted => (
        _repeatWindow,
        () => sink.notifyTargetCompleted(values['target.name'] ?? ''),
      ),
      NotificationCategory.meridianFlipPerformed => (
        _repeatWindow,
        () => sink.notifyMeridianFlip(
          values['flip.target'] ?? '',
          DateTime.now(),
        ),
      ),
      // The run's own alarms reach the phone from the host's events as well
      // as by the host's push, so a host whose push is off still pages it.
      NotificationCategory.sequenceFailed ||
      NotificationCategory.recoveryGaveUp => (
        _repeatWindow,
        () => sink.notifySequenceFailed(title: title, body: body),
      ),
      NotificationCategory.mountFault => (
        _repeatWindow,
        () => sink.notifyMountFault(title: title, body: body),
      ),
      NotificationCategory.diskSpaceLow => (
        const Duration(minutes: 5),
        () => sink.notifyLowDiskSpace(body),
      ),
      _ => (_repeatWindow, null),
    };
    if (send == null || !_allows(category)) return;
    final key = category.storageKey;
    if (_firedRecently(key, window)) return;
    if (_eventlessPushCovers(key)) return;
    if (!_markTold(event.identity)) return;
    await send();
    _markFired(key);
  }

  /// job lifecycle events. A long-running operation registered
  /// in `JobManager` emits five event types in this category:
  ///
  ///   JobStarted | JobProgress | JobCompleted | JobFailed | JobCancelled
  ///
  /// Only `JobFailed` warrants a notification. The other four are noise on
  /// a mobile companion:
  ///
  ///   * JobStarted / JobProgress — a single plate-solve fires dozens of
  ///     these in a few seconds; the sequencer page already shows live
  ///     progress, and buzzing the phone every tick is user-hostile.
  ///   * JobCompleted — success is the expected outcome of every job we
  ///     queue. The downstream event the operator actually cares about
  ///     (e.g. TargetCompleted, sequencer state changes) is already
  ///     covered by the category alerts.
  ///   * JobCancelled — the user themselves almost always triggered the
  ///     cancel, so they already know.
  Future<void> _handleJob(SkotiqEvent event) async {
    if (event.eventType != 'JobFailed') {
      // Drop JobStarted/JobProgress/JobCompleted/JobCancelled entirely.
      // No log spam: these are normal and we explicitly chose not to
      // surface them.
      return;
    }

    final operation = (event.data['operation'] as String?) ?? '';
    final errorObj = event.data['error'];
    final errorMessage = errorObj is Map
        ? (errorObj['message'] as String? ?? 'Job failed')
        : (event.data['message'] as String? ??
              event.data['reason'] as String? ??
              'Job failed');

    final key = 'job:$operation:JobFailed';
    if (_firedRecently(key, _repeatWindow)) return;
    if (_told.containsKey(event.identity)) return;

    switch (JobOperation.fromWire(operation)) {
      // Every autofocus sweep publishes its outcome, which
      // [NotificationEventClassifier] tells; the job's end would tell it
      // twice.
      case JobOperation.autofocus:
        return;
      case JobOperation.plateSolve:
        if (!_allows(NotificationCategory.exposureFailed)) return;
        await _notifications.notifyPlateSolveFailed(errorMessage);
        _markFired(key);
        _markTold(event.identity);
      case JobOperation.centerOnTarget:
        if (!_allows(NotificationCategory.exposureFailed)) return;
        await _notifications.notifyCenteringFailed(errorMessage);
        _markFired(key);
        _markTold(event.identity);
      case final JobOperation job:
        // The host's own jobs a client started; gated on the same "exposure
        // failed" switch as the imaging failures.
        if (!_allows(NotificationCategory.exposureFailed)) return;
        await _notifications.notifyHostJobFailed(
          title: _hostJobTitle(job),
          message: errorMessage,
        );
        _markFired(key);
        _markTold(event.identity);
      case null:
        // No alert for these. Logged so a failure the phone does not alert
        // is still visible in mobile logs.
        Log.warning(
          '[MobileEventNotifier] JobFailed for unhandled operation '
          '"$operation": $errorMessage',
          source: 'MobileEventNotifier',
        );
    }
  }

  /// The title a failed host job is announced under.
  static String _hostJobTitle(JobOperation job) => switch (job) {
    JobOperation.postSessionIntegrate ||
    JobOperation.postSessionDrizzle ||
    JobOperation.postSessionAnalyzeNight ||
    JobOperation.postSessionBuildMasterFlat ||
    JobOperation.postSessionColorCalibrate ||
    JobOperation.postSessionDetectStars ||
    JobOperation.postSessionExtractBackground ||
    JobOperation.postSessionMasterAccumulate => 'Dawn processing failed',
    JobOperation.mosaicIntegrate ||
    JobOperation.mosaicStitch => 'Mosaic processing failed',
    JobOperation.stackAndShare => 'Stack & Share failed',
    JobOperation.liveStackAddFrames => 'Live stack catch-up failed',
    JobOperation.updateCheck ||
    JobOperation.updateDownload ||
    JobOperation.updateApply ||
    JobOperation.updateRollback => 'Update failed',
    JobOperation.catalogDownload => 'Catalog download failed',
    JobOperation.backfillThumbnails => 'Thumbnail backfill failed',
    JobOperation.backlashCalibration => 'Backlash calibration failed',
    JobOperation.plateSolve => 'Plate solve failed',
    JobOperation.centerOnTarget => 'Centering failed',
    JobOperation.autofocus => 'Autofocus failed',
  };

  /// A polar alignment that ends in error pages the phone: the operator may
  /// have walked off mid-routine. Its own status event says so (phase
  /// `error`); polar alignment is not a host job. Gated on the same
  /// "exposure failed" switch as the imaging failures.
  Future<void> _handlePolarAlignment(SkotiqEvent event) async {
    final payload = typedEventFromWire(event)?.payload;
    if (payload case EventPayload_PolarAlignmentStatus(
      :final field0,
    ) when polarAlignPhaseFromWire(field0.phase) == PolarAlignPhase.error) {
      if (!_allows(NotificationCategory.exposureFailed)) return;
      const key = 'polar-alignment:error';
      if (_firedRecently(key, _repeatWindow)) return;
      await _notifications.notifyPolarAlignmentFailed(
        polarAlignFailureReason(field0.status),
      );
      _markFired(key);
      _markTold(event.identity);
    }
  }

  /// session-ownership lifecycle events. Four event types:
  ///
  ///   OwnershipClaimed   - the user themselves likely triggered this on
  ///                        another device. Ignored.
  ///   OwnershipReleased  - voluntary release; the user knows. Ignored.
  ///   OwnershipTakenOver - another client forced a take-over while we
  ///                        held the slot. User-visible: their next
  ///                        action will start returning 409s otherwise.
  ///   OwnershipAutoReleased - heartbeat timed out and the slot was
  ///                           freed. Informational, low priority.
  ///
  /// Note: these events fan out to *all* connected clients, including the
  /// one whose ownership changed. We deliberately don't try to filter to
  /// "events about me" here — the headless server already filtered
  /// before broadcasting (a take-over event reaches the previous owner;
  /// the new owner's own claim doesn't generate a separate displaced
  /// event for them).
  Future<void> _handleSession(SkotiqEvent event) async {
    final key = 'session:${event.eventType}';
    if (_firedRecently(key, _repeatWindow)) return;
    if (_told.containsKey(event.identity)) return;

    switch (SessionOwnershipEvent.fromWire(event.eventType)) {
      case SessionOwnershipEvent.takenOver:
        final clientName = event.data['clientName'] as String?;
        final reason = event.data['reason'] as String?;
        await _notifications.notifyOwnershipTakenOver(
          displacingClientName: clientName,
          reason: reason,
        );
        _markFired(key);
        _markTold(event.identity);
      case SessionOwnershipEvent.autoReleased:
        final reason = event.data['reason'] as String? ?? 'heartbeat timeout';
        await _notifications.notifyOwnershipAutoReleased(reason);
        _markFired(key);
        _markTold(event.identity);
      case SessionOwnershipEvent.claimed || SessionOwnershipEvent.released:
        // The local user almost certainly triggered these. No notification.
        break;
      case null:
        Log.warning(
          '[MobileEventNotifier] Unknown session event "${event.eventType}"',
          source: 'MobileEventNotifier',
        );
    }
  }
}
