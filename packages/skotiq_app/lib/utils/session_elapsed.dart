import 'package:skotiq_astro/format.dart';
// kReadoutUnknown: the one em dash the design system spells, so a screen
// never invents its own way of saying "not known".
import 'package:skotiq_ui/skotiq_ui.dart' show kReadoutUnknown;
import 'package:skotiq_core/database.dart' show ImagingSession;

/// Where a session's elapsed figure comes from.
///
/// The History cards and the Session tab both go through [sessionElapsed] and
/// carry the basis, so one session is never described two ways and a figure is
/// only shown when the app can stand behind it.
enum SessionElapsedBasis {
  /// `end_time` is set: the figure is the session's real span.
  closed,

  /// The session is the one running right now, so the wall clock is its span.
  running,

  /// `end_time` is missing and the session is not running. The app only knows
  /// it ran at least until its last frame.
  lastFrame,

  /// `end_time` is missing, the session is not running and it captured
  /// nothing. There is no honest duration to show.
  unknown,
}

/// A session's elapsed time together with what that number actually means.
class SessionElapsed {
  final Duration? duration;
  final SessionElapsedBasis basis;

  const SessionElapsed(this.duration, this.basis);

  /// True when `end_time` is missing, i.e. the row was never closed.
  bool get isUnfinished => basis != SessionElapsedBasis.closed;

  /// The number, or an em-dash when there is nothing truthful to print.
  String get valueLabel => duration == null
      ? kReadoutUnknown
      : DurationFormat.of(duration!, style: DurationStyle.coarse);

  /// Qualifier that says which of the four cases produced [valueLabel]. Shown
  /// beside the value so "20m" is never read as a closed session's total.
  String get captionLabel {
    switch (basis) {
      case SessionElapsedBasis.closed:
        return 'elapsed';
      case SessionElapsedBasis.running:
        return 'so far';
      case SessionElapsedBasis.lastFrame:
        return 'to last frame';
      case SessionElapsedBasis.unknown:
        return 'never closed';
    }
  }
}

/// Interpret [session]'s timing for display.
///
/// [isLive] must be true only for the session the app is running right now —
/// that is the one case where the wall clock is the session's real span.
/// [lastFrameAt] is the newest frame recorded against the session.
SessionElapsed sessionElapsed(
  ImagingSession session, {
  required bool isLive,
  DateTime? lastFrameAt,
  required DateTime now,
}) {
  final endTime = session.endTime;
  if (endTime != null) {
    return SessionElapsed(
      _nonNegative(endTime.difference(session.startTime)),
      SessionElapsedBasis.closed,
    );
  }
  if (isLive) {
    return SessionElapsed(
      _nonNegative(now.difference(session.startTime)),
      SessionElapsedBasis.running,
    );
  }
  if (lastFrameAt != null && lastFrameAt.isAfter(session.startTime)) {
    return SessionElapsed(
      lastFrameAt.difference(session.startTime),
      SessionElapsedBasis.lastFrame,
    );
  }
  return const SessionElapsed(null, SessionElapsedBasis.unknown);
}

Duration _nonNegative(Duration d) => d.isNegative ? Duration.zero : d;
