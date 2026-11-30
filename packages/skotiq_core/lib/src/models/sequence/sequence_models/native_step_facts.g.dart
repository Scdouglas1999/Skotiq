// GENERATED from test_fixtures/node_facts/node_types.json
// by tool/generate_node_facts.dart. Do not edit: change the
// sequencer (node_type_facts.rs) and regenerate.

// dart format off

part of '../sequence_models.dart';

/// How long a Run Script step with no timeout of its own may run.
const int nativeScriptTimeoutSecs = 300;

/// How long a Plugin step with no timeout of its own waits for
/// its plugin.
const int nativePluginTimeoutSecs = 600;

/// The native sequencer's step kinds, by wire name.
const Map<String, NativeStepFacts> nativeStepFacts = {
  'TargetHeader': NativeStepFacts(
    displayName: 'Target',
    container: true,
    takesFrames: false,
  ),
  'TargetGroup': NativeStepFacts(
    displayName: 'Target',
    container: true,
    takesFrames: false,
  ),
  'Loop': NativeStepFacts(
    displayName: 'Loop',
    container: true,
    takesFrames: false,
  ),
  'Parallel': NativeStepFacts(
    displayName: 'Parallel',
    container: true,
    takesFrames: false,
  ),
  'Conditional': NativeStepFacts(
    displayName: 'Conditional',
    container: true,
    takesFrames: false,
  ),
  'Recovery': NativeStepFacts(
    displayName: 'Recovery',
    container: true,
    takesFrames: false,
  ),
  'SlewToTarget': NativeStepFacts(
    displayName: 'Slew',
    container: false,
    takesFrames: false,
  ),
  'CenterTarget': NativeStepFacts(
    displayName: 'Center Target',
    container: false,
    takesFrames: false,
  ),
  'TakeExposure': NativeStepFacts(
    displayName: 'Exposure',
    container: false,
    takesFrames: true,
  ),
  'Autofocus': NativeStepFacts(
    displayName: 'Autofocus',
    container: false,
    takesFrames: false,
  ),
  'TemperatureCompensation': NativeStepFacts(
    displayName: 'Temperature Compensation',
    container: false,
    takesFrames: false,
  ),
  'Dither': NativeStepFacts(
    displayName: 'Dither',
    container: false,
    takesFrames: false,
  ),
  'StartGuiding': NativeStepFacts(
    displayName: 'Start Guiding',
    container: false,
    takesFrames: false,
  ),
  'StopGuiding': NativeStepFacts(
    displayName: 'Stop Guiding',
    container: false,
    takesFrames: false,
  ),
  'ChangeFilter': NativeStepFacts(
    displayName: 'Change Filter',
    container: false,
    takesFrames: false,
  ),
  'CoolCamera': NativeStepFacts(
    displayName: 'Cool Camera',
    container: false,
    takesFrames: false,
  ),
  'WarmCamera': NativeStepFacts(
    displayName: 'Warm Camera',
    container: false,
    takesFrames: false,
  ),
  'MoveRotator': NativeStepFacts(
    displayName: 'Move Rotator',
    container: false,
    takesFrames: false,
  ),
  'Park': NativeStepFacts(
    displayName: 'Park',
    container: false,
    takesFrames: false,
  ),
  'Unpark': NativeStepFacts(
    displayName: 'Unpark',
    container: false,
    takesFrames: false,
  ),
  'HomeMount': NativeStepFacts(
    displayName: 'Home Mount',
    container: false,
    takesFrames: false,
  ),
  'WaitForTime': NativeStepFacts(
    displayName: 'Wait For Time',
    container: false,
    takesFrames: false,
  ),
  'Delay': NativeStepFacts(
    displayName: 'Delay',
    container: false,
    takesFrames: false,
  ),
  'Notification': NativeStepFacts(
    displayName: 'Notification',
    container: false,
    takesFrames: false,
  ),
  'RunScript': NativeStepFacts(
    displayName: 'Run Script',
    container: false,
    takesFrames: false,
  ),
  'PolarAlignment': NativeStepFacts(
    displayName: 'Polar Alignment',
    container: false,
    takesFrames: false,
  ),
  'MeridianFlip': NativeStepFacts(
    displayName: 'Meridian Flip',
    container: false,
    takesFrames: false,
  ),
  'OpenDome': NativeStepFacts(
    displayName: 'Open Dome',
    container: false,
    takesFrames: false,
  ),
  'CloseDome': NativeStepFacts(
    displayName: 'Close Dome',
    container: false,
    takesFrames: false,
  ),
  'ParkDome': NativeStepFacts(
    displayName: 'Park Dome',
    container: false,
    takesFrames: false,
  ),
  'FlatWizard': NativeStepFacts(
    displayName: 'Flat Wizard',
    container: false,
    takesFrames: true,
  ),
  'OpenCover': NativeStepFacts(
    displayName: 'Open Cover',
    container: false,
    takesFrames: false,
  ),
  'CloseCover': NativeStepFacts(
    displayName: 'Close Cover',
    container: false,
    takesFrames: false,
  ),
  'CalibratorOn': NativeStepFacts(
    displayName: 'Calibrator On',
    container: false,
    takesFrames: false,
  ),
  'CalibratorOff': NativeStepFacts(
    displayName: 'Calibrator Off',
    container: false,
    takesFrames: false,
  ),
  'TargetScheduler': NativeStepFacts(
    displayName: 'Target Scheduler',
    container: true,
    takesFrames: false,
  ),
  'SmartExposure': NativeStepFacts(
    displayName: 'Smart Exposure',
    container: false,
    takesFrames: true,
  ),
  'PluginNode': NativeStepFacts(
    displayName: 'Plugin Node',
    container: false,
    takesFrames: false,
  ),
  'LiveStacking': NativeStepFacts(
    displayName: 'Live Stacking',
    container: false,
    takesFrames: false,
  ),
  'SciencePhotometry': NativeStepFacts(
    displayName: 'Science Photometry',
    container: false,
    takesFrames: true,
  ),
};
