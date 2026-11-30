// GENERATED from test_fixtures/wire_words/likely_causes.json
// by tool/generate_wire_tables.dart. Do not edit: change
// LikelyCause (sequencer/src/quality/forensics.rs) and regenerate.

// dart format off

/// Why the sequencer thinks a frame was rejected. [label] is
/// what `frame_forensics.likely_cause` stores and the
/// FrameRejected event carries.
enum LikelyCause {
  cloudPassage('cloud_passage'),
  seeingSpike('seeing_spike'),
  guidingFailure('guiding_failure'),
  windGust('wind_gust'),
  satellitePass('satellite_pass'),
  hotPixelOrCosmic('hot_pixel_or_cosmic'),
  focusDrift('focus_drift'),
  unknown('unknown'),
  ;

  const LikelyCause(this.label);

  final String label;
}
