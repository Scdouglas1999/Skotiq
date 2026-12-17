// The settings these features keep in the `app_settings` key/value store must
// read and write the same rows as the build their declarations were moved
// from (c4386947c): calibration (dark library, defect map), meridian flip,
// polar alignment, the active planning project, the decision log, Science,
// transient alerts, notification routing, flats and the capture settings.
// The notification transports' rows were recorded the same way from the build
// they were moved from (c4637e7f5).
//
// `test/fixtures/settings/base_feature_settings.json` was produced by that
// build with `SKOTIQ_STORE_PINS_UPDATE=1`: for each feature, what it read from
// a set of stored rows (well-formed, missing, and text no build writes), and
// the rows each of its writes left behind.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/models/alerts/transient_alert.dart';
import 'package:skotiq_core/src/models/calibration/dark_library_match_tolerances.dart';
import 'package:skotiq_core/src/models/imaging/imaging_models.dart';
import 'package:skotiq_core/src/models/defect_map.dart';
import 'package:skotiq_core/src/models/meridian_flip_settings.dart';
import 'package:skotiq_core/src/models/polar_alignment_config.dart';
import 'package:skotiq_core/src/models/notification/notification_categories.dart';
import 'package:skotiq_core/src/models/notification/transport_configs.dart';
import 'package:skotiq_core/src/models/science/science_models.dart';
import 'package:skotiq_core/src/providers/dark_library_provider.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/defect_map_provider.dart';
import 'package:skotiq_core/src/providers/flat_wizard_provider.dart';
import 'package:skotiq_core/src/providers/imaging_provider.dart';
import 'package:skotiq_core/src/providers/meridian_flip_provider.dart';
import 'package:skotiq_core/src/providers/notification_router_provider.dart';
import 'package:skotiq_core/src/providers/planning_provider.dart';
import 'package:skotiq_core/src/providers/polar_alignment_provider.dart';
import 'package:skotiq_core/src/providers/profiles_provider.dart';
import 'package:skotiq_core/src/models/equipment_profile_model.dart';
import 'package:skotiq_core/src/providers/replay_debug_provider.dart';
import 'package:skotiq_core/src/providers/science_provider.dart';
import 'package:skotiq_core/src/services/science/science_settings.dart';
import 'package:skotiq_core/src/services/notification/secrets_store.dart';
import 'package:skotiq_core/src/services/calibration_service.dart'
    show CalibrationSettings;
import 'package:skotiq_core/src/settings/store_settings.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart'
    show autoConnectSettingsProvider;
import 'package:skotiq_core/src/providers/transient_alert_provider.dart';

const _fixturePath = 'test/fixtures/settings/base_feature_settings.json';

class _Probe {
  const _Probe({
    required this.name,
    required this.keys,
    required this.read,
    this.rowSets = const {},
    this.writes = const {},
    this.overrides = const [],
  });

  final String name;

  /// Every row the feature reads or writes.
  final List<String> keys;

  /// What the feature holds, as JSON, once it has loaded.
  final Future<Object?> Function(ProviderContainer container) read;

  /// Stored rows to read from, by label. Every probe is also read with none
  /// of its rows stored.
  final Map<String, Map<String, String>> rowSets;

  /// Writes through the feature's own API, by label. Each runs on a store
  /// holding none of the feature's rows, after the ones before it.
  final Map<String, Future<void> Function(ProviderContainer container)> writes;

  final List<Override> overrides;
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 40));

Future<Object?> _capture(Future<Object?> Function() read) async {
  try {
    return await read();
  } catch (error) {
    return {'error': error.runtimeType.toString()};
  }
}

Map<String, Object?> _science(ScienceSettings s) => {
  'advancedModeEnabled': s.advancedModeEnabled,
  'overlayEnabled': s.overlayEnabled,
  'photometryEnabled': s.photometryEnabled,
  'photometricCalibrationEnabled': s.photometricCalibrationEnabled,
  'transparencyEnabled': s.transparencyEnabled,
  'psfMapEnabled': s.psfMapEnabled,
  'astrometricResidualsEnabled': s.astrometricResidualsEnabled,
  'movingObjectsEnabled': s.movingObjectsEnabled,
  'skyAtlasEnabled': s.skyAtlasEnabled,
  'skyAtlasLimitGb': s.skyAtlasLimitGb,
  'narrowbandRatiosEnabled': s.narrowbandRatiosEnabled,
  'frameQualityMapsEnabled': s.frameQualityMapsEnabled,
  'surface3dEnabled': s.surface3dEnabled,
  'manualPurgeOnly': s.manualPurgeOnly,
  'fitsHeaderWritebackEnabled': s.fitsHeaderWritebackEnabled,
  'mpcObservatoryCode': s.mpcObservatoryCode,
  'aavsoObserverCode': s.aavsoObserverCode,
  'observerName': s.observerName,
  'mpcAstrometricCatalog': s.mpcAstrometricCatalog,
  'tnsBotId': s.tnsBotId,
  'tnsBotName': s.tnsBotName,
  'tnsReportingGroupId': s.tnsReportingGroupId,
  'tnsDataSourceId': s.tnsDataSourceId,
  'tnsReporterName': s.tnsReporterName,
  'tnsUseSandbox': s.tnsUseSandbox,
  'frameGradeRulesJson': s.frameGradeRulesJson,
  'scienceGuideCollapsed': s.scienceGuideCollapsed,
};

const _scienceKeys = [
  'science.advanced_mode.enabled',
  'science.overlay.enabled',
  'science.feature.photometry',
  'science.feature.photometric_calibration',
  'science.feature.transparency',
  'science.feature.psf_map',
  'science.feature.astrometric_residuals',
  'science.feature.moving_objects',
  'science.feature.narrowband_ratios',
  'science.feature.frame_quality_maps',
  'science.feature.surface3d',
  'science.feature.sky_atlas',
  'science.sky_atlas.limit_gb',
  'science.retention.manual_purge_only',
  'science.writeback.fits_header_enabled',
  'science.mpc.observatory_code',
  'science.aavso.observer_code',
  'science.observer.name',
  'science.mpc.ast_cat',
  'science.tns.bot_id',
  'science.tns.bot_name',
  'science.tns.group_id',
  'science.tns.source_id',
  'science.tns.reporter',
  'science.tns.use_sandbox',
  'science.grading.rules_json',
  'science.guide.collapsed',
  'image_grading_enabled',
];

const _scienceBoolKeys = [
  'science.advanced_mode.enabled',
  'science.overlay.enabled',
  'science.feature.photometry',
  'science.feature.photometric_calibration',
  'science.feature.transparency',
  'science.feature.psf_map',
  'science.feature.astrometric_residuals',
  'science.feature.moving_objects',
  'science.feature.narrowband_ratios',
  'science.feature.frame_quality_maps',
  'science.feature.surface3d',
  'science.feature.sky_atlas',
  'science.retention.manual_purge_only',
  'science.writeback.fits_header_enabled',
  'science.tns.use_sandbox',
  'science.guide.collapsed',
];

Map<String, String> _allScienceBools(String text) => {
  for (final key in _scienceBoolKeys) key: text,
};

const _vizKeys = [
  'science.overlay.opacity',
  'science.overlay.live_grid_rows',
  'science.overlay.live_grid_cols',
  'science.overlay.analysis_grid_rows',
  'science.overlay.analysis_grid_cols',
];

Map<String, Object?> _viz(ScienceVisualizationPrefs p) => {
  'overlayOpacity': p.overlayOpacity,
  'liveGridRows': p.liveGridRows,
  'liveGridCols': p.liveGridCols,
  'analysisGridRows': p.analysisGridRows,
  'analysisGridCols': p.analysisGridCols,
};

const _photometryKeys = [
  'science.photometry.differential_active',
  'science.photometry.target_anchor',
  'science.photometry.comparison_anchors',
];

const _anchorA = PhotometryAnchor(
  objectId: 'a',
  label: 'A',
  raDegrees: 10.5,
  decDegrees: -3.25,
);
const _anchorB = PhotometryAnchor(
  objectId: 'b',
  label: 'B',
  raDegrees: 11,
  decDegrees: 4,
);

Map<String, Object?> _photometry(SciencePhotometrySelection s) => {
  'differentialEnabled': s.differentialEnabled,
  'target': s.target?.toJson(),
  'comparisons': [for (final c in s.comparisons) c.toJson()],
};

const _transientKeys = [
  'transient_alert_enabled_sources',
  'transient_alert_types_to_monitor',
  'transient_alert_magnitude_threshold',
  'transient_alert_notify_on_new',
  'transient_alert_auto_queue_bright',
  'transient_alert_auto_queue_magnitude',
];

Map<String, Object?> _transient(TransientAlertSettings s) => {
  'enabledSources': [for (final v in s.enabledSources) v.name]..sort(),
  'typesToMonitor': [for (final v in s.typesToMonitor) v.name]..sort(),
  'magnitudeThreshold': s.magnitudeThreshold,
  'notifyOnNew': s.notifyOnNew,
  'autoQueueBright': s.autoQueueBright,
  'autoQueueMagnitude': s.autoQueueMagnitude,
};

Future<TransientAlertSettings> _transientSettings(ProviderContainer c) async {
  await c.read(transientAlertSettingsProvider.notifier).loaded;
  return c.read(transientAlertSettingsProvider);
}

const _transientStateKeys = [
  'transient_alert_state_at2026abc',
  'transient_alert_state_sn2026xy',
];

Map<String, Object?> _defectMap(DefectMapSettings s) => {
  'autoApply': s.autoApply,
  'method': s.method.wireValue,
  'kernel': s.kernel.diameter,
  'saveOriginal': s.saveOriginal,
  'loadError': s.loadError?.runtimeType.toString(),
};

Future<DefectMapSettings> _defectMapSettings(ProviderContainer c) async {
  await c.read(defectMapSettingsProvider.notifier).loaded;
  await _settle();
  return c.read(defectMapSettingsProvider);
}

const _defectMapKeys = [
  'defectMap.autoApply',
  'defectMap.method',
  'defectMap.kernelDiameter',
  'defectMap.saveOriginal',
];

const _profile = EquipmentProfileModel(id: 1, name: 'Rig');
const _captureKey = 'imaging_capture_settings_profile_1';

Map<String, Object?> _exposure(ExposureSettings s) => {
  'exposureTime': s.exposureTime,
  'gain': s.gain,
  'offset': s.offset,
  'binningX': s.binningX,
  'binningY': s.binningY,
  'filter': s.filter,
  'frameType': s.frameType.name,
};

Future<ExposureSettings> _exposureSettings(ProviderContainer c) async {
  c.listen(syncExposureFromProfileProvider, (_, __) {});
  await _settle();
  return c.read(exposureSettingsProvider);
}

final _probes = <_Probe>[
  _Probe(
    name: 'dark library tolerances',
    keys: const [
      'dark_library.exposure_tolerance',
      'dark_library.temp_tolerance',
    ],
    read: (c) async {
      await c.read(allSettingsProvider.future);
      final t = c.read(darkLibraryMatchTolerancesProvider);
      return {'exposureSecs': t.exposureSecs, 'temperatureC': t.temperatureC};
    },
    rowSets: const {
      'stored': {
        'dark_library.exposure_tolerance': '0.25',
        'dark_library.temp_tolerance': '2.0',
      },
      'whole numbers': {
        'dark_library.exposure_tolerance': '1',
        'dark_library.temp_tolerance': '3',
      },
      'unreadable': {'dark_library.temp_tolerance': 'warm'},
      'empty': {'dark_library.exposure_tolerance': ''},
      'negative': {'dark_library.temp_tolerance': '-1'},
    },
  ),
  _Probe(
    name: 'dark library settings',
    keys: const ['dark_library.temp_tolerance', 'calibration.auto_calibrate'],
    read: (c) async {
      final s = await c.read(darkLibrarySettingsProvider.future);
      return {
        'autoCalibrate': s.autoCalibrate,
        'temperatureTolerance': s.temperatureTolerance,
      };
    },
    rowSets: const {
      'stored': {
        'dark_library.temp_tolerance': '2.0',
        'calibration.auto_calibrate': 'true',
      },
      'unreadable': {
        'dark_library.temp_tolerance': 'warm',
        'calibration.auto_calibrate': 'TRUE',
      },
      'empty': {'dark_library.temp_tolerance': ''},
    },
    writes: {
      'tolerance 3.5': (c) => c
          .read(darkLibrarySettingsActionsProvider)
          .setTemperatureTolerance(3.5),
      'tolerance 4': (c) =>
          c.read(darkLibrarySettingsActionsProvider).setTemperatureTolerance(4),
    },
  ),
  _Probe(
    name: 'defect map',
    keys: _defectMapKeys,
    read: (c) async => _defectMap(await _defectMapSettings(c)),
    rowSets: const {
      'stored': {
        'defectMap.autoApply': 'true',
        'defectMap.method': 'mean',
        'defectMap.kernelDiameter': '5',
        'defectMap.saveOriginal': 'true',
      },
      'off': {
        'defectMap.autoApply': 'false',
        'defectMap.saveOriginal': 'false',
      },
      'unreadable': {
        'defectMap.autoApply': '1',
        'defectMap.method': 'gaussian',
        'defectMap.kernelDiameter': 'big',
        'defectMap.saveOriginal': 'TRUE',
      },
      'empty': {
        'defectMap.autoApply': '',
        'defectMap.method': '',
        'defectMap.kernelDiameter': '',
        'defectMap.saveOriginal': '',
      },
      'unknown kernel': {'defectMap.kernelDiameter': '4'},
    },
    writes: {
      'auto apply on': (c) async {
        await _defectMapSettings(c);
        await c.read(defectMapSettingsProvider.notifier).setAutoApply(true);
      },
      'method and kernel': (c) async {
        final notifier = c.read(defectMapSettingsProvider.notifier);
        await notifier.setMethod(DefectMapMethod.values.last);
        await notifier.setKernel(DefectMapKernelSize.values.last);
      },
      'keep the original': (c) =>
          c.read(defectMapSettingsProvider.notifier).setSaveOriginal(true),
      'auto apply off': (c) =>
          c.read(defectMapSettingsProvider.notifier).setAutoApply(false),
    },
  ),
  _Probe(
    name: 'meridian flip',
    keys: const ['meridian_flip_settings'],
    read: (c) async {
      final notifier = c.read(globalMeridianFlipSettingsProvider.notifier);
      await notifier.ensureLoaded();
      return c.read(globalMeridianFlipSettingsProvider).toJson();
    },
    rowSets: {
      'stored': {
        'meridian_flip_settings': jsonEncode(
          const MeridianFlipSettings().copyWith(minutesPastMeridian: 12),
        ),
      },
      'one field': const {
        'meridian_flip_settings': '{"minutesPastMeridian":7.5}',
      },
      'empty': const {'meridian_flip_settings': ''},
      'not json': const {'meridian_flip_settings': 'flip'},
      'not an object': const {'meridian_flip_settings': '[1]'},
    },
    writes: {
      'minutes after 9': (c) async {
        final notifier = c.read(globalMeridianFlipSettingsProvider.notifier);
        await notifier.ensureLoaded();
        await notifier.updateSettings(
          c
              .read(globalMeridianFlipSettingsProvider)
              .copyWith(minutesPastMeridian: 9),
        );
      },
      'back to the default': (c) => c
          .read(globalMeridianFlipSettingsProvider.notifier)
          .updateSettings(const MeridianFlipSettings()),
    },
  ),
  _Probe(
    name: 'polar alignment config',
    keys: const ['polar_alignment_config'],
    read: (c) async {
      c.read(polarAlignmentConfigProvider);
      await _settle();
      return c.read(polarAlignmentConfigProvider).toJson();
    },
    rowSets: {
      'stored': {
        'polar_alignment_config': jsonEncode(
          const PolarAlignmentConfig().copyWith(exposureTime: 7.5).toJson(),
        ),
      },
      'empty': const {'polar_alignment_config': ''},
      'not json': const {'polar_alignment_config': 'polar'},
    },
    writes: {
      'exposure 4': (c) async {
        c.read(polarAlignmentConfigProvider);
        await _settle();
        await c
            .read(polarAlignmentConfigProvider.notifier)
            .updateConfig(
              const PolarAlignmentConfig().copyWith(exposureTime: 4),
            );
      },
    },
  ),
  _Probe(
    name: 'active planning project',
    keys: const ['planning.active_project_id'],
    read: (c) async {
      await c.read(activeProjectIdProvider.notifier).loaded;
      return c.read(activeProjectIdProvider);
    },
    rowSets: const {
      'stored': {'planning.active_project_id': '12'},
      'spaces': {'planning.active_project_id': ' 12 '},
      'empty': {'planning.active_project_id': ''},
      'zero': {'planning.active_project_id': '0'},
      'not a number': {'planning.active_project_id': 'm31'},
    },
    writes: {
      'choose 7': (c) async {
        await c.read(activeProjectIdProvider.notifier).loaded;
        await c.read(activeProjectIdProvider.notifier).setActiveProject(7);
      },
      'choose none': (c) =>
          c.read(activeProjectIdProvider.notifier).setActiveProject(null),
    },
  ),
  _Probe(
    name: 'decision log',
    keys: const ['replay_debug.enabled', 'replay_debug.retention_days'],
    read: (c) async => {
      'enabled': await _capture(
        () => c.read(replayDebugEnabledProvider.future),
      ),
      'retentionDays': await _capture(
        () => c.read(replayDebugRetentionDaysProvider.future),
      ),
    },
    rowSets: const {
      'stored': {
        'replay_debug.enabled': 'false',
        'replay_debug.retention_days': '30',
      },
      'on': {'replay_debug.enabled': 'true'},
      'upper case and spaces': {
        'replay_debug.enabled': ' FALSE ',
        'replay_debug.retention_days': ' 45 ',
      },
      'unreadable': {
        'replay_debug.enabled': 'yes',
        'replay_debug.retention_days': 'month',
      },
      'empty': {'replay_debug.enabled': '', 'replay_debug.retention_days': ''},
      'out of range': {'replay_debug.retention_days': '0'},
      'too long': {'replay_debug.retention_days': '4000'},
    },
  ),
  _Probe(
    name: 'science settings',
    keys: _scienceKeys,
    read: (c) async => _science(await c.read(scienceSettingsProvider.future)),
    rowSets: {
      'all on': _allScienceBools('true'),
      'all off': _allScienceBools('false'),
      'upper case': _allScienceBools('TRUE'),
      'empty': {
        ..._allScienceBools(''),
        'science.sky_atlas.limit_gb': '',
        'science.tns.bot_id': '',
        'science.grading.rules_json': '',
      },
      'unreadable switch': const {'science.feature.photometry': 'yes'},
      'unreadable number': const {'science.tns.bot_id': 'bot'},
      'identity': const {
        'science.mpc.observatory_code': 'G40',
        'science.aavso.observer_code': 'XYZ',
        'science.observer.name': ' A. Observer ',
        'science.mpc.ast_cat': 'Gaia3',
        'science.tns.bot_id': '1234',
        'science.tns.bot_name': 'bot',
        'science.tns.group_id': '5',
        'science.tns.source_id': '6',
        'science.tns.reporter': 'A. Observer',
        'science.sky_atlas.limit_gb': '50',
        'science.grading.rules_json': '{"maxHfr":4.0}',
      },
      'atlas limit': const {'science.sky_atlas.limit_gb': '-3'},
      'atlas limit text': const {'science.sky_atlas.limit_gb': 'lots'},
      'grading by the older switch': const {'image_grading_enabled': 'true'},
    },
    writes: {
      'advanced on': (c) async {
        await c.read(scienceSettingsProvider.future);
        await c
            .read(scienceSettingsProvider.notifier)
            .setAdvancedModeEnabled(true);
      },
      'photometry off': (c) => c
          .read(scienceSettingsProvider.notifier)
          .setFeatureEnabled(ScienceFeature.photometry, false),
      'sky atlas on, 80 GB': (c) async {
        final notifier = c.read(scienceSettingsProvider.notifier);
        await notifier.setFeatureEnabled(ScienceFeature.skyAtlas, true);
        await notifier.setSkyAtlasLimitGb(80);
      },
      'negative atlas limit': (c) =>
          c.read(scienceSettingsProvider.notifier).setSkyAtlasLimitGb(-5),
      'identity': (c) async {
        final notifier = c.read(scienceSettingsProvider.notifier);
        await notifier.setMpcObservatoryCode('G40');
        await notifier.setAavsoObserverCode('XYZ');
        await notifier.setObserverName('A. Observer');
        await notifier.setMpcAstrometricCatalog('Gaia3');
        await notifier.setTnsBotId(1234);
        await notifier.setTnsBotName('bot');
        await notifier.setTnsReportingGroupId(5);
        await notifier.setTnsDataSourceId(6);
        await notifier.setTnsReporterName('A. Observer');
        await notifier.setTnsUseSandbox(true);
      },
      'the rest': (c) async {
        final notifier = c.read(scienceSettingsProvider.notifier);
        await notifier.setOverlayEnabled(false);
        await notifier.setFitsHeaderWritebackEnabled(false);
        await notifier.setScienceGuideCollapsed(true);
        for (final feature in ScienceFeature.values) {
          await notifier.setFeatureEnabled(feature, true);
        }
      },
    },
  ),
  _Probe(
    name: 'science overlay grid',
    keys: _vizKeys,
    read: (c) async =>
        _viz(await c.read(scienceVisualizationPrefsProvider.future)),
    rowSets: const {
      'stored': {
        'science.overlay.opacity': '0.5',
        'science.overlay.live_grid_rows': '8',
        'science.overlay.live_grid_cols': '10',
        'science.overlay.analysis_grid_rows': '48',
        'science.overlay.analysis_grid_cols': '64',
      },
      'out of range': {
        'science.overlay.opacity': '2',
        'science.overlay.live_grid_rows': '1',
        'science.overlay.live_grid_cols': '500',
        'science.overlay.analysis_grid_rows': '0',
        'science.overlay.analysis_grid_cols': '97',
      },
      'empty': {
        'science.overlay.opacity': '',
        'science.overlay.live_grid_rows': '',
      },
      'unreadable opacity': {'science.overlay.opacity': 'half'},
      'unreadable rows': {'science.overlay.live_grid_rows': '8.5'},
    },
    writes: {
      'save': (c) async {
        await c.read(scienceVisualizationPrefsProvider.future);
        await c
            .read(scienceVisualizationPrefsProvider.notifier)
            .savePrefs(
              const ScienceVisualizationPrefs(
                overlayOpacity: 0.6,
                liveGridRows: 6,
                liveGridCols: 8,
                analysisGridRows: 30,
                analysisGridCols: 40,
              ),
            );
      },
    },
  ),
  _Probe(
    name: 'differential photometry selection',
    keys: _photometryKeys,
    read: (c) async =>
        _photometry(await c.read(sciencePhotometrySelectionProvider.future)),
    rowSets: {
      'stored': {
        'science.photometry.differential_active': 'true',
        'science.photometry.target_anchor': jsonEncode(_anchorA.toJson()),
        'science.photometry.comparison_anchors': jsonEncode([
          _anchorB.toJson(),
        ]),
      },
      'install rows': const {
        'science.photometry.differential_active': 'false',
        'science.photometry.target_anchor': '',
        'science.photometry.comparison_anchors': '[]',
      },
      'unreadable switch': const {
        'science.photometry.differential_active': 'on',
      },
      'unreadable anchors': const {
        'science.photometry.target_anchor': 'vega',
        'science.photometry.comparison_anchors': '{}',
      },
    },
    writes: {
      'turn on': (c) async {
        await c.read(sciencePhotometrySelectionProvider.future);
        await c
            .read(sciencePhotometrySelectionProvider.notifier)
            .setDifferentialEnabled(true);
      },
      'target and comparison': (c) async {
        final notifier = c.read(sciencePhotometrySelectionProvider.notifier);
        await notifier.setTarget(_anchorA);
        await notifier.toggleComparison(_anchorB);
      },
      'clear comparisons': (c) => c
          .read(sciencePhotometrySelectionProvider.notifier)
          .clearComparisons(),
      'clear target': (c) =>
          c.read(sciencePhotometrySelectionProvider.notifier).setTarget(null),
      'clear all': (c) =>
          c.read(sciencePhotometrySelectionProvider.notifier).clearAll(),
    },
  ),
  _Probe(
    name: 'transient alert settings',
    keys: _transientKeys,
    read: (c) async => _transient(await _transientSettings(c)),
    rowSets: const {
      'stored': {
        'transient_alert_enabled_sources': '["tns"]',
        'transient_alert_types_to_monitor': '["supernova","nova"]',
        'transient_alert_magnitude_threshold': '13.5',
        'transient_alert_notify_on_new': 'false',
        'transient_alert_auto_queue_bright': 'true',
        'transient_alert_auto_queue_magnitude': '11.0',
      },
      'upper case and spaces': {
        'transient_alert_notify_on_new': ' FALSE ',
        'transient_alert_auto_queue_bright': 'TRUE',
      },
      'unreadable': {
        'transient_alert_enabled_sources': 'tns',
        'transient_alert_types_to_monitor': '{"a":1}',
        'transient_alert_magnitude_threshold': 'bright',
        'transient_alert_notify_on_new': '1',
        'transient_alert_auto_queue_bright': 'yes',
        'transient_alert_auto_queue_magnitude': 'NaN',
      },
      'empty': {
        'transient_alert_enabled_sources': '',
        'transient_alert_types_to_monitor': '',
        'transient_alert_magnitude_threshold': '',
        'transient_alert_notify_on_new': '',
        'transient_alert_auto_queue_bright': '',
        'transient_alert_auto_queue_magnitude': '',
      },
      'no sources': {
        'transient_alert_enabled_sources': '[]',
        'transient_alert_types_to_monitor': '["unknownKind","nova"]',
      },
    },
    writes: {
      'magnitude 14': (c) async {
        await _transientSettings(c);
        await c
            .read(transientAlertSettingsProvider.notifier)
            .setMagnitudeThreshold(14);
      },
      'switches': (c) async {
        final notifier = c.read(transientAlertSettingsProvider.notifier);
        await notifier.setNotifyOnNew(false);
        await notifier.setAutoQueueBright(true);
        await notifier.setAutoQueueMagnitude(10.5);
      },
      'toggle a source': (c) => c
          .read(transientAlertSettingsProvider.notifier)
          .toggleSource(TransientSource.manual),
    },
  ),
  _Probe(
    name: 'transient alert states',
    keys: _transientStateKeys,
    read: (c) async {
      await c.read(transientAlertStatesProvider.notifier).loaded;
      final states = c.read(transientAlertStatesProvider);
      return {
        for (final key in states.keys.toList()..sort()) key: states[key]!.name,
      };
    },
    rowSets: const {
      'stored': {
        'transient_alert_state_at2026abc': 'acknowledged',
        'transient_alert_state_sn2026xy': 'dismissed',
      },
      'unknown state': {'transient_alert_state_at2026abc': 'snoozed'},
    },
    writes: {
      'acknowledge': (c) async {
        await c.read(transientAlertStatesProvider.notifier).loaded;
        await c
            .read(transientAlertStatesProvider.notifier)
            .acknowledge('at2026abc');
      },
      'dismiss another': (c) =>
          c.read(transientAlertStatesProvider.notifier).dismiss('sn2026xy'),
      'clear all': (c) =>
          c.read(transientAlertStatesProvider.notifier).clearAll(),
    },
  ),
  _Probe(
    name: 'notification routing',
    keys: const [
      'notification_routing_matrix',
      'notification_legacy_credentials_carried_v1',
    ],
    read: (c) async =>
        (await c.read(notificationRoutingMatrixProvider.future)).toJson(),
    rowSets: {
      'stored': {
        'notification_routing_matrix': jsonEncode(
          NotificationRoutingMatrix.defaults()
              .withRule(
                NotificationCategory.custom,
                const NotificationRoutingRule(
                  transports: [NotificationTransportKind.discord],
                ),
              )
              .toJson(),
        ),
        'notification_legacy_credentials_carried_v1': 'true',
      },
      'empty': const {'notification_routing_matrix': ''},
      'not json': const {'notification_routing_matrix': 'everything'},
    },
    writes: {
      'save': (c) async {
        final matrix = await c.read(notificationRoutingMatrixProvider.future);
        await c
            .read(notificationRoutingMatrixProvider.notifier)
            .save(
              matrix.withRule(
                NotificationCategory.custom,
                const NotificationRoutingRule(
                  transports: [NotificationTransportKind.email],
                ),
              ),
            );
      },
    },
  ),
  _transport(
    'email transport',
    row: 'notification_transport_email',
    load: (c) => c.read(emailTransportConfigProvider.future),
    stored:
        '{"smtpHost":"smtp.example.org","smtpPort":465,"username":"rig",'
        '"password":"","useTls":true,"fromAddress":"rig@example.org",'
        '"toAddress":"me@example.org"}',
    withPlaintextSecret:
        '{"smtpHost":"smtp.example.org","smtpPort":465,"username":"rig",'
        '"password":"hunter2","useTls":false,"fromAddress":"rig@example.org",'
        '"toAddress":"me@example.org"}',
    save: (c) async {
      final config = await c.read(emailTransportConfigProvider.future);
      await c
          .read(emailTransportConfigProvider.notifier)
          .save(
            config.copyWith(
              smtpHost: 'mail.example.net',
              password: 'secret',
              toAddress: 'you@example.net',
            ),
          );
    },
  ),
  _transport(
    'webhook transport',
    row: 'notification_transport_webhookGeneric',
    load: (c) => c.read(webhookTransportConfigProvider.future),
    stored: '{"url":"","headers":{},"bodyTemplate":"{{title}}"}',
    withPlaintextSecret:
        '{"url":"https://hooks.example.org/rig",'
        '"headers":{"Authorization":"Bearer abc"},"bodyTemplate":null}',
    save: (c) async {
      final config = await c.read(webhookTransportConfigProvider.future);
      await c
          .read(webhookTransportConfigProvider.notifier)
          .save(
            config.copyWith(
              url: 'https://hooks.example.net/n',
              headers: const {'X-Token': 't'},
              bodyTemplate: '{{body}}',
            ),
          );
    },
  ),
  _transport(
    'pushover transport',
    row: 'notification_transport_pushover',
    alsoWrites: const ['pushover_key', 'pushover_user'],
    load: (c) => c.read(pushoverTransportConfigProvider.future),
    stored: '{"apiToken":"","userKey":"","device":"phone","priority":1}',
    withPlaintextSecret:
        '{"apiToken":"tok","userKey":"usr","device":null,"priority":-1}',
    save: (c) async {
      final config = await c.read(pushoverTransportConfigProvider.future);
      await c
          .read(pushoverTransportConfigProvider.notifier)
          .save(config.copyWith(apiToken: 'a', userKey: 'u', priority: 2));
    },
  ),
  _transport(
    'telegram transport',
    row: 'notification_transport_telegram',
    load: (c) => c.read(telegramTransportConfigProvider.future),
    stored: '{"botToken":"","chatId":"-100","disableNotification":true}',
    withPlaintextSecret:
        '{"botToken":"123:abc","chatId":"42","disableNotification":false}',
    save: (c) async {
      final config = await c.read(telegramTransportConfigProvider.future);
      await c
          .read(telegramTransportConfigProvider.notifier)
          .save(config.copyWith(botToken: '9:z', chatId: '7'));
    },
  ),
  _transport(
    'discord transport',
    row: 'notification_transport_discord',
    alsoWrites: const ['discord_webhook'],
    load: (c) => c.read(discordTransportConfigProvider.future),
    stored:
        '{"webhookUrl":"","username":"Rig",'
        '"avatarUrl":"https://example.com/a.png"}',
    withPlaintextSecret:
        '{"webhookUrl":"https://discord.com/api/webhooks/1/abc",'
        '"username":null,"avatarUrl":null}',
    save: (c) async {
      final config = await c.read(discordTransportConfigProvider.future);
      await c
          .read(discordTransportConfigProvider.notifier)
          .save(
            config.copyWith(
              webhookUrl: 'https://discord.com/api/webhooks/2/def',
              username: 'Scope',
            ),
          );
    },
  ),
  _transport(
    'mqtt transport',
    row: 'notification_transport_mqtt',
    load: (c) => c.read(mqttTransportConfigProvider.future),
    stored:
        '{"host":"broker.local","port":8883,"username":"rig","password":null,'
        '"topic":"rig/n","qos":2,"retain":true,"useTls":true,'
        '"clientId":"scope"}',
    withPlaintextSecret:
        '{"host":"broker.local","port":1883,"username":"rig",'
        '"password":"pw","topic":"rig/n","qos":1,"retain":false,'
        '"useTls":false,"clientId":"scope"}',
    save: (c) async {
      final config = await c.read(mqttTransportConfigProvider.future);
      await c
          .read(mqttTransportConfigProvider.notifier)
          .save(config.copyWith(host: 'mqtt.example.net', password: 'pw2'));
    },
  ),
  _Probe(
    name: 'flat settings',
    keys: const ['flat_wizard_global_settings'],
    read: (c) async {
      c.read(flatWizardProvider);
      await _settle();
      return c.read(flatWizardProvider).globalSettings.toJson();
    },
    rowSets: const {
      'stored': {
        'flat_wizard_global_settings':
            '{"savePath":"/data/flats","histogramTarget":40.0,'
            '"tolerancePercent":5.0,"frameCount":30,'
            '"createDateSubfolder":false,"createFilterSubfolders":false}',
      },
      'some fields': {
        'flat_wizard_global_settings': '{"frameCount":12,"histogramTarget":35}',
      },
      'empty': {'flat_wizard_global_settings': ''},
      'not json': {'flat_wizard_global_settings': 'flats'},
      'not an object': {'flat_wizard_global_settings': '[1]'},
    },
    writes: {
      'frame count 25': (c) async {
        c.read(flatWizardProvider);
        await _settle();
        c.read(flatWizardProvider.notifier).setFrameCount(25);
      },
      'folder': (c) async =>
          c.read(flatWizardProvider.notifier).setSavePath('/data/flats'),
    },
  ),
  _Probe(
    name: 'capture settings',
    keys: const [_captureKey],
    overrides: [activeEquipmentProfileProvider.overrideWithValue(_profile)],
    read: (c) async => _exposure(await _exposureSettings(c)),
    rowSets: const {
      'stored': {_captureKey: '{"exposureTime":12.0,"gain":100,"offset":50}'},
      'empty': {_captureKey: ''},
      'not json': {_captureKey: 'long'},
    },
    writes: {
      'exposure 20': (c) async {
        final current = await _exposureSettings(c);
        c
            .read(manualExposureSettingsUpdaterProvider)
            .update(current.copyWith(exposureTime: 20));
      },
    },
  ),
  _Probe(
    name: 'connect the equipment at start',
    keys: const ['auto_connect_equipment'],
    read: (c) => c.read(autoConnectSettingsProvider.future),
    rowSets: const {
      'on': {'auto_connect_equipment': 'true'},
      'off': {'auto_connect_equipment': 'false'},
      'upper case': {'auto_connect_equipment': 'True'},
      'one': {'auto_connect_equipment': '1'},
      'empty': {'auto_connect_equipment': ''},
    },
  ),
];

/// A notification transport's settings row, read and saved through its config
/// provider, with its secrets in a keyring of the probe's own.
_Probe _transport(
  String name, {
  required String row,
  required Future<NotificationTransportConfig> Function(ProviderContainer c)
  load,
  required String stored,
  required String withPlaintextSecret,
  required Future<void> Function(ProviderContainer c) save,
  List<String> alsoWrites = const [],
}) => _Probe(
  name: name,
  keys: [row, 'notification_secrets_migrated_v2', ...alsoWrites],
  read: (c) async => (await load(c)).toJson(),
  rowSets: {
    'stored': {row: stored, 'notification_secrets_migrated_v2': 'true'},
    'secret in the row': {row: withPlaintextSecret},
    'empty': {row: ''},
    'null text': {row: 'null'},
    'not json': {row: 'everything'},
  },
  writes: {'save': save},
  overrides: [
    secretsStoreProvider.overrideWith(
      (ref) => SecretsStore(InMemorySecureKeyValueStore()),
    ),
  ],
);

Future<Map<String, Object?>> _runProbe(_Probe probe) async {
  Future<T> withStore<T>(
    Map<String, String> rows,
    Future<T> Function(ProviderContainer c, SkotiqDatabase db) body,
  ) async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db), ...probe.overrides],
    );
    try {
      for (final key in probe.keys) {
        await db.settingsDao.deleteSetting(key);
      }
      if (rows.isNotEmpty) await db.settingsDao.setSettings(rows);
      return await body(container, db);
    } finally {
      container.dispose();
      await _settle();
      await db.close();
    }
  }

  final reads = <String, Object?>{};
  for (final entry in {
    'missing': <String, String>{},
    ...probe.rowSets,
  }.entries) {
    reads[entry.key] = await withStore(
      entry.value,
      (c, _) => _capture(() => probe.read(c)),
    );
  }

  final writes = <String, Object?>{};
  if (probe.writes.isNotEmpty) {
    await withStore(const {}, (c, db) async {
      for (final entry in probe.writes.entries) {
        await entry.value(c);
        await _settle();
        final all = await db.settingsDao.getAllSettings();
        writes[entry.key] = {
          for (final key in probe.keys)
            if (all.containsKey(key)) key: all[key],
        };
      }
    });
  }
  return {'reads': reads, 'writes': writes};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final update = Platform.environment['SKOTIQ_STORE_PINS_UPDATE'] == '1';
  final fixture = update
      ? <String, dynamic>{}
      : jsonDecode(File(_fixturePath).readAsStringSync())
            as Map<String, dynamic>;
  final recorded = <String, Object?>{};

  for (final probe in _probes) {
    test(
      '${probe.name} reads and writes the rows the base build did',
      () async {
        final result = jsonDecode(jsonEncode(await _runProbe(probe)));
        if (update) {
          recorded[probe.name] = result;
        } else {
          final base = probe.name == 'notification routing'
              ? _withAddedCategories(_offSinceBaseRows(fixture[probe.name]))
              : fixture[probe.name];
          expect(result, _withChanges(base, _changedOnPurpose[probe.name]));
        }
      },
    );
  }

  group('with nothing stored a feature holds its model\'s own defaults', () {
    test('Science', () {
      expect(
        _science(ScienceSettings.fromRows(const {})),
        _science(const ScienceSettings()),
      );
    });

    test('defect map', () {
      expect(
        _defectMap(DefectMapSettings.fromRows(const {})),
        _defectMap(const DefectMapSettings()),
      );
    });

    test('calibration', () {
      final stored = CalibrationSettings.fromRows(const {});
      const model = CalibrationSettings();
      expect(stored.toRemoteJson(), model.toRemoteJson());
    });

    test('dark library tolerances', () {
      const model = DarkLibraryMatchTolerances.defaults;
      expect(StoreSettings.darkExposureTolerance.fallback, model.exposureSecs);
      expect(
        StoreSettings.darkTemperatureTolerance.fallback,
        model.temperatureC,
      );
    });

    test('Science overlay grid', () {
      const model = ScienceVisualizationPrefs();
      expect(
        StoreSettings.scienceOverlayOpacity.fallback,
        model.overlayOpacity,
      );
      expect(StoreSettings.scienceLiveGridRows.fallback, model.liveGridRows);
      expect(StoreSettings.scienceLiveGridCols.fallback, model.liveGridCols);
      expect(
        StoreSettings.scienceAnalysisGridRows.fallback,
        model.analysisGridRows,
      );
      expect(
        StoreSettings.scienceAnalysisGridCols.fallback,
        model.analysisGridCols,
      );
    });

    test('transient alerts', () {
      final model = TransientAlertSettings.defaultSettings;
      expect(
        StoreSettings.transientAlertMagnitudeThreshold.fallback,
        model.magnitudeThreshold,
      );
      expect(
        StoreSettings.transientAlertNotifyOnNew.fallback,
        model.notifyOnNew,
      );
      expect(
        StoreSettings.transientAlertAutoQueueBright.fallback,
        model.autoQueueBright,
      );
      expect(
        StoreSettings.transientAlertAutoQueueMagnitude.fallback,
        model.autoQueueMagnitude,
      );
    });
  });

  test('a new database starts with the rows it did', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final rows = await db.settingsDao.getAllSettings();
    if (update) {
      recorded['install rows'] = rows;
    } else {
      // Centering tolerance is seeded after the base build. A fresh install
      // has the row at 5 arcseconds. The migration marker and the defaults
      // changed on purpose are the other rows a base install did not have.
      expect(rows['centering_tolerance_arcsec'], '5.0');
      expect(
        {
          for (final entry in rows.entries)
            if (entry.key != 'centering_tolerance_arcsec')
              entry.key: entry.value,
        },
        {
          ...(fixture['install rows'] as Map).cast<String, String>(),
          ..._installRowsChangedOnPurpose,
          ..._installRowsAddedSinceBase,
        }..removeWhere((key, _) => _installRowsDroppedSinceBase.contains(key)),
      );
    }
  });

  if (update) {
    tearDownAll(() {
      File(
        _fixturePath,
      ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(recorded));
    });
  }
}

/// Rows a new database is seeded with differently from the base build: a run
/// held by a mount fault recovers on its own (owner, 2026-11-17), and Blind
/// solve, the blind backup, is on (owner, 2026-12-17).
const Map<String, String> _installRowsChangedOnPurpose = {
  'mount_guard_auto_sync_resume': 'true',
  'blind_solve': 'true',
};

/// What these settings now read where that differs from the base build.
///
/// One correction to rows a build does write: with no `auto_connect_equipment`
/// row the equipment does not connect at start, as before the settings
/// catalog (the base build read the catalog default, on).
///
/// The rest is text no build writes, which a declared setting reads by its
/// kind's rule instead of each feature's own idiom:
///   * a bool is on for `true` in any case (the base read `TRUE` as off where
///     it tested `== 'true'`);
///   * a strictly read switch or number with an empty row reads as its
///     default (the base decision log and dark tolerances refused it), and an
///     unreadable dark tolerance is a FormatException like every other
///     strictly read setting (the base threw ArgumentError);
///   * an empty row of a JSON document or an optional text means nothing is
///     saved (the base kept empty grading rules as an empty string, and
///     failed on an empty notification routing document or transport
///     config).
const Map<String, Object?> _changedOnPurpose = {
  'connect the equipment at start': {
    'reads': {'missing': false},
  },
  'dark library tolerances': {
    'reads': {
      'unreadable': {'error': 'FormatException'},
      'empty': _SameAs('missing'),
    },
  },
  // `dark_library.auto_subtract` is no longer seeded, so a new database has
  // nothing for the calibration settings to carry into
  // `calibration.auto_calibrate`, which reads as its default (schema 76).
  'dark library settings': {
    'reads': {
      'unreadable': {'autoCalibrate': true},
    },
    'writes': {
      'tolerance 3.5': {'calibration.auto_calibrate': _removed},
      'tolerance 4': {'calibration.auto_calibrate': _removed},
    },
  },
  'defect map': {
    'reads': {
      'unreadable': {'saveOriginal': true},
    },
  },
  'decision log': {
    'reads': {'empty': _SameAs('missing')},
  },
  // The Science switch for a second frame grader is gone: a frame's verdict
  // is the run's grader's alone (IC 405, 2026-11-16).
  'science settings': {
    'reads': {
      'missing': {'autoFrameGradingEnabled': _removed},
      'all on': {'autoFrameGradingEnabled': _removed},
      'all off': {'autoFrameGradingEnabled': _removed},
      'upper case': {'autoFrameGradingEnabled': _removed},
      'empty': {
        'frameGradeRulesJson': null,
        'autoFrameGradingEnabled': _removed,
      },
      'unreadable switch': {'autoFrameGradingEnabled': _removed},
      'unreadable number': {'autoFrameGradingEnabled': _removed},
      'identity': {'autoFrameGradingEnabled': _removed},
      'atlas limit': {'autoFrameGradingEnabled': _removed},
      'atlas limit text': {'autoFrameGradingEnabled': _removed},
      'grading by the older switch': {'autoFrameGradingEnabled': _removed},
    },
  },
  'notification routing': {
    'reads': {'empty': _SameAs('missing')},
  },
  'email transport': {
    'reads': {'empty': _SameAs('missing')},
  },
  'webhook transport': {
    'reads': {'empty': _SameAs('missing')},
  },
  'pushover transport': {
    'reads': {'empty': _SameAs('missing')},
  },
  'telegram transport': {
    'reads': {'empty': _SameAs('missing')},
  },
  'discord transport': {
    'reads': {'empty': _SameAs('missing')},
  },
  'mqtt transport': {
    'reads': {'empty': _SameAs('missing')},
  },
  // Panel flats added a light source, a panel exposure and a cover choice.
  'flat settings': {
    'reads': {
      'missing': _flatPanelDefaults,
      'stored': _flatPanelDefaults,
      'some fields': _flatPanelDefaults,
      'empty': _flatPanelDefaults,
      'not json': _flatPanelDefaults,
      'not an object': _flatPanelDefaults,
    },
    'writes': {
      'frame count 25': {
        'flat_wizard_global_settings':
            '{"savePath":null,"histogramTarget":50.0,"tolerancePercent":10.0,'
            '"frameCount":25,"createDateSubfolder":true,'
            '"createFilterSubfolders":true,"lightSource":null,'
            '"panelExposure":1.0,"leaveCoverClosed":false}',
      },
      'folder': {
        'flat_wizard_global_settings':
            '{"savePath":"/data/flats","histogramTarget":50.0,'
            '"tolerancePercent":10.0,"frameCount":25,'
            '"createDateSubfolder":true,"createFilterSubfolders":true,'
            '"lightSource":null,"panelExposure":1.0,"leaveCoverClosed":false}',
      },
    },
  },
  // The read mode is the equipment profile's, so the capture row holds none.
  'capture settings': {
    'writes': {
      'exposure 20': {
        'imaging_capture_settings_profile_1':
            '{"exposureTime":20.0,"gain":100,"offset":50,"binningX":1,'
            '"binningY":1,"filter":null,"frameType":"light"}',
      },
    },
  },
};

/// The panel flat settings a flat settings read holds that the base build's
/// did not, at their defaults.
const Map<String, Object?> _flatPanelDefaults = {
  'lightSource': null,
  'panelExposure': 1.0,
  'leaveCoverClosed': false,
};

/// Rows a new database holds that the base build's did not: the marker of the
/// one-time move of grading to relative checks (2026-11-17).
const Map<String, String> _installRowsAddedSinceBase = {
  'image_grading.relative_defaults_migrated': 'true',
};

/// Rows the base build seeded that a new database no longer has: the dark
/// library's old auto-calibrate switch, carried into
/// `calibration.auto_calibrate` and removed by schema 76, and the Guiding
/// page's old dither and settle rows, dropped by schema 79.
const Set<String> _installRowsDroppedSinceBase = {
  'dark_library.auto_subtract',
  'dither_scale',
  'settle_threshold',
  'settle_timeout',
  'settle_time',
};

/// A value the base build read that no longer exists.
class _Removed {
  const _Removed();
}

const _removed = _Removed();

/// A change to the value the base build read from the rows labeled [label].
class _SameAs {
  const _SameAs(this.label);

  final String label;
}

/// The rows that start switched off since the base build: Target started
/// (9.3.4) and Frame captured.
const _offSinceBase = {'targetStarted', 'frameCaptured'};

Object? _offSinceBaseRows(Object? value) {
  if (value is String && value.startsWith('{"enabled"')) {
    return jsonEncode(_offSinceBaseRows(jsonDecode(value)));
  }
  if (value is Map) {
    return {
      for (final entry in value.entries)
        entry.key: _offSinceBase.contains(entry.key) && entry.value is Map
            ? {...entry.value as Map, 'enabled': false}
            : _offSinceBaseRows(entry.value),
    };
  }
  return value;
}

/// Categories added after the base build: a full routing table now also
/// holds their default rows, in category order. Their keys are new, so no
/// stored row changes meaning.
const _addedCategories = {
  NotificationCategory.mountMoved,
  NotificationCategory.targetCentered,
  NotificationCategory.focusOffsetFailed,
  NotificationCategory.suggestion,
  NotificationCategory.deviceAnsweredLate,
  NotificationCategory.checkpointFailed,
  NotificationCategory.switchChannelFailed,
  NotificationCategory.guiderStarting,
  NotificationCategory.exposureTimedOut,
};

Object? _withAddedCategories(Object? value) {
  if (value is String && value.startsWith('{"enabled"')) {
    return jsonEncode(_withAddedCategories(jsonDecode(value)));
  }
  if (value is Map) {
    final fullTable =
        value.containsKey(NotificationCategory.sequenceStarted.name) &&
        value.containsKey(NotificationCategory.custom.name);
    if (fullTable) {
      final defaults = NotificationRoutingMatrix.defaults();
      return {
        for (final category in NotificationCategory.values)
          if (_addedCategories.contains(category))
            category.name: defaults.ruleFor(category).toJson()
          else if (value.containsKey(category.name))
            category.name: value[category.name],
      };
    }
    return {
      for (final entry in value.entries)
        entry.key: _withAddedCategories(entry.value),
    };
  }
  return value;
}

/// [base] with the entries of [changes] laid over it, map by map. A change
/// that is not a map replaces the base value whole.
Object? _withChanges(Object? base, Object? changes) {
  if (changes is! Map || base is! Map) return changes ?? base;
  return {
    ...base,
    for (final entry in changes.entries)
      entry.key: switch (entry.value) {
        null => null,
        _SameAs(:final label) => base[label],
        final value => _withChanges(base[entry.key], value),
      },
  }..removeWhere((key, value) => changes[key] is _Removed);
}
