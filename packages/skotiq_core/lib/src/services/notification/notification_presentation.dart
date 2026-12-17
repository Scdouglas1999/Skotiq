// How each notification category is presented, in one table.
//
// A new [NotificationCategory] is one entry in [NotificationPresentation.of]:
// the switch is exhaustive, so the compiler names the missing entry.

import 'package:skotiq_remote_protocol/wire.dart' show NotificationPayloadType;

import '../../models/backend/event_types.dart';
import '../../models/notification/notification_categories.dart';
import '../../settings/app_settings_state.g.dart';
import '../push_notification_service.dart';
import 'built_in_alerts.dart';

/// The color family a message is shown in.
enum NotificationTone {
  alert(0xEF4444),
  caution(0xF59E0B),
  good(0x22C55E),
  neutral(0x6366F1);

  /// Discord embed side-bar color.
  final int discordColor;
  const NotificationTone(this.discordColor);

  static NotificationTone ofSeverity(EventSeverity severity) =>
      switch (severity) {
        EventSeverity.critical || EventSeverity.error => alert,
        EventSeverity.warning => caution,
        EventSeverity.info => neutral,
      };
}

/// What a category sends to paired phones: the wire priority, and the
/// per-event switch in [PushNotificationConfig] that can mute it (null when
/// the routing-matrix row is its only control).
class PhonePush {
  final PushNotificationPriority priority;
  final PushToggle? toggle;

  const PhonePush(this.priority, [this.toggle]);
}

/// The phone's own notification slot for a category. A later notice in the
/// same slot replaces the earlier one, whether it came from the host's push or
/// from the phone's own reading of the event.
enum PhoneAlertSlot {
  sequenceComplete(100),
  sequenceFailed(101),
  meridianFlip(102),
  lowDiskSpace(103),
  safety(105),
  guidingLost(106),
  exposureFailed(107),
  autofocusFailed(108),
  equipmentDisconnected(109),
  targetCompleted(110),
  mountFault(117),
  recovery(119);

  /// The phone's notification id.
  final int id;
  const PhoneAlertSlot(this.id);
}

/// How loudly the phone shows a category: its notification channel.
enum PhoneAlertTier { info, warning, sequence, critical, criticalAlarm }

/// How the phone shows a category in its own slot.
class PhoneAlert {
  final PhoneAlertSlot slot;
  final PhoneAlertTier tier;

  /// Where a tap lands.
  final NotificationPayloadType tap;

  /// The phone tells it from the host's event itself as well as from the
  /// host's push, so a host whose push is off still reaches the phone.
  final bool direct;

  const PhoneAlert(this.slot, this.tier, this.tap, {this.direct = false});
}

class NotificationPresentation {
  /// Default title and body templates, used when the routing rule carries no
  /// template of its own.
  final String title;
  final String body;

  /// Fixed tone, or null when the tone follows the message's own severity
  /// (the sender of a `custom` message decides what it is).
  final NotificationTone? tone;

  /// Shown as a success banner in-app rather than a plain info banner.
  final bool inAppSuccess;

  /// Null for the categories the phone feed does not escalate.
  final PhonePush? push;

  /// The coarse event category a phone push carries on the wire.
  final EventCategory eventCategory;

  /// How long the in-app banner stays up; null for the banner's default.
  final Duration? inAppDuration;

  /// The Settings → Notifications switch that silences this category, or null
  /// when its routing row is its only switch.
  final NotificationEvent? builtInSwitch;

  /// How the phone shows it in a slot of its own; null for a plain push.
  final PhoneAlert? phone;

  const NotificationPresentation({
    required this.title,
    required this.body,
    required this.eventCategory,
    this.tone = NotificationTone.neutral,
    bool? inAppSuccess,
    this.push,
    this.inAppDuration,
    this.builtInSwitch,
    this.phone,
  }) : inAppSuccess = inAppSuccess ?? identical(tone, NotificationTone.good);

  NotificationTone toneAt(EventSeverity severity) =>
      tone ?? NotificationTone.ofSeverity(severity);

  static const _critical = PushNotificationPriority.critical;
  static const _normal = PushNotificationPriority.normal;

  /// Whether Settings → Notifications lets this notice reach a phone: its
  /// phone-push row and its built-in alert switch. A switch whose store has
  /// not loaded lets it through. The master push switch is not consulted:
  /// it stops the host's sending, not the phone's own reading of the event.
  bool reachesPhone({
    PushNotificationConfig? pushConfig,
    AppSettingsState? settings,
  }) {
    final toggle = push?.toggle;
    if (toggle != null && pushConfig != null && !pushConfig.allows(toggle)) {
      return false;
    }
    final family = builtInSwitch;
    return family == null ||
        settings == null ||
        builtInAlertOn(family, settings);
  }

  static NotificationPresentation of(
    NotificationCategory category,
  ) => switch (category) {
    NotificationCategory.sequenceStarted => const NotificationPresentation(
      title: 'Sequence started',
      body: 'Sequence started at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
    ),
    NotificationCategory.sequenceCompleted => const NotificationPresentation(
      title: 'Sequence complete',
      body: 'Sequence completed successfully at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.sequenceComplete,
        PhoneAlertTier.sequence,
        NotificationPayloadType.sequenceComplete,
      ),
      tone: NotificationTone.good,
      push: PhonePush(_normal, PushToggle.sequenceCompleted),
    ),
    NotificationCategory.sequenceFailed => const NotificationPresentation(
      title: 'Sequence failed',
      body: 'Sequence aborted at \${time.local_clock}. \${failure.reason}',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.sequenceFailed,
        PhoneAlertTier.sequence,
        NotificationPayloadType.sequenceFailed,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical, PushToggle.sequenceFailed),
    ),
    // Only the wire may name the author: `stop.cause` reads "Sequence
    // stopped", "Sequence stopped by request", "Sequence stopped by autopilot"
    // or "Sequence stopped by the disk-space watchdog" depending on what the
    // executor's decision row proved. A fixed "by request" here would have a
    // weather abort at 3 a.m. claim a human asked for it.
    //
    // The phone hears about a run that ended without the operator asking
    // (owner rule); their own press never gets that far,
    // the router's StopPushArbiter withholds it.
    NotificationCategory.sequenceStopped => const NotificationPresentation(
      title: 'Sequence stopped',
      body: '\${stop.cause} at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
      push: PhonePush(_normal),
    ),
    NotificationCategory.sequencePaused => const NotificationPresentation(
      title: 'Sequence paused',
      body: 'Sequence paused at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
      tone: NotificationTone.caution,
    ),
    NotificationCategory.sequenceResumed => const NotificationPresentation(
      title: 'Sequence resumed',
      body: 'Sequence resumed at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
    ),
    NotificationCategory.targetStarted => const NotificationPresentation(
      title: 'Target started: \${target.name}',
      body: 'Starting target \${target.name} at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
    ),
    NotificationCategory.targetCompleted => const NotificationPresentation(
      title: 'Target complete: \${target.name}',
      body: 'Finished imaging \${target.name} at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.targetCompleted,
        PhoneAlertTier.info,
        NotificationPayloadType.targetCompleted,
        direct: true,
      ),
      tone: NotificationTone.good,
      push: PhonePush(
        PushNotificationPriority.low,
        PushToggle.sequenceCompleted,
      ),
    ),
    NotificationCategory.meridianFlipPerformed =>
      const NotificationPresentation(
        title: 'Meridian flip performed',
        body: 'Meridian flip completed for \${flip.target}\${flip.attempts}.',
        eventCategory: EventCategory.sequencer,
        phone: PhoneAlert(
          PhoneAlertSlot.meridianFlip,
          PhoneAlertTier.info,
          NotificationPayloadType.meridianFlip,
          direct: true,
        ),
        push: PhonePush(_normal, PushToggle.meridianFlip),
        builtInSwitch: NotificationEvent.meridianFlip,
      ),
    NotificationCategory.autofocusCompleted => const NotificationPresentation(
      title: 'Autofocus complete',
      body: '\${autofocus.summary}',
      eventCategory: EventCategory.sequencer,
      inAppSuccess: true,
    ),
    // The run continues on the last good focus (owner rule).
    // Muted by the same switch as autofocusFailed, but at the
    // ordinary tier: the run surviving is news, not an emergency.
    NotificationCategory.autofocusContinued => const NotificationPresentation(
      title: 'Autofocus failed: continuing',
      body:
          'Autofocus could not converge; the sequence continues on the '
          'restored last-good focus.',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.autofocusFailed,
        PhoneAlertTier.warning,
        NotificationPayloadType.autofocusFailed,
        direct: true,
      ),
      push: PhonePush(_normal, PushToggle.autofocusFailed),
    ),
    NotificationCategory.autofocusFailed => const NotificationPresentation(
      title: 'Autofocus failed',
      body: 'Autofocus run failed.',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.autofocusFailed,
        PhoneAlertTier.warning,
        NotificationPayloadType.autofocusFailed,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical, PushToggle.autofocusFailed),
    ),
    NotificationCategory.frameCaptured => const NotificationPresentation(
      title: 'Frame captured',
      body: 'Frame \${frame} captured (\${exposure.duration}s).',
      eventCategory: EventCategory.sequencer,
    ),
    NotificationCategory.frameRejected => const NotificationPresentation(
      title: 'Frames being rejected',
      body:
          '\${frame.streak} frames in a row were rejected '
          '(\${frame.reason}). The run continues.',
      eventCategory: EventCategory.sequencer,
      tone: NotificationTone.caution,
    ),
    // A quality problem the run carried on through (owner rule):
    // news for the person asleep, not an alarm.
    NotificationCategory.problemNoticed => const NotificationPresentation(
      title: 'Problem noticed: the run continues',
      body: '\${problem.source}: \${problem.message}',
      eventCategory: EventCategory.sequencer,
      push: PhonePush(_normal),
    ),
    // Something to try while the run goes well: in the app only.
    NotificationCategory.suggestion => const NotificationPresentation(
      title: 'Suggestion',
      body: '\${suggestion.source}: \${suggestion.message}',
      eventCategory: EventCategory.sequencer,
    ),
    NotificationCategory.exposureFailed => const NotificationPresentation(
      title: 'Exposure failed',
      body: 'Exposure failed: \${frame.reason}.',
      eventCategory: EventCategory.imaging,
      phone: PhoneAlert(
        PhoneAlertSlot.exposureFailed,
        PhoneAlertTier.warning,
        NotificationPayloadType.exposureFailed,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical, PushToggle.exposureFailed),
    ),
    NotificationCategory.recoveryStarted => const NotificationPresentation(
      title: 'Recovery started',
      body: 'Executor entered recovery at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.recovery,
        PhoneAlertTier.warning,
        NotificationPayloadType.push,
      ),
      tone: NotificationTone.caution,
    ),
    NotificationCategory.recoveryRecovered => const NotificationPresentation(
      title: 'Recovery succeeded',
      body: 'Executor recovered at \${time.local_clock}.',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.recovery,
        PhoneAlertTier.warning,
        NotificationPayloadType.push,
      ),
      tone: NotificationTone.good,
    ),
    NotificationCategory.recoveryGaveUp => const NotificationPresentation(
      title: '\${recovery.title}',
      body: '\${recovery.summary}',
      eventCategory: EventCategory.sequencer,
      phone: PhoneAlert(
        PhoneAlertSlot.sequenceFailed,
        PhoneAlertTier.sequence,
        NotificationPayloadType.sequenceFailed,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical),
    ),
    NotificationCategory.guidingLost => const NotificationPresentation(
      title: 'Guiding lost',
      body: '\${guide.problem}',
      eventCategory: EventCategory.guiding,
      phone: PhoneAlert(
        PhoneAlertSlot.guidingLost,
        PhoneAlertTier.critical,
        NotificationPayloadType.guidingLost,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical, PushToggle.guidingLost),
    ),
    NotificationCategory.guidingRecovered => const NotificationPresentation(
      title: 'Guiding recovered',
      body: 'The guider found the guide star again and is guiding.',
      eventCategory: EventCategory.guiding,
      phone: PhoneAlert(
        PhoneAlertSlot.guidingLost,
        PhoneAlertTier.info,
        NotificationPayloadType.guidingLost,
        direct: true,
      ),
      tone: NotificationTone.good,
    ),
    NotificationCategory.weatherUnsafe => const NotificationPresentation(
      title: 'Weather unsafe',
      body: '\${weather.reason}.',
      eventCategory: EventCategory.safety,
      phone: PhoneAlert(
        PhoneAlertSlot.safety,
        PhoneAlertTier.criticalAlarm,
        NotificationPayloadType.safety,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical, PushToggle.weatherUnsafe),
    ),
    NotificationCategory.weatherSafeAgain => const NotificationPresentation(
      title: 'Weather safe again',
      body: 'Conditions safe again.',
      eventCategory: EventCategory.safety,
      tone: NotificationTone.good,
    ),
    // An equipment safety fault has no off switch on the phone: the mount may
    // be pointing at the ground.
    NotificationCategory.mountFault => const NotificationPresentation(
      title: 'Mount fault',
      body: '\${mount.message}',
      eventCategory: EventCategory.safety,
      phone: PhoneAlert(
        PhoneAlertSlot.mountFault,
        PhoneAlertTier.criticalAlarm,
        NotificationPayloadType.mountFault,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical),
    ),
    NotificationCategory.cloudArriving => const NotificationPresentation(
      title: 'Clouds arriving',
      body: 'Cloud cover increasing.',
      eventCategory: EventCategory.safety,
      tone: NotificationTone.caution,
    ),
    NotificationCategory.cloudOpening => const NotificationPresentation(
      title: 'Sky is clearing',
      body: 'Cloud cover decreasing.',
      eventCategory: EventCategory.safety,
      tone: NotificationTone.good,
    ),
    // Time-critical for a discovery imager: the chase window closes by
    // morning, so it always reaches the phone when push is on.
    NotificationCategory.transientDiscovered => const NotificationPresentation(
      title: 'Possible new transient',
      body:
          'First Light caught something at \${transient.coords} '
          '(SNR \${transient.snr}). Chase it before it fades.',
      eventCategory: EventCategory.imaging,
      push: PhonePush(_critical),
    ),
    // The dawn autopilot composes its own title and body from the night it
    // processed and routes them already rendered; these defaults are what a
    // matrix test-send shows.
    NotificationCategory.darkroomDraftReady => const NotificationPresentation(
      title: 'Your draft is ready',
      body:
          'The dawn Darkroom pass finished; open the draft to see what '
          'it did.',
      eventCategory: EventCategory.imaging,
      push: PhonePush(_normal),
      builtInSwitch: NotificationEvent.sequenceComplete,
    ),
    NotificationCategory.diskSpaceLow => const NotificationPresentation(
      title: 'Disk space low',
      body: '\${disk.message}',
      eventCategory: EventCategory.system,
      phone: PhoneAlert(
        PhoneAlertSlot.lowDiskSpace,
        PhoneAlertTier.warning,
        NotificationPayloadType.lowDiskSpace,
        direct: true,
      ),
      tone: NotificationTone.alert,
      push: PhonePush(_critical),
    ),
    // Names the device, never its wire id: the classifier resolves
    // `equipment.device_name` to a friendly name and falls back to the device
    // type, so the sentence always has a subject. `equipment.summary` is that
    // name and what the driver said, or that it disconnected.
    NotificationCategory.equipmentDisconnected =>
      const NotificationPresentation(
        title: 'Equipment disconnected',
        body: '\${equipment.summary}',
        eventCategory: EventCategory.equipment,
        phone: PhoneAlert(
          PhoneAlertSlot.equipmentDisconnected,
          PhoneAlertTier.critical,
          NotificationPayloadType.equipmentDisconnected,
          direct: true,
        ),
        tone: NotificationTone.alert,
        push: PhonePush(_critical, PushToggle.equipmentDisconnected),
      ),
    // The four below are told by the app that saw them happen, with copy it
    // composed; these are the row's defaults.
    NotificationCategory.mountMoved => const NotificationPresentation(
      title: 'Mount',
      body: 'The mount finished moving.',
      eventCategory: EventCategory.equipment,
      tone: NotificationTone.good,
    ),
    NotificationCategory.targetCentered => const NotificationPresentation(
      title: 'Centering Complete',
      body: 'Target centered.',
      eventCategory: EventCategory.equipment,
      tone: NotificationTone.good,
    ),
    NotificationCategory.focusOffsetFailed => const NotificationPresentation(
      title: 'Filter Focus Offset Failed',
      body: 'A filter focus offset could not be applied.',
      eventCategory: EventCategory.equipment,
      tone: NotificationTone.caution,
    ),
    // Good news or a failure, as the message says.
    NotificationCategory.deviceAnsweredLate => const NotificationPresentation(
      title: 'Device',
      body: 'A device answered late.',
      eventCategory: EventCategory.equipment,
      tone: null,
      inAppSuccess: true,
    ),
    NotificationCategory.checkpointFailed => const NotificationPresentation(
      title: 'Checkpoint Failed',
      body: 'A sequence checkpoint was not saved.',
      eventCategory: EventCategory.sequencer,
      tone: NotificationTone.alert,
      inAppDuration: Duration(seconds: 12),
    ),
    // Warning or error, as the message says.
    NotificationCategory.switchChannelFailed => const NotificationPresentation(
      title: 'Switch',
      body: 'A switch channel failed.',
      eventCategory: EventCategory.equipment,
      tone: null,
    ),
    NotificationCategory.guiderStarting => const NotificationPresentation(
      title: 'PHD2',
      body: 'PHD2 not running: starting it.',
      eventCategory: EventCategory.guiding,
      inAppDuration: Duration(seconds: 5),
    ),
    NotificationCategory.exposureTimedOut => const NotificationPresentation(
      title: 'Exposure Timeout',
      body:
          'Exposure event not received in time - checking for image. '
          'Camera may be unresponsive.',
      eventCategory: EventCategory.imaging,
      tone: NotificationTone.caution,
    ),
    NotificationCategory.triggerFired => const NotificationPresentation(
      title: 'Trigger fired',
      body: 'The \${trigger.name} trigger fired.',
      eventCategory: EventCategory.sequencer,
    ),
    // Reaches the phone only when the user put Mobile push on the Custom row.
    NotificationCategory.custom => const NotificationPresentation(
      title: 'Skotiq notification',
      body: 'Skotiq fired a custom notification.',
      eventCategory: EventCategory.system,
      tone: null,
      push: PhonePush(PushNotificationPriority.high),
    ),
  };
}
