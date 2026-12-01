/// Places in the app a core model can send the operator to.
///
/// A model names the place; the app's route table turns it into a location.
/// Paths and query words stay in the app, so they can change without touching
/// core.
library;

import 'app_screen.dart';

/// A place in the app, named by what it is rather than by its location.
sealed class Destination {
  const Destination();
}

/// [screen] on its default view.
final class ScreenDestination extends Destination {
  const ScreenDestination(this.screen);

  final AppScreen screen;

  @override
  bool operator ==(Object other) =>
      other is ScreenDestination && other.screen == screen;

  @override
  int get hashCode => screen.hashCode;

  @override
  String toString() => 'ScreenDestination(${screen.name})';
}

/// The Settings sections core models link to.
enum SettingsTopic {
  location,
  filesStorage,
  plateSolving,
  endOfNightCalibration,
  weatherSafety,
  sequencer,
}

/// Settings, open on [topic]'s section.
final class SettingsDestination extends Destination {
  const SettingsDestination(this.topic);

  final SettingsTopic topic;

  @override
  bool operator ==(Object other) =>
      other is SettingsDestination && other.topic == topic;

  @override
  int get hashCode => topic.hashCode;

  @override
  String toString() => 'SettingsDestination(${topic.name})';
}

/// Imaging, starting the first-light flow on arrival.
final class FirstLightDestination extends Destination {
  const FirstLightDestination();

  @override
  bool operator ==(Object other) => other is FirstLightDestination;

  @override
  int get hashCode => (FirstLightDestination).hashCode;

  @override
  String toString() => 'FirstLightDestination()';
}

/// A Darkroom place: one target's page, its framing check, or the Activity
/// tab.
final class DarkroomDestination extends Destination {
  /// The Darkroom's Activity tab.
  const DarkroomDestination.activity() : target = null, framingCheck = false;

  /// The page of [target], the target key the build jobs use.
  const DarkroomDestination.target(String this.target) : framingCheck = false;

  /// The framing check of [target].
  const DarkroomDestination.framingCheck(String this.target)
    : framingCheck = true;

  /// The target, or null for the Activity tab.
  final String? target;

  final bool framingCheck;

  @override
  bool operator ==(Object other) =>
      other is DarkroomDestination &&
      other.target == target &&
      other.framingCheck == framingCheck;

  @override
  int get hashCode => Object.hash(target, framingCheck);

  @override
  String toString() => 'DarkroomDestination($target, framing: $framingCheck)';
}
