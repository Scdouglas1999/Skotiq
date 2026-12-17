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

/// What is using the camera on the host, named for an operator who is not at
/// the host: a linked client or a script told why its exposure was refused,
/// or that its move lands during someone else's frames.
enum CameraUse {
  sequence('The sequence'),
  flats('A flat capture'),
  loop('A Loop on the host'),
  capture('A capture on the host'),
  apiExposure('An exposure started over the API');

  const CameraUse(this.who);

  /// Who is using the camera, as the subject of a sentence.
  final String who;

  /// "A Loop on the host is using the camera."
  String get sentence => '$who is using the camera.';
}
