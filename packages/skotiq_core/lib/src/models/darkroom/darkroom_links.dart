/// Where Darkroom notifications take the operator.
///
/// A notification carries a `type[:arg]` payload; the phone and the desktop
/// toast both read it with [darkroomDestinationForPayload], so a tap lands on
/// the same screen on either.
library;

import '../destination.dart';

/// A target's page in the Darkroom; the argument is the target name.
const String kDarkroomTargetPayloadType = 'darkroom_target';

/// A target's framing check; the argument is the target name.
const String kDarkroomFramingPayloadType = 'darkroom_framing';

/// The Darkroom's Activity tab.
const String kDarkroomActivityPayloadType = 'darkroom_activity';

/// The payload that opens [target].
String darkroomTargetPayload(String target) =>
    '$kDarkroomTargetPayloadType:$target';

/// The payload that opens [target]'s framing check.
String darkroomFramingPayload(String target) =>
    '$kDarkroomFramingPayloadType:$target';

/// The place a Darkroom payload opens, or null when [payload] is not one.
DarkroomDestination? darkroomDestinationForPayload(String payload) {
  final split = payload.indexOf(':');
  final type = split < 0 ? payload : payload.substring(0, split);
  final arg = split < 0 ? null : payload.substring(split + 1);
  final named = arg != null && arg.isNotEmpty;
  const activity = DarkroomDestination.activity();
  switch (type) {
    case kDarkroomTargetPayloadType:
      return named ? DarkroomDestination.target(arg) : activity;
    case kDarkroomFramingPayloadType:
      return named ? DarkroomDestination.framingCheck(arg) : activity;
    case kDarkroomActivityPayloadType:
      return activity;
  }
  return null;
}
