// The Imaging group of the settings row catalog.
part of '../settings_rows.dart';

/// The searchable texts of the `imaging` Settings section.
enum ImagingRows with SettingsRowEntry {
  archiveFormat(SettingsRowText('Archive format')),
  xisfCompression(
    SettingsRowText(
      'XISF compression',
      subtitle:
          'Smaller files at no cost to the pixels. Byte shuffling helps 16-bit frames compress further',
    ),
  ),
  xisfChecksums(
    SettingsRowText(
      'XISF checksums',
      subtitle:
          'Store a SHA-1 checksum with each frame so damage on disk is caught when the frame is opened',
    ),
  ),
  imaging(SettingsRowText('Imaging')),
  fileFormat(SettingsRowText('File format')),
  cameraRawFiles(
    SettingsRowText(
      'Camera raw files',
      subtitle:
          'For DSLR and mirrorless cameras. The raw file is kept exactly as the camera made it; the archive file (the format above) also records the telescope, mount and site. Loop frames you choose to save are always saved as the archive file only, even with "Camera raw only".',
    ),
  ),
  fileNamingPattern(
    SettingsRowText(
      'File naming pattern',
      subtitle: 'Folders and file name, separated by /.',
    ),
  );

  const ImagingRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `adaptive-exposure` Settings section.
enum AdaptiveExposureRows with SettingsRowEntry {
  adaptiveExposure(SettingsRowText('Adaptive exposure')),
  globalDefault(SettingsRowText('Global default')),
  enableGlobalDefault(
    SettingsRowText(
      'Enable global default',
      subtitle:
          'Apply adaptive exposure to capture steps that have no settings of their own',
    ),
  ),
  referenceSkyBrightness(
    SettingsRowText(
      'Reference sky brightness',
      subtitle:
          'The darkness your planned exposures were chosen for, in mag/arcsec²',
    ),
  ),
  shortestExposure(
    SettingsRowText(
      'Shortest exposure',
      subtitle: 'Adaptive exposure never goes below this',
    ),
  ),
  longestExposure(
    SettingsRowText(
      'Longest exposure',
      subtitle: 'Adaptive exposure never goes above this',
    ),
  ),
  perFilterOverrides(SettingsRowText('Per-filter overrides')),
  minS(SettingsRowText('min s')),
  maxS(SettingsRowText('max s'));

  const AdaptiveExposureRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `image-grading` Settings section.
enum ImageGradingRows with SettingsRowEntry {
  imageGrading(SettingsRowText('Image grading')),
  masterToggle(SettingsRowText('Master toggle')),
  enableImageGrading(
    SettingsRowText(
      'Enable image grading',
      subtitle:
          'When on, every captured frame is scored against the thresholds below. Bad frames are moved to the reject folder.',
    ),
  ),
  againstNight(SettingsRowText('Against the night')),
  hfrAboveBaseline(
    SettingsRowText(
      'HFR above baseline',
      subtitle:
          'Reject if HFR is more than this percent above the baseline: the median of the recent accepted frames of the same target and filter. Leave blank to disable.',
    ),
  ),
  eccentricityAboveBaseline(
    SettingsRowText(
      'Eccentricity above baseline',
      subtitle:
          'Reject if star eccentricity is more than this percent above the baseline of the same target and filter. Trailed or elongated stars trip it; also turns on the trail check. Leave blank to disable.',
    ),
  ),
  starCountBelowBaseline(
    SettingsRowText(
      'Star count below baseline',
      subtitle:
          "Reject if the star count falls more than this percent below the baseline of the same target and filter, scaled to the frame's altitude. Trips when clouds roll in, stars trail, or the slew misses the target. Leave blank to disable.",
    ),
  ),
  absoluteLimits(SettingsRowText('Absolute limits')),
  hfrMaxPixels(SettingsRowText('HFR max (pixels)')),
  eccentricityMax(SettingsRowText('Eccentricity max')),
  starCountMin(
    SettingsRowText(
      'Star count min',
      subtitle:
          'Off by default. Reject if fewer stars than this are detected. Leave blank to grade against the night only.',
    ),
  ),
  rejectStreaks(SettingsRowText('Reject streaks')),
  notifyAfterConsecutiveRejects(
    SettingsRowText(
      'Notify after consecutive rejects',
      subtitle:
          'Send one notification when this many frames in a row are rejected: something is probably wrong (drifted focus, clouds, dome misalignment). The run keeps going and every frame is kept; rejects go to the Reject folder.',
    ),
  ),
  rejectFolder(SettingsRowText('Reject folder')),
  rejectFolderPath(
    SettingsRowText(
      'Reject folder path',
      subtitle:
          "Where rejected frames go. Leave blank for a Reject folder beside the frames, <save_path>/<target>/Reject/. A relative path is taken from the frames' folder; an absolute path is used as it is.",
    ),
  ),
  recenterAfterDriftTrigger(
    SettingsRowText(
      'Recenter after drift trigger',
      subtitle:
          'Plate solve every saved light frame and recenter between exposures when the target drifts too far. Applies to the next run; saved for all sequences.',
    ),
  ),
  maximumDrift(
    SettingsRowText(
      'Maximum drift',
      subtitle:
          'Default: 30 arcseconds. Measured from the first successfully solved light frame after initial centering, separately for each target. The reference stays fixed for the run. Frames beyond the limit are marked Off target while automatic recentering is enabled.',
    ),
  ),
  detectObstructions(
    SettingsRowText(
      'Detect obstructions',
      subtitle:
          'Off by default. Watch for trees or a roof entering the field: stars fade while the sky background stays the same, and a frame higher in the sky still has stars. Clouds can look the same, so a confirmed obstruction only notifies unless you choose Move on below.',
    ),
  ),
  whenObstructionConfirmed(
    SettingsRowText(
      'When an obstruction is confirmed',
      subtitle:
          "Notify: tell you and keep imaging the target. Move on: mark its frames Obstructed, save the spot to this site's horizon and go to the next target that is up and clear; with none left, the night ends and the plan's end steps run.",
    ),
  );

  const ImageGradingRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `annotations` Settings section.
enum AnnotationsRows with SettingsRowEntry {
  annotations(SettingsRowText('Annotations')),
  display(SettingsRowText('Display')),
  enableAnnotations(
    SettingsRowText(
      'Enable annotations',
      subtitle: 'Show object annotations on images',
    ),
  ),
  showLabels(
    SettingsRowText(
      'Show labels',
      subtitle: 'Display object names next to markers',
    ),
  ),
  showMagnitudes(
    SettingsRowText(
      'Show magnitudes',
      subtitle: 'Display magnitude values with labels',
    ),
  ),
  maxObjectsDisplay(
    SettingsRowText(
      'Max objects to display',
      subtitle: 'Limit number of annotations for performance',
    ),
  ),
  gridOverlay(
    SettingsRowText(
      'Grid overlay',
      subtitle: 'Grid type: pixel, celestial RA/Dec, or off',
    ),
  ),
  magnitudeFilter(SettingsRowText('Magnitude filter')),
  minimumMagnitude(
    SettingsRowText(
      'Minimum magnitude',
      subtitle: 'Brightest objects to show (lower = brighter)',
    ),
  ),
  maximumMagnitude(
    SettingsRowText(
      'Maximum magnitude',
      subtitle: 'Faintest objects to show (higher = fainter)',
    ),
  ),
  objectTypes(SettingsRowText('Object types')),
  galaxies(SettingsRowText('Galaxies')),
  nebulae(SettingsRowText('Nebulae')),
  starClusters(SettingsRowText('Star clusters')),
  planetaryNebulae(SettingsRowText('Planetary nebulae')),
  stars(SettingsRowText('Stars')),
  otherObjects(SettingsRowText('Other objects')),
  fadeEffects(SettingsRowText('Fade effects')),
  fadeWhenNotHovering(
    SettingsRowText(
      'Fade when not hovering',
      subtitle: 'Dim annotations when mouse leaves image',
    ),
  ),
  hoverOpacity(
    SettingsRowText(
      'Hover opacity',
      subtitle: 'Brightness when mouse is over image',
    ),
  ),
  idleOpacity(
    SettingsRowText(
      'Idle opacity',
      subtitle: 'Brightness when mouse leaves image',
    ),
  ),
  fadeDuration(
    SettingsRowText(
      'Fade duration',
      subtitle: 'Animation speed in milliseconds',
    ),
  ),
  clickIdentify(SettingsRowText('Click to identify')),
  enableClickIdentify(
    SettingsRowText(
      'Enable click to identify',
      subtitle: 'Click on image to identify objects',
    ),
  ),
  searchRadius(
    SettingsRowText(
      'Search radius',
      subtitle: 'Distance to search for objects (arcseconds)',
    ),
  ),
  markerStyles(SettingsRowText('Marker styles')),
  strokeWidth(
    SettingsRowText('Stroke width', subtitle: 'Thickness of marker outlines'),
  ),
  labelFontSize(
    SettingsRowText('Label font size', subtitle: 'Size of text labels'),
  ),
  scaleObjectSize(
    SettingsRowText(
      'Scale by object size',
      subtitle: 'Larger objects get larger markers',
    ),
  ),
  automation(SettingsRowText('Automation')),
  autoAnnotateImages(
    SettingsRowText(
      'Auto-annotate images',
      subtitle: 'Automatically annotate plate-solved images',
    ),
  );

  const AnnotationsRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `catalogs` Settings section.
enum CatalogsRows with SettingsRowEntry {
  deleteCatalogs(SettingsRowText('Delete catalogs')),
  deleteAnnotationCatalog(SettingsRowText('Delete annotation catalog')),
  hygStarDatabase(SettingsRowText('HYG star database')),
  openngc(SettingsRowText('OpenNGC')),
  catalogs(SettingsRowText('Catalogs')),
  advanced(SettingsRowText('Advanced')),
  downloadCatalogs(SettingsRowText('Download catalogs')),
  actions(SettingsRowText('Actions')),
  gladeGalaxyCatalog(SettingsRowText('GLADE+ galaxy catalog')),
  deepStarTierTycho(SettingsRowText('Deep-Star Tier (Tycho-2 / Gaia)')),
  minorPlanetsCometsMpc(SettingsRowText('Minor Planets & Comets (MPC)')),
  mirrorAddress(SettingsRowText('Mirror address'));

  const CatalogsRows(this.text);

  @override
  final SettingsRowText text;
}
