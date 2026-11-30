import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart' show StackAndShareFailureKind;

/// A failure split into what the operator reads and what a developer needs.
class FailureReport {
  /// The sentence to show: the payload of the failure, with the exception /
  /// bridge wrapper stripped off.
  final String message;

  /// The unmodified exception text, for the collapsed technical section. Null
  /// when it is identical to [message] and would add nothing.
  final String? technical;

  const FailureReport({required this.message, this.technical});
}

/// [raw] as the sentence to show, keeping the raw text for the
/// technical-details disclosure.
FailureReport describeFailure(String raw) {
  var message = userFacingError(raw);
  if (message.isEmpty) message = raw.trim();
  final trimmedRaw = raw.trim();
  return FailureReport(
    message: message,
    technical: trimmedRaw == message ? null : trimmedRaw,
  );
}

/// What the operator can do about a failed Stack & Share run of [kind], or
/// null for a failure with no named cause (a wrong next step at 2am is worse
/// than none).
String? stackFailureAdvice(StackAndShareFailureKind? kind) => switch (kind) {
      StackAndShareFailureKind.referenceTooFewStars =>
        'No usable stars were found in the reference frame. Check focus '
            'and tracking for this session, and if the calibration masters are '
            'suspect, re-run with "Apply calibration" off.',
      StackAndShareFailureKind.allFramesRejected =>
        'Only the reference survived, so there is nothing to integrate. '
            'Address the reason above (usually by rejecting the bad subs on the '
            'night\'s Workbench) and run again.',
      StackAndShareFailureKind.noLights =>
        'Accept at least one light frame for this session (Analytics > '
            'History, the night\'s Workbench) and run again.',
      StackAndShareFailureKind.liveStackActive || null => null,
    };
