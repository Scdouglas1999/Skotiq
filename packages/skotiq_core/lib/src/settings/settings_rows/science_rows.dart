// The Science group of the settings row catalog.
part of '../settings_rows.dart';

/// The searchable texts of the `science` Settings section.
enum ScienceRows with SettingsRowEntry {
  science(SettingsRowText('Science')),
  mode(SettingsRowText('Mode')),
  showAdvancedOverlayControls(
    SettingsRowText(
      'Show advanced overlay controls',
      subtitle:
          'Adds PSF, residual, and tile-map layers to the Imaging overlays menu.',
    ),
  ),
  scienceOverlays(
    SettingsRowText(
      'Science overlays',
      subtitle: 'Enable overlays such as PSF map, residual vectors, and tracks',
    ),
  ),
  features(SettingsRowText('Features')),
  liveDifferentialPhotometry(
    SettingsRowText(
      'Live differential photometry',
      subtitle: 'Target/comparison tracking and live light curves',
    ),
  ),
  perFramePhotometricCalibration(
    SettingsRowText(
      'Per-frame photometric calibration',
      subtitle: 'Compute zeropoint and limiting magnitude',
    ),
  ),
  transparencyExtinction(
    SettingsRowText(
      'Transparency and extinction',
      subtitle: 'Track atmospheric transparency over time',
    ),
  ),
  psfFieldMap(
    SettingsRowText(
      'PSF field map',
      subtitle: 'Analyze field-wide seeing and tilt patterns',
    ),
  ),
  astrometricResiduals(
    SettingsRowText(
      'Astrometric residuals',
      subtitle: 'Map catalog offsets across each solved frame',
    ),
  ),
  skyAtlas(
    SettingsRowText(
      'Your Sky atlas',
      subtitle:
          'Off unless you turn it on. Stacks each accepted, solved light into your sky atlas: about 1.5',
    ),
  ),
  newFramesStopBeing(
    SettingsRowText(
      'New frames stop being added to the atlas when it reaches this size. Nothing is deleted. 0 means no limit.',
    ),
  ),
  movingObjectMode(
    SettingsRowText(
      'Moving object mode',
      subtitle: 'Detect and track moving candidates',
    ),
  ),
  narrowbandLineRatios(
    SettingsRowText(
      'Narrowband line ratios',
      subtitle: 'Generate SII/Ha, OIII/Ha, and SII/OIII products',
    ),
  ),
  frameQualityMaps(
    SettingsRowText(
      'Frame quality maps',
      subtitle: 'Compute clipping, uniformity, background and SNR tile maps',
    ),
  ),
  n3dScienceSurfaces(
    SettingsRowText(
      '3D science surfaces',
      subtitle: 'Enable surface explorer and interactive mesh rendering',
    ),
  ),
  writeScienceKeywordsFits(
    SettingsRowText(
      'Write science keywords to FITS',
      subtitle:
          "Stamp MAGZP / MAGZPERR / TRANSPAR back into the FITS header so PixInsight, AstroPixelProcessor, and Siril can read Skotiq's photometric measurements directly from the captured frame.",
    ),
  ),
  photometricCatalog(SettingsRowText('Photometric catalog')),
  aavso(SettingsRowText('AAVSO')),
  aavsoObserverCode(
    SettingsRowText(
      'AAVSO observer code',
      subtitle:
          'Your assigned AAVSO observer initials (1-5 chars, e.g., "XYZ")',
    ),
  ),
  minorPlanetCenterMpc(SettingsRowText('Minor Planet Center (MPC)')),
  mpcObservatoryCode(
    SettingsRowText(
      'MPC observatory code',
      subtitle:
          'Your 3-character MPC observatory code (e.g., "G40"). Required for MPC report export.',
    ),
  ),
  astrometricCatalog(
    SettingsRowText(
      'Astrometric catalog',
      subtitle:
          'Reference catalog your solver uses (ADES astCat, e.g. "Gaia2"). Blank reports as UNK.',
    ),
  ),
  observerIdentity(SettingsRowText('Observer identity')),
  observerName(
    SettingsRowText(
      'Observer name',
      subtitle: 'Written into MPC ADES headers and the TNS reporter field.',
    ),
  ),
  transientNameServerTns(SettingsRowText('Transient Name Server (TNS)')),
  botId(
    SettingsRowText('Bot id', subtitle: 'Your TNS bot id (tns_marker tns_id).'),
  ),
  botName(
    SettingsRowText(
      'Bot name',
      subtitle: 'Your TNS bot name (tns_marker name).',
    ),
  ),
  reportingGroupId(
    SettingsRowText(
      'Reporting group id',
      subtitle: 'Your TNS reporting_group_id.',
    ),
  ),
  dataSourceId(
    SettingsRowText(
      'Data source id',
      subtitle: 'Your TNS discovery_data_source_id.',
    ),
  ),
  reporterName(
    SettingsRowText(
      'Reporter name',
      subtitle: 'Reporter shown on TNS (falls back to observer name).',
    ),
  ),
  camera(SettingsRowText('Camera')),
  cameraReadNoiseE(
    SettingsRowText(
      'Camera read noise (e⁻)',
      subtitle:
          'At the camera gain you image at. Used for limiting magnitude (default 3.5)',
    ),
  ),
  cameraGainEAdu(
    SettingsRowText(
      'Camera gain (e⁻/ADU)',
      subtitle:
          'Electrons per ADU at the camera gain you image at; it changes with that gain. Used for limiting magnitude (assumes 1.0 when unset)',
    ),
  ),
  saturationLevelAdu(
    SettingsRowText(
      'Saturation level (ADU)',
      subtitle:
          'Stars peaking above this are left out of photometry. Set it a little below the highest value your frames reach',
    ),
  ),
  botApiKey(SettingsRowText('Bot API key')),
  useTnsSandbox(
    SettingsRowText(
      'Use TNS sandbox',
      subtitle:
          'Submit to the TNS sandbox instead of production (no public record).',
    ),
  ),
  deepCatalogLookupsApass(
    SettingsRowText(
      'Deep catalog lookups (APASS DR9)',
      subtitle:
          'Fetch B/V photometry to ~mag 16 from VizieR for zero-point calibration and the transform wizard. Cached per field for offline reuse; falls back to the bundled star catalog when off or unreachable.',
    ),
  ),
  autoConfigureCamera(SettingsRowText('Auto-configure from camera')),
  skyStorage(SettingsRowText('Your Sky storage'));

  const ScienceRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `observation-log` Settings section.
enum ObservationLogRows with SettingsRowEntry {
  observationLog(SettingsRowText('Observation log'));

  const ObservationLogRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `observing-lists` Settings section.
enum ObservingListsRows with SettingsRowEntry {
  observingLists(SettingsRowText('Observing lists')),
  noObservingListsYet(SettingsRowText.status('No observing lists yet'));

  const ObservingListsRows(this.text);

  @override
  final SettingsRowText text;
}
