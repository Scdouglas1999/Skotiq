import 'package:skotiq_core/errors.dart';

/// A run failure split into what the operator reads and what a developer needs.
class StackShareFailure {
  /// The sentence to show: the payload of the failure, with the exception /
  /// bridge wrapper stripped off.
  final String message;

  /// A concrete next step for the causes we can actually name one for, or null
  /// when we would only be guessing (a wrong next step at 2am is worse than
  /// none).
  final String? nextStep;

  /// The unmodified exception text, for the collapsed technical section. Null
  /// when it is identical to [message] and would add nothing.
  final String? technical;

  const StackShareFailure({
    required this.message,
    this.nextStep,
    this.technical,
  });
}

/// Turn the orchestrator's raw exception string into something an imager can
/// act on.
///
/// Keeps the raw text for the technical-details disclosure and attaches a next
/// step for the causes that have one.
StackShareFailure describeStackShareFailure(String raw) {
  var message = userFacingError(raw);
  if (message.isEmpty) message = raw.trim();

  final lower = message.toLowerCase();
  String? nextStep;
  if (lower.contains('stars') &&
      (lower.contains('need at least') || lower.contains('too few'))) {
    nextStep = 'No usable stars were found in the reference frame. Check focus '
        'and tracking for this session, and if the calibration masters are '
        'suspect, re-run with "Apply calibration" off.';
  } else if (lower.contains('alignment residual too high')) {
    nextStep = 'The reference frame could not be aligned tightly enough. Cull '
        'the trailed or badly guided subs on the night\'s Workbench in '
        'Analytics > History, or pick a session whose subs share one '
        'pointing, then run again.';
  } else if (lower.contains('follower frames was rejected')) {
    nextStep = 'Only the reference survived, so there is nothing to integrate. '
        'Address the reason above (usually by rejecting the bad subs on the '
        'night\'s Workbench) and run again.';
  } else if (lower.contains('no lights') || lower.contains('no light frames')) {
    nextStep = 'Accept at least one light frame for this session (Analytics > '
        'History, the night\'s Workbench) and run again.';
  }

  final trimmedRaw = raw.trim();
  return StackShareFailure(
    message: message,
    nextStep: nextStep,
    technical: trimmedRaw == message ? null : trimmedRaw,
  );
}
