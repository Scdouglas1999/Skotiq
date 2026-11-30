// GENERATED from test_fixtures/wire_words/pass_kinds.json
// by tool/generate_wire_tables.dart. Do not edit: change
// PassKind (processing/src/post_session/telemetry.rs) and regenerate.

// dart format off

/// The report kinds the native integration makes, as the pass
/// log stores them.
abstract final class NativePassKinds {
  static const runStarted = 'run_started';
  static const calibrated = 'calibrated';
  static const referenceChoosing = 'reference_choosing';
  static const referenceChosen = 'reference_chosen';
  static const registered = 'registered';
  static const weighted = 'weighted';
  static const normalized = 'normalized';
  static const runningPreview = 'running_preview';
  static const integrating = 'integrating';
  static const integrated = 'integrated';
  static const written = 'written';
  static const runEnded = 'run_ended';
  static const channelAligned = 'channel_aligned';
  static const combineStarted = 'combine_started';
  static const combineDone = 'combine_done';
}
