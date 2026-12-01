import '../../backend/bridge_event_union.dart' as sk;
import '../../backend/bridge_events.dart' as sk;
import '../../models/backend/event_types.dart';
import '../../models/notification/notification_categories.dart';
import '../../settings/app_settings_state.g.dart';
import 'event_classifier.dart';
import 'notification_router.dart';

/// The core event category of a typed event's category, as a phone push
/// carries it.
EventCategory coreEventCategoryOf(sk.EventCategory category) =>
    switch (category) {
      sk.EventCategory.equipment => EventCategory.equipment,
      sk.EventCategory.imaging => EventCategory.imaging,
      sk.EventCategory.guiding => EventCategory.guiding,
      sk.EventCategory.sequencer => EventCategory.sequencer,
      sk.EventCategory.safety => EventCategory.safety,
      sk.EventCategory.system => EventCategory.system,
      sk.EventCategory.polarAlignment => EventCategory.polarAlignment,
    };

/// Who sounds and pages a critical alert, by Settings → Notifications
/// "Critical problems during a run". The app shows the banner; this decides
/// the sound and the phone page.
class CriticalAlertPolicy {
  const CriticalAlertPolicy(this.settings);

  /// Null until the settings have loaded.
  final AppSettingsState? settings;

  /// The sound a critical alert plays, or null for none.
  String? get sound {
    final s = settings;
    if (s == null || !s.audibleAlertsOnCritical) return null;
    return s.criticalAlertSound == 'none' ? null : s.criticalAlertSound;
  }

  /// Whether a critical alert pages the phone; [whenUnloaded] before the
  /// settings have loaded.
  bool pages({required bool whenUnloaded}) =>
      settings?.pushCriticalAlerts ?? whenUnloaded;

  /// The category under which the router tells [event] on its own from the
  /// event stream, for the critical events it tells; null for the ones it has
  /// no notice for (a generic system error, a FITS save failure), which the
  /// caller pages itself. A failed step is told as the run's failure.
  static NotificationCategory? routerCategoryOf(
    sk.SkotiqEvent event,
  ) => switch (event.payload) {
    sk.EventPayload_Imaging(field0: final v) => switch (v) {
      sk.ImagingEvent_ExposureFailed() || sk.ImagingEvent_ExposureFailedOld() =>
        NotificationCategory.exposureFailed,
      _ => null,
    },
    sk.EventPayload_Safety(field0: final v) => switch (v) {
      sk.SafetyEvent_WeatherUnsafe() ||
      sk.SafetyEvent_EmergencyStop() => NotificationCategory.weatherUnsafe,
      sk.SafetyEvent_MountMotionFault() ||
      sk.SafetyEvent_MountPositionUnknown() => NotificationCategory.mountFault,
      _ => null,
    },
    sk.EventPayload_System(field0: final v) => switch (v) {
      sk.SystemEvent_DiskSpaceLow() => NotificationCategory.diskSpaceLow,
      _ => null,
    },
    sk.EventPayload_Sequencer(field0: final v) => switch (v) {
      sk.SequencerEvent_Error(kind: final kind)
          when kind == sk.SequencerErrorKind.stepFailed =>
        NotificationCategory.sequenceFailed,
      sk.SequencerEvent_Failed() => NotificationCategory.sequenceFailed,
      sk.SequencerEvent_Stopped() => NotificationCategory.sequenceStopped,
      sk.SequencerEvent_Recovery(stage: sk.RecoveryStage_GaveUp()) =>
        NotificationCategory.recoveryGaveUp,
      _ => null,
    },
    // A critical guiding or equipment event the router tells only for
    // some event types; the caller pages it and the router's content
    // dedup folds a matching copy, since a duplicate page is safer than
    // none.
    _ => null,
  };

  /// True when the router pages [event] itself under the operator's own
  /// rules, so no one else may page it. With the phone push turned off for
  /// the category, the caller pages instead, so a critical event is paged by
  /// someone. A stop is always the router's: only its stop arbiter knows who
  /// stopped the run, and the operator's own stop pages nobody.
  static bool routerPagesItself(
    NotificationRouter router,
    sk.SkotiqEvent event,
  ) {
    final category = routerCategoryOf(event);
    if (category == null) return false;
    if (category == NotificationCategory.sequenceStopped) return true;
    // A failed step is told by the run's failure, at that notice's own level.
    final told =
        event.payload is sk.EventPayload_Sequencer &&
        (event.payload as sk.EventPayload_Sequencer).field0
            is sk.SequencerEvent_Error;
    return router.wouldPush(
      category,
      severity: told
          ? category.defaultSeverity
          : EventSeverity.values.byName(event.severity.name),
    );
  }

  /// True when the router pages a [category] notice itself under the
  /// operator's rules, at the category's own severity.
  static bool routerPagesCategory(
    NotificationRouter router,
    NotificationCategory category,
  ) => router.wouldPush(category, severity: category.defaultSeverity);

  /// Page the phone for the critical [event] unless the router pages it
  /// itself; true when it paged. [title] and [body] are the alert's own
  /// words.
  static bool pageEvent(
    NotificationRouter router,
    sk.SkotiqEvent event, {
    required String title,
    required String body,
  }) {
    if (routerPagesItself(router, event)) return false;
    router.routeCriticalPush(
      title: title,
      body: body,
      eventType:
          (routerCategoryOf(event) ??
                  NotificationEventClassifier.categoryOf(event))
              ?.storageKey ??
          sk.skotiqEventDisplayTitle(event),
      eventCategory: coreEventCategoryOf(event.category),
    );
    return true;
  }
}
