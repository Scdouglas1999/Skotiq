// GENERATED from test_fixtures/wire_words/flip_step_words.json
// by tool/generate_wire_tables.dart. Do not edit: change
// FlipStep (sequencer/src/meridian_events.rs) and regenerate.

// dart format off

/// A step of a meridian flip. [wire] is the native step name,
/// [displayName] the step's words on both sides.
enum FlipStep {
  pausingGuider('PausingGuider', 'Pausing Guider'),
  enablingTracking('EnablingTracking', 'Turning tracking on'),
  slewingToTarget('SlewingToTarget', 'Slewing to Target'),
  verifyingPierSide('VerifyingPierSide', 'Verifying Pier Side'),
  confirmingTracking('ConfirmingTracking', 'Confirming tracking'),
  plateSolvingAndCentering('PlateSolvingAndCentering', 'Plate Solving & Centering'),
  refocusing('Refocusing', 'Refocusing'),
  resumingGuider('ResumingGuider', 'Resuming Guider'),
  settling('Settling', 'Settling'),
  ;

  const FlipStep(this.wire, this.displayName);

  final String wire;
  final String displayName;
}
