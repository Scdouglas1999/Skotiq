// Notification titles and bodies: the `${...}` grammar of
// `interpolation_catalog.dart` over the values of one event. A notification
// must always be sent, so a variable the event did not fill renders as the
// catalog `example`. The phone renders these too and does not load the native
// library, so this stays in Dart.

import '../../models/sequence/interpolation_catalog.dart';

/// Context key carrying the clause that names WHO ended a run (`by autopilot`,
/// `by the disk-space watchdog`, or empty for a safety abort nobody
/// commanded). The stop templates interpolate it; the router fills it from the
/// stop decision on the wire.
const String kStopCauseContextKey = 'stop.cause';

/// Context key carrying why a run failed, as one or more sentences. The
/// failure template interpolates it; the classifier fills it from the event.
const String kFailureReasonContextKey = 'failure.reason';

/// What [kFailureReasonContextKey] holds for a run that failed without
/// naming a cause.
const String kUnexplainedFailureReason = 'The log has the reason.';

/// Context key carrying the run id a stop notification belongs to. Not for
/// display — it is how the router tells one run's stop episode from the next.
const String kStopRunIdContextKey = 'stop.run_id';

/// Build a per-event context map from a raw `SkotiqEvent.data` payload
/// plus any extra values the router knows. Keys use the same dotted form
/// as `interpolation_catalog.dart` (e.g. `target.name`, `time.now`).
///
/// Strings that look numeric stay strings; the format-spec branch parses
/// them back to numbers per-call. This matches how the Rust catalog
/// renders examples.
class NotificationContext {
  final Map<String, String> values;
  const NotificationContext(this.values);

  NotificationContext withDefaults({DateTime Function()? clock}) {
    // The time variables mean what the catalog says, as in a frame name.
    final m = Map<String, String>.from(values);
    final now = (clock ?? DateTime.now)();
    final utc = now.toUtc();
    final local = now.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    String date(DateTime t) =>
        '${t.year.toString().padLeft(4, '0')}-'
        '${two(t.month)}-${two(t.day)}';
    final offset = local.timeZoneOffset;
    final offsetMinutes = offset.inMinutes.abs();
    final zone =
        '${offset.isNegative ? '-' : '+'}'
        '${two(offsetMinutes ~/ 60)}:${two(offsetMinutes % 60)}';
    m.putIfAbsent(
      'time.now',
      () =>
          '${date(utc)}T${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)}Z',
    );
    m.putIfAbsent(
      'time.local',
      () =>
          '${date(local)} ${two(local.hour)}:${two(local.minute)}:'
          '${two(local.second)} $zone',
    );
    m.putIfAbsent('time.date', () => date(utc));
    m.putIfAbsent(
      'time.clock',
      () => '${two(utc.hour)}-${two(utc.minute)}-${two(utc.second)}',
    );
    m.putIfAbsent('time.local_clock', () => formatOperatorClock(now));
    return NotificationContext(m);
  }
}

/// Local wall-clock time as an operator reads it off a toast: `HH:mm`, the
/// catalog's `${time.local_clock}`, which the built-in notification bodies use.
///
/// 24-hour, matching every other clock rendering in the app (see
/// `sequence_time_estimator/node_durations.dart`, `pre_session_simulator.dart`):
/// an imaging session runs through midnight and AM/PM is the wrong vocabulary
/// for it.
String formatOperatorClock(DateTime when) {
  final local = when.isUtc ? when.toLocal() : when;
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

/// Render a template, substituting `${name[:spec]}` placeholders with
/// values from [context]. Unknown variables fall back to the catalog
/// `example` so the rendered string always reads cleanly.
String renderNotificationTemplate(
  String template,
  NotificationContext context, {
  DateTime Function()? clock,
}) {
  if (template.isEmpty) return '';
  final byName = {for (final v in interpolationCatalog) v.name: v};
  final values = context.withDefaults(clock: clock).values;
  return renderInterpolation(
    template,
    valueOf: (name) => values[name] ?? byName[name]?.example,
    unformatted: (value, _) => value,
  );
}
