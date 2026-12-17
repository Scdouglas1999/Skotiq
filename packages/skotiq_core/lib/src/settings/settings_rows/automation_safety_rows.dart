// The Automation & Safety group of the settings row catalog.
part of '../settings_rows.dart';

/// The searchable texts of the `sequencer` Settings section.
enum SequencerRows with SettingsRowEntry {
  liveStackingBroadcast(SettingsRowText('Live stacking & broadcast')),
  disableBroadcastEverywhere(
    SettingsRowText(
      'Disable broadcast everywhere',
      subtitle:
          'Master kill switch: every LiveStacking step will build the stack in memory but refuse public requests. Useful when you want to test without exposing imagery.',
    ),
  ),
  defaultStackMethod(
    SettingsRowText(
      'Default stack method',
      subtitle:
          'Average is fastest; Median + Rejection and Sigma reject outliers but are slower.',
    ),
  ),
  defaultWatermarkTemplate(
    SettingsRowText(
      'Default watermark template',
      subtitle: 'Rendered on the broadcast JPEG. Variable interpolation',
    ),
  ),
  publicDefault(
    SettingsRowText(
      'Public by default',
      subtitle:
          'Off → new steps start with auth required. Turn on only if you routinely run public outreach events.',
    ),
  ),
  defaultThumbnailSize(
    SettingsRowText(
      'Default thumbnail size',
      subtitle:
          'Output dimensions for the broadcast JPEG. Smaller is phone-friendly; larger preserves more detail.',
    ),
  ),
  alignmentLimitFromStarSize(
    SettingsRowText(
      'Alignment limit from star size',
      subtitle:
          'Off at 0. Lets a frame whose stars are soft and wide align within this many times its star size (HFR) when that is more than the fixed limit, instead of being left out of the live stack.',
    ),
  ),
  meridianFlip(SettingsRowText('Meridian flip')),
  standaloneMonitoring(SettingsRowText('Standalone monitoring')),
  triggerMethod(SettingsRowText('Trigger method')),
  minutesPastMeridian(
    SettingsRowText(
      'Minutes past meridian',
      subtitle: 'Flip after target crosses meridian by this amount',
    ),
  ),
  minutesBeforeLimit(
    SettingsRowText(
      'Minutes before limit',
      subtitle: 'Flip before mount reaches tracking limit',
    ),
  ),
  hourAngleThreshold(
    SettingsRowText(
      'Hour angle threshold',
      subtitle: 'Flip when hour angle exceeds this value',
    ),
  ),
  stopTrackingBeforeMeridian(
    SettingsRowText(
      'Stop tracking before meridian',
      subtitle:
          '0 = off. Tracking stops this many minutes before the meridian, and the flip runs when it is due.',
    ),
  ),
  waitBeforeFlip(
    SettingsRowText(
      'Wait before flip',
      subtitle: 'Delay after tracking limit detected (0 = flip immediately)',
    ),
  ),
  whenMountStopsIts(SettingsRowText('When the mount stops at its limit')),
  pauseGuidingBeforeFlip(
    SettingsRowText(
      'Pause guiding before flip',
      subtitle: 'Temporarily stop autoguider during flip',
    ),
  ),
  recenterAfterFlip(
    SettingsRowText(
      'Recenter after flip',
      subtitle: 'Plate solve and re-center target after flip',
    ),
  ),
  refocusAfterFlip(
    SettingsRowText(
      'Refocus after flip',
      subtitle: 'Run autofocus after flip completes',
    ),
  ),
  resumeGuidingAfterFlip(
    SettingsRowText(
      'Resume guiding after flip',
      subtitle: 'Restart autoguider if it was running',
    ),
  ),
  settleTime(
    SettingsRowText(
      'Settle time',
      subtitle: 'Wait time after flip before resuming',
    ),
  ),
  maxRetries(
    SettingsRowText(
      'Max retries',
      subtitle: 'Number of retry attempts if flip fails',
    ),
  ),
  failure(SettingsRowText('On failure')),
  soundAlert(
    SettingsRowText(
      'Sound alert',
      subtitle: 'Play sound when flip starts/completes/fails',
    ),
  ),
  pushNotification(
    SettingsRowText(
      'Push notification',
      subtitle: 'Send notification to mobile app',
    ),
  ),
  sequencer(SettingsRowText('Sequencer')),
  safety(SettingsRowText('Safety')),
  parkUnsafeWeather(
    SettingsRowText(
      'Park on unsafe weather',
      subtitle:
          'Park the mount and close the cover and dome when weather turns unsafe. That ends the run; start it again once the sky clears. When off, the run stops exposing and waits for safe weather; nothing is parked or closed. Same setting as Weather Safety > Auto-park mount.',
    ),
  ),
  parkBeforeDawn(
    SettingsRowText(
      'Park before dawn',
      subtitle:
          'Park the mount and close the cover and dome 30 minutes before astronomical dawn. When off, the run still ends then, and nothing is parked or closed.',
    ),
  ),
  stopRunQualityProblems(
    SettingsRowText(
      'Stop the run for quality problems',
      subtitle:
          'Off: when guiding RMS goes over its limit, a centering or recenter cannot solve, a dither does not settle, a post-flip check fails, the guide star cannot be re-acquired (imaging goes on unguided) or the camera cooler falls short of its set-point, you are notified and the run keeps imaging. On: each of these pauses or ends the run. Weather, dawn, a cooler fault and the other safety rules act either way.',
    ),
  ),
  recoverMountItsOwn(
    SettingsRowText(
      'Recover the mount on its own after a mount fault',
      subtitle:
          'When the mount moves on its own or loses its position, the run pauses and Skotiq stops moving the mount. Off: you recover the position (re-home it, or plate solve and sync) and resume. On: once the mount has been still for 30 s, Skotiq takes a frame, plate solves it, syncs the mount and resumes the run, which centers on its target first.',
    ),
  ),
  safetyFailMode(SettingsRowText('Safety fail mode')),
  deviceRetries(SettingsRowText('Device retries')),
  cameraRetries(
    SettingsRowText(
      'Camera retries',
      subtitle:
          'Times a failed exposure or image download is tried again, after a short wait, before the run treats it as a failure. Each retry is listed under Session warnings. A camera that reports it is disconnected goes to reconnect recovery instead. 0 tries once.',
    ),
  ),
  filterWheelRetries(
    SettingsRowText(
      'Filter wheel retries',
      subtitle:
          'Times a failed filter change, or one where the wheel never reaches the filter, is tried again before the run treats it as a failure. 0 tries once.',
    ),
  ),
  autoFocus(SettingsRowText('Auto focus')),
  autoFocusFilterChange(
    SettingsRowText(
      'Auto focus on filter change',
      subtitle: 'Run auto focus when switching filters',
    ),
  ),
  autoFocusInterval(
    SettingsRowText(
      'Auto focus interval',
      subtitle: 'Minutes between autofocus runs during a run; 0 turns it off',
    ),
  ),
  autoFocusEveryN(
    SettingsRowText(
      'Auto focus every N frames',
      subtitle:
          'Frames between autofocus runs, whichever comes first; '
          '0 turns it off',
    ),
  ),
  dithering(SettingsRowText('Dithering')),
  enableDithering(
    SettingsRowText(
      'Enable dithering',
      subtitle: 'Move mount slightly between exposures',
    ),
  ),
  ditherEvery(
    SettingsRowText(
      'Dither every',
      subtitle: 'Number of frames between dithers',
    ),
  ),
  notesJournal(SettingsRowText('Notes & journal')),
  promptNotesAfterRun(
    SettingsRowText(
      'Prompt for notes after run',
      subtitle:
          'Show a quick journal-entry dialog when a sequence finishes so you can capture seeing, dew, anomalies.',
    ),
  ),
  smartNightDefaults(SettingsRowText('Smart night defaults')),
  autofocusCadenceFrames(
    SettingsRowText(
      'Autofocus cadence (frames)',
      subtitle:
          'How many exposures between autofocus runs when the wizard picks frame-based cadence.',
    ),
  ),
  integrationBudgetPerTarget(
    SettingsRowText(
      'Integration budget per target',
      subtitle: 'Default per-target imaging budget the wizard uses.',
    ),
  ),
  includeFlatsEnd(
    SettingsRowText(
      'Include flats at end',
      subtitle:
          'Append per-filter flats when the active profile has a cover calibrator.',
    ),
  ),
  schedulerMultiTargetNights(
    SettingsRowText(
      'Scheduler for multi-target nights',
      subtitle:
          'Wrap multi-target plans in a TargetScheduler so the executor can swap between them by altitude.',
    ),
  ),
  schedulerThresholdTargets(
    SettingsRowText(
      'Scheduler threshold (targets)',
      subtitle:
          'Use the scheduler when target count reaches this number; otherwise chain them linearly.',
    ),
  ),
  polarAlignmentStaleAfter(
    SettingsRowText(
      'Polar alignment stale after',
      subtitle:
          'If the last polar alignment is older than this, the wizard prepends a fresh alignment step.',
    ),
  );

  const SequencerRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `preflight` Settings section.
enum PreflightRows with SettingsRowEntry {
  preFlightChecks(SettingsRowText('Pre-flight checks')),
  strictness(SettingsRowText('Strictness')),
  lax(SettingsRowText('Lax')),
  normal(SettingsRowText('Normal')),
  strict(SettingsRowText('Strict')),
  polarAlignment(SettingsRowText('Polar alignment')),
  polarAlignmentMaxAge(
    SettingsRowText(
      'Polar alignment max age',
      subtitle:
          'Sequence pre-flight flags the polar alignment if the last recorded run is older than this. Set to 0 to disable the check.',
    ),
  );

  const PreflightRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `weather-safety` Settings section.
enum WeatherSafetyRows with SettingsRowEntry {
  safetySources(SettingsRowText('Safety sources')),
  safetyFailMode(SettingsRowText('Safety fail mode')),
  pageTitle(SettingsRowText.translated('weatherSafetyTitle')),
  actions(SettingsRowText.translated('weatherSafetyActions')),
  enable(
    SettingsRowText.translated(
      'weatherSafetyEnable',
      subtitle: 'weatherSafetyEnableDesc',
    ),
  ),
  autoPark(SettingsRowText.translated('weatherSafetyAutoPark')),
  forecastHolds(SettingsRowText.translated('weatherSafetyForecastHolds')),
  starEvidence(SettingsRowText.translated('weatherSafetyStarEvidence')),
  autoResume(SettingsRowText.translated('weatherSafetyAutoResume')),
  hardware(SettingsRowText.translated('weatherSafetyHardware')),
  maxHumidity(
    SettingsRowText.translated(
      'weatherSafetyMaxHumidity',
      subtitle: 'weatherSafetyMaxHumidityDesc',
    ),
  ),
  maxWind(
    SettingsRowText.translated(
      'weatherSafetyMaxWind',
      subtitle: 'weatherSafetyMaxWindDesc',
    ),
  ),
  maxCloud(
    SettingsRowText.translated(
      'weatherSafetyMaxCloud',
      subtitle: 'weatherSafetyMaxCloudDesc',
    ),
  ),
  alertTiming(SettingsRowText.translated('weatherSafetyAlertTiming')),
  alertDistance(
    SettingsRowText.translated(
      'weatherSafetyAlertDistance',
      subtitle: 'weatherSafetyAlertDistanceDesc',
    ),
  ),
  leadTime(
    SettingsRowText.translated(
      'weatherSafetyLeadTime',
      subtitle: 'weatherSafetyLeadTimeDesc',
    ),
  );

  const WeatherSafetyRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `adaptive-conditions` Settings section.
enum AdaptiveConditionsRows with SettingsRowEntry {
  adaptiveConditions(SettingsRowText('Adaptive conditions')),
  swapDefaults(SettingsRowText('Swap defaults')),
  enabledNewSchedulers(
    SettingsRowText(
      'Enabled for new schedulers',
      subtitle:
          'New TargetScheduler steps start with adaptive swap enabled and use the score floor below. Existing steps are not changed.',
    ),
  ),
  scoreFloor(
    SettingsRowText(
      'Score floor',
      subtitle:
          'When the live conditions score falls below this 0-100 floor, the scheduler can swap to a better target.',
    ),
  ),
  swapHysteresis(
    SettingsRowText(
      'Swap hysteresis',
      subtitle: 'Minimum seconds between adaptive target swaps. Range 0-3600.',
    ),
  ),
  scoreWeights(SettingsRowText('Score weights')),
  transparencyWeight(
    SettingsRowText(
      'Transparency weight',
      subtitle:
          'Influence of cloudless, clear-sky transparency in the composed conditions score.',
    ),
  ),
  seeingWeight(
    SettingsRowText(
      'Seeing weight',
      subtitle: 'Influence of star sharpness and atmospheric steadiness.',
    ),
  ),
  cloudWeight(
    SettingsRowText(
      'Cloud weight',
      subtitle: 'Influence of cloud cover and opacity estimates.',
    ),
  ),
  windWeight(
    SettingsRowText(
      'Wind weight',
      subtitle:
          'Influence of wind speed when choosing whether to stay on target.',
    ),
  );

  const AdaptiveConditionsRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `end-of-night-calibration` Settings section.
enum EndOfNightCalibrationRows with SettingsRowEntry {
  whenImagingEnds(SettingsRowText('When imaging ends')),
  takeDarksBiasWhen(
    SettingsRowText(
      'Take darks and bias when imaging ends',
      subtitle:
          'Starts when a run that took light frames completes, is ended by dawn, or the scheduler ends the night. An operator stop does not start it.',
    ),
  ),
  mountBeforeDarks(
    SettingsRowText(
      'Mount before the darks',
      subtitle:
          'Guiding is stopped first. A mount the night already parked is left parked.',
    ),
  ),
  warmCameraUpAfterwards(
    SettingsRowText(
      'Warm the camera up afterwards',
      subtitle:
          'Raises the set-point gradually once the frames are taken, then switches the cooler off.',
    ),
  ),
  frames(SettingsRowText('Frames')),
  darksPerLightSetting(
    SettingsRowText(
      'Darks per light setting',
      subtitle:
          'One set for each exposure, gain, offset, binning and set-point used tonight, at that set-point.',
    ),
  ),
  biasFrames(
    SettingsRowText(
      'Bias frames',
      subtitle: 'One set for each gain, offset, binning and set-point.',
    ),
  ),
  reusingLibrary(SettingsRowText('Reusing the library')),
  keepLibraryDarks(
    SettingsRowText(
      'Keep library darks for',
      subtitle:
          'A set the dark library already holds at the same gain, offset, binning, read mode and set-point is not retaken. Bias masters stay valid for good; dark masters for this many days, then they are taken again.',
    ),
  ),
  blockingLight(SettingsRowText('Blocking the light')),
  withoutDarkSlotFilter(
    SettingsRowText(
      'Without a dark slot in the filter wheel',
      subtitle:
          'The frames are taken through a wheel slot named Dark, Blank, Opaque, Closed, Shutter, Cap or Blocked. Without one, Skotiq can ask you to cap the telescope or skip the darks and bias.',
    ),
  ),
  waitCap(
    SettingsRowText(
      'Wait for the cap',
      subtitle:
          'How long to wait for you to confirm the telescope is capped before skipping the darks and bias.',
    ),
  );

  const EndOfNightCalibrationRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `darkroom` Settings section.
enum DarkroomRows with SettingsRowEntry {
  nightEndAutomationDarkroom(
    SettingsRowText('Night-end automation is in the Darkroom'),
  );

  const DarkroomRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `delivery` Settings section.
enum DeliveryRows with SettingsRowEntry {
  delivery(SettingsRowText('Delivery')),
  deliveryDestinations(SettingsRowText('Delivery destinations')),
  pairedDesktopPulls(SettingsRowText('Paired desktop pulls')),
  nameRow(SettingsRowText('Name')),
  rigNameDeliveredFiles(SettingsRowText('Rig name in delivered files')),
  folder(SettingsRowText('Folder')),
  host(SettingsRowText('Host')),
  port(SettingsRowText('Port')),
  user(SettingsRowText('User')),
  remoteDirectory(SettingsRowText('Remote directory')),
  privateKey(SettingsRowText('Private key')),
  peerId(SettingsRowText('Peer id'));

  const DeliveryRows(this.text);

  @override
  final SettingsRowText text;
}
