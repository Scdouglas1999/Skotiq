/// What may use the camera, the mount or a device in the light path: the
/// activities that take the rig one owner at a time, and the operator's
/// manual commands a run admits or refuses.
enum RigActivity {
  flats('flat capture', 'A flat capture is using the camera'),
  flip('meridian flip', 'A meridian flip is using the mount'),
  sequence('sequence', 'The sequencer is using the camera'),
  manualCapture('manual capture', 'A manual capture is using the camera'),
  focuserMove.command('focuser move', 'move the focuser'),
  rotatorMove.command('rotator move', 'turn the rotator'),
  filterChange.command('filter change', 'change the filter'),
  slew.command('slew', 'slew the mount');

  const RigActivity(this.operation, this.busy) : byHand = null;

  const RigActivity.command(this.operation, String this.byHand)
    : busy = 'A $operation is under way';

  /// The activity in a few words ("flat capture").
  final String operation;

  /// Why another activity cannot start while this one runs.
  final String busy;

  /// For a manual command, what the operator does ("move the focuser");
  /// null for an activity that takes the rig.
  final String? byHand;

  /// A single device command the operator sends. It holds nothing: a run or
  /// a flat capture never waits on it.
  bool get isManualCommand => byHand != null;
}
