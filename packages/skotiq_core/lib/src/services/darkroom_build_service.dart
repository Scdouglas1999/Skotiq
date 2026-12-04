import '../database/rows/frame_type_record.dart';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import '../backend/roles/host_data/calibration_library.dart';
import '../database/database.dart';
import '../database/daos/integrated_masters_dao.dart';
import '../models/imaging/integrated_master.dart';
import '../models/calibration/calibration_library_models.dart';
import 'frame_header.dart';
import 'disk_space_service.dart';
import 'calibration/calibration_frame_groups.dart';
import 'calibration/calibration_selection.dart';
import 'darkroom_autopilot/darkroom_replies.dart' show DarkroomUniformDelivery;
import 'darkroom_autopilot/darkroom_seam.dart'
    show DarkroomCanceledOutcome, nativeErrorPayload;
import 'darkroom_build_plan.dart';
import 'darkroom_registration_preview.dart';
import '../database/rows/frame_gain.dart';
import '../errors/bridge_error_message.dart';
import '../utils/atomic_file.dart';
export 'darkroom_build_plan.dart';
export 'darkroom_registration_preview.dart';

/// The native calls a Darkroom build makes, each its own bridge function.
enum DarkroomNativeOp {
  checkCalibration,
  registrationPreview,
  build,
  deliverUniform,
}

/// One native call: [op] with its JSON request, answering its JSON reply.
typedef DarkroomBuildOperation =
    Future<Map<String, dynamic>> Function(
      DarkroomNativeOp op,
      Map<String, dynamic> request,
    );

/// Free bytes on the volume holding a directory.
typedef DarkroomFreeSpace = Future<int> Function(String directory);

/// Memory the native build may hold registered subs in before it writes
/// them to a working folder beside the master, in MiB.
const int darkroomSpoolMemoryBudgetMb = 1024;

/// Space kept free beyond the working folder, for the masters and the rest
/// of the system.
const int darkroomSpoolHeadroomBytes = 512 << 20;

/// The smallest share of the reference's frame a sub must cover to be
/// built, unless the operator sets another.
const double darkroomMinOverlap = .95;

/// The most elongated stars a sub may have to be built, unless the operator
/// sets another.
const double darkroomMaxEccentricity = .65;

/// Weighting the build asks the native side for. Star signal over noise,
/// squared, is the closest native measure to PixInsight's default PSF Signal
/// Weight.
const String darkroomWeightFormula = 'starSignal';

/// A filter's build error in words. The native side reports a filter with
/// no integrable light as JSON naming each light's reason.
String describeFilterFailure(Object error) {
  final value = nativeErrorPayload(error, 'noSubsIntegrated');
  if (value == null) return error is String ? error : '$error';
  final skipped = (value['skipped'] as List? ?? const []).cast<Map>();
  final reasons = skipped
      .take(3)
      .map((s) => '${p.basename('${s['path']}')}: ${s['reason']}')
      .join('; ');
  return 'None of its ${value['offered']} lights could be integrated'
      '${reasons.isEmpty ? '.' : ' ($reasons).'}';
}

/// A build that ended because the operator stopped it. The completed filters
/// stay in the build folder, so the build can be resumed.
class DarkroomBuildStopped extends StateError {
  DarkroomBuildStopped(super.message);
}

/// Integration time for display: minutes under an hour, else hours.
String describeIntegration(num seconds) => seconds < 3600
    ? '${(seconds / 60).round()} min'
    : '${(seconds / 3600).toStringAsFixed(1)} h';

class DarkroomBuildGroup {
  DarkroomBuildGroup({
    required this.label,
    required this.filter,
    required this.frames,
    required this.calibration,
    required this.warnings,
    this.night,
    this.equipment,
    this.autoFlat = false,
  });
  final String label;
  final String filter;
  final List<DbCapturedImage> frames;
  final Map<String, dynamic> calibration;
  final List<String> warnings;

  /// Evening date of the group's observing night.
  final String? night;

  /// Camera and optics, for display.
  final String? equipment;

  bool autoFlat;

  bool get hasFlat => calibration['flat'] != null;

  Map<String, dynamic> toJson() => {
    'label': label,
    'filter': filter,
    'calibration': calibration,
    'warnings': warnings,
    'autoFlat': autoFlat,
    'lights': [
      for (final f in frames)
        {
          'id': f.id,
          'path': f.filePath,
          'exposureSec': f.exposureDuration,
          if (f.pierSide != null) 'side': f.pierSide,
        },
    ],
  };
}

/// Which filters have a flat in every group, and which have none.
class DarkroomFlatCoverage {
  const DarkroomFlatCoverage({
    required this.withFlats,
    required this.withoutFlats,
    required this.partial,
  });
  final List<String> withFlats;
  final List<String> withoutFlats;

  /// Filters where some groups have a flat and others do not.
  final List<String> partial;

  bool get complete => withoutFlats.isEmpty && partial.isEmpty;

  /// A plain warning, or null when every group has a flat.
  String? get warning {
    if (complete) return null;
    final missing = [
      ...withoutFlats,
      ...partial.map((f) => '$f (some nights)'),
    ];
    const effect =
        'Masters built without flats keep dust shadows and vignetting.';
    if (withFlats.isEmpty) {
      return 'No filter has flats (${missing.join(', ')}). $effect';
    }
    return 'Flats are available for ${withFlats.join(', ')}, but not for '
        '${missing.join(', ')}. $effect';
  }
}

/// One step of a running build, for progress displays.
class DarkroomBuildStep {
  const DarkroomBuildStep({
    required this.stage,
    required this.message,
    this.filter,
    this.filterIndex = 0,
    this.filterCount = 0,
    this.filterLights = 0,
    this.filterResults = const [],
  });

  /// `building`, `exporting` or `done`.
  final String stage;
  final String message;
  final String? filter;
  final int filterIndex;
  final int filterCount;

  /// Lights offered to the filter being built.
  final int filterLights;

  /// Finished filters so far: native results, or `{filter, error}`.
  final List<Map<String, dynamic>> filterResults;
}

/// How an unattended build ended.
class DarkroomUnattendedOutcome {
  const DarkroomUnattendedOutcome({
    required this.directory,
    required this.preview,
    this.report,
    this.plan,
    this.warnings = const [],
  });
  final Directory directory;
  final DarkroomRegistrationPreview preview;
  final DarkroomBuildPlan? plan;

  /// Null when the crop fell below the minimum and the build waits for review.
  final Map<String, dynamic>? report;
  final List<String> warnings;

  bool get built => report != null;
}

class DarkroomBuildService {
  DarkroomBuildService({
    required this.operation,
    required this.library,
    required this.masters,
    FrameHeaderReader readHeader = readFrameHeader,
    this.processingSettings,
    this.findTemporalFlat,
    DarkroomFreeSpace? freeSpace,
  }) : _readHeader = readHeader,
       _freeSpace =
           freeSpace ??
           ((directory) async =>
               (await DiskSpaceService().query(directory)).freeBytes);

  final DarkroomBuildOperation operation;
  final CalibrationLibrary library;
  final IntegratedMastersDao masters;
  final Future<DarkroomProcessingOptions> Function()? processingSettings;
  final Future<String?> Function(String lightPath, {String? filter})?
  findTemporalFlat;
  final FrameHeaderReader _readHeader;
  final DarkroomFreeSpace _freeSpace;
  bool _running = false;
  bool _stop = false;
  String? _runId;

  bool get isRunning => _running;

  /// Group accepted lights by observing night, equipment and acquisition
  /// settings, and match calibration masters from the local library. A filter's
  /// flat is applied to every group of that filter that has no flat of its own.
  Future<List<DarkroomBuildGroup>> prepare(
    List<DbCapturedImage> frames, {
    bool shareFlats = true,
    bool temporalFlats = false,
    Map<String, String> selectedFlats = const {},
  }) async {
    final lights = frames.where((f) => f.isAcceptedLight).toList();
    final headers = <int, FrameHeader>{};
    for (final f in lights) {
      headers[f.id] = await _readHeader(f.filePath);
    }
    String camera(DbCapturedImage f) =>
        headers[f.id]!.instrument ?? 'unknown camera';
    String optics(DbCapturedImage f) =>
        headers[f.id]!.string('TELESCOP') ?? 'unknown optics';
    final cameras = lights.map(camera).toSet().length;
    final setups = <String, List<DbCapturedImage>>{};
    for (final f in lights) {
      final h = headers[f.id]!;
      final key = [
        observingNight(f.capturedAt),
        camera(f),
        optics(f),
        '${h.string('NAXIS1')}x${h.string('NAXIS2')}',
        darkroomFilterOf(f),
        f.exposureDuration,
        f.gain,
        f.offset,
        '${f.binX}x${f.binY}',
      ].join(' / ');
      setups.putIfAbsent(key, () => []).add(f);
    }
    final result = <DarkroomBuildGroup>[];
    final keys = setups.keys.toList()..sort();
    for (final key in keys) {
      // Groups of one setup in the order they were shot.
      final clusters = temperatureClusters(setups[key]!)
        ..sort((a, b) => a.first.capturedAt.compareTo(b.first.capturedAt));
      for (final cluster in clusters) {
        final f = cluster.first;
        final temps = [
          for (final c in cluster)
            if (c.sensorTemp != null) c.sensorTemp!,
        ]..sort();
        final temperature = temps.isEmpty ? null : temps[temps.length ~/ 2];
        final night = observingNight(f.capturedAt);
        final label = [
          'Night of $night',
          darkroomFilterOf(f),
          '${_seconds(f.exposureDuration)} s',
          if (f.gainText != null) f.gainText!,
          if (f.offset != null) 'offset ${f.offset}',
          if (f.binX != 1 || f.binY != 1) 'bin ${f.binX}x${f.binY}',
          if (temperature != null) formatCelsius(temperature, decimals: 0),
          if (cameras > 1) camera(f),
        ].join(' · ');
        final matches = await library.match(
          LightFrameContext(
            cameraId: headers[f.id]!.instrument,
            readoutMode: headers[f.id]!.readMode,
            gain: f.comparableGain,
            gainIsUnknownIso: f.hasUnknownIso,
            offset: f.offset,
            exposureSeconds: f.exposureDuration,
            temperature: temperature,
            filter: f.filter,
            binX: f.binX,
            binY: f.binY,
          ),
          includeRemote: false,
        );
        final pinnedFlat =
            selectedFlats[flatSetupKey(
              f.filter,
              f.gain,
              f.offset,
              f.binX,
              f.binY,
            )];
        final temporalReference = pinnedFlat == null && temporalFlats
            ? await findTemporalFlat?.call(f.filePath, filter: f.filter)
            : null;
        final flat =
            pinnedFlat ?? temporalReference ?? matches.flat?.record.filePath;
        final darkAndBias = lightDarkAndBias(
          dark: matches.dark?.record,
          biasPath: matches.bias?.record.filePath,
          exposureSeconds: f.exposureDuration,
        );
        result.add(
          DarkroomBuildGroup(
            label: label,
            filter: darkroomFilterOf(f),
            night: night,
            equipment: '${camera(f)} · ${optics(f)}',
            frames: cluster,
            autoFlat: pinnedFlat == null,
            calibration: {
              if (darkAndBias.darkPath != null) 'dark': darkAndBias.darkPath,
              if (darkAndBias.scaleDark) 'scaleDark': true,
              if (darkAndBias.darkPath != null &&
                  matches.darkTemperatureToleranceC != null)
                'darkTemperatureToleranceC': matches.darkTemperatureToleranceC,
              if (flat != null) 'flat': flat,
              if (darkAndBias.biasPath != null) 'bias': darkAndBias.biasPath,
              'cosmeticCorrection': true,
            },
            warnings: [
              ...matches.allWarnings,
              if (darkAndBias.warning != null) darkAndBias.warning!,
            ],
          ),
        );
      }
    }
    if (shareFlats) shareFlatsWithinFilters(result);
    return result;
  }

  static String _seconds(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  /// Groups of a filter without a flat take the flat most of that filter's
  /// frames use.
  static void shareFlatsWithinFilters(List<DarkroomBuildGroup> groups) {
    for (final filter in groups.map((g) => g.filter).toSet()) {
      final same = groups.where((g) => g.filter == filter).toList();
      final votes = <String, int>{};
      for (final g in same.where((g) => g.hasFlat)) {
        final path = g.calibration['flat'] as String;
        votes[path] = (votes[path] ?? 0) + g.frames.length;
      }
      if (votes.isEmpty) continue;
      final flat = votes.entries
          .reduce((a, b) => b.value > a.value ? b : a)
          .key;
      for (final g in same.where((g) => !g.hasFlat)) {
        g.calibration['flat'] = flat;
        g.warnings.add(
          'Uses the $filter flat from another night (${p.basename(flat)}). '
          'Check that the camera was not rotated and dust did not move.',
        );
      }
    }
  }

  /// Apply one calibration master to every group of [filter].
  static void applyToFilter(
    List<DarkroomBuildGroup> groups,
    String filter,
    String kind,
    String? path,
  ) {
    for (final g in groups.where((g) => g.filter == filter)) {
      // A dark the operator chose was not picked by the library's rule.
      if (kind == 'dark' || kind == 'bias') {
        g.calibration.remove('darkTemperatureToleranceC');
      }
      if (kind == 'flat') g.autoFlat = false;
      if (path == null) {
        g.calibration.remove(kind);
      } else {
        g.calibration[kind] = path;
        g.calibration.remove('scaleDark');
        if (kind == 'dark') g.calibration.remove('bias');
        if (kind == 'bias') g.calibration.remove('dark');
      }
    }
  }

  static DarkroomFlatCoverage flatCoverage(List<DarkroomBuildGroup> groups) {
    final withFlats = <String>[];
    final without = <String>[];
    final partial = <String>[];
    final filters = groups.map((g) => g.filter).toSet().toList()..sort();
    for (final filter in filters) {
      final same = groups.where((g) => g.filter == filter);
      if (same.every((g) => g.hasFlat)) {
        withFlats.add(filter);
      } else if (same.any((g) => g.hasFlat)) {
        partial.add(filter);
      } else {
        without.add(filter);
      }
    }
    return DarkroomFlatCoverage(
      withFlats: withFlats,
      withoutFlats: without,
      partial: partial,
    );
  }

  /// The best alignment reference: a luminance light if there is one, else
  /// the highest quality score.
  static String chooseReference(List<DarkroomBuildGroup> groups) {
    final candidates = groups.expand((g) => g.frames).toList()
      ..sort((a, b) {
        final lA = (a.filter ?? '').trim().toLowerCase() == 'l';
        final lB = (b.filter ?? '').trim().toLowerCase() == 'l';
        if (lA != lB) return lA ? -1 : 1;
        return (b.qualityScore ?? 0).compareTo(a.qualityScore ?? 0);
      });
    if (candidates.isEmpty) {
      throw StateError('No accepted light frames remain.');
    }
    return candidates.first.filePath;
  }

  Future<void> checkCalibration(List<DarkroomBuildGroup> groups) async {
    for (final g in groups) {
      try {
        await operation(DarkroomNativeOp.checkCalibration, {
          'path': g.frames.first.filePath,
          'calibration': g.calibration,
        });
      } catch (e) {
        throw StateError('${g.label}: $e');
      }
    }
  }

  DarkroomBuildPlan plan({
    required String target,
    required List<DarkroomBuildGroup> groups,
    required String referencePath,
    DarkroomProcessingOptions processing = const DarkroomProcessingOptions(),
    double minOverlap = darkroomMinOverlap,
    double maxEccentricity = darkroomMaxEccentricity,
    double minRetainedArea = defaultMinRetainedArea,
    List<Map<String, dynamic>> excluded = const [],
  }) {
    final all = groups.expand((g) => g.frames).toList();
    if (all.isEmpty || !all.any((f) => f.filePath == referencePath)) {
      throw ArgumentError('Choose an included reference frame.');
    }
    if (minOverlap < .5 ||
        minOverlap > 1 ||
        maxEccentricity <= 0 ||
        maxEccentricity > 1) {
      throw ArgumentError('Invalid framing or star shape limit.');
    }
    return DarkroomBuildPlan.fromJson({
      'version': 1,
      'processing': processing.toJson(),
      'target': target,
      'excluded': excluded,
      'groups': [for (final g in groups) g.toJson()],
      'referencePath': referencePath,
      'minOverlap': minOverlap,
      'maxEccentricity': maxEccentricity,
      'minRetainedArea': minRetainedArea,
      'noFlatFilters': flatCoverage(groups).withoutFlats,
    });
  }

  /// The request of one native master: [groups] calibrated, registered onto
  /// [gridReference], normalized to [normalizationReference] and integrated
  /// by PixInsight's defaults (rejection chosen by the number of subs,
  /// weights from star signal over noise), with [processing]'s normalization
  /// and drizzle.
  static Map<String, dynamic> masterBuildRequest({
    required String runId,
    required String target,
    required String? filter,
    required Map<String, dynamic> gridReference,
    required Map<String, dynamic> normalizationReference,
    required List<Map<String, dynamic>> groups,
    required double minOverlap,
    required double maxEccentricity,
    required DarkroomProcessingOptions processing,
    required String masterFitsPath,
    String? previewPngPath,
    String? coverageFitsPath,
  }) => {
    'runId': runId,
    'target': target,
    'filter': filter,
    'gridReference': gridReference,
    'normalizationReference': normalizationReference,
    'groups': groups,
    'minOverlap': minOverlap,
    'maxEccentricity': maxEccentricity,
    'validateFlats': true,
    'settings': {
      'align': _align(),
      'weighting': {'enabled': true, 'formula': darkroomWeightFormula},
      'normalization': processing.nativeNormalization,
    },
    'rejection': 'auto',
    if (processing.temporalFlats) 'temporalFlats': true,
    if (processing.nativeDrizzle != null) 'drizzle': processing.nativeDrizzle,
    'memoryBudgetMb': darkroomSpoolMemoryBudgetMb,
    'masterFitsPath': masterFitsPath,
    if (previewPngPath != null) 'previewPngPath': previewPngPath,
    if (coverageFitsPath != null) 'coverageFitsPath': coverageFitsPath,
  };

  static Map<String, dynamic> _align() => {
    'model': 'affine',
    'resampler': 'lanczos3',
  };

  /// Register every light of [buildPlan] from its stars and report where each
  /// lands and the common crop. With [previous], lights it covers are not
  /// registered again, so excluding frames re-evaluates at once.
  Future<DarkroomRegistrationPreview> previewRegistration(
    DarkroomBuildPlan buildPlan, {
    DarkroomRegistrationPreview? previous,
  }) async {
    final known = {
      for (final f in previous?.frames ?? const <DarkroomFramePreview>[])
        f.path: f.raw,
    };
    final allKnown = buildPlan.lights.every((l) => known.containsKey(l.path));
    _runId = 'darkroom-framing-${DateTime.now().microsecondsSinceEpoch}';
    try {
      final result = await operation(DarkroomNativeOp.registrationPreview, {
        'runId': _runId,
        'gridReference': {'path': buildPlan.referencePath},
        if (allKnown && previous != null)
          'gridSize': [previous.width, previous.height],
        'groups': [
          for (final g in buildPlan.groups)
            {
              'label': g.label,
              'lights': [
                for (final l in g.lights)
                  {
                    'path': l.path,
                    if (l.side != null) 'side': l.side,
                    if (known[l.path] != null) 'known': known[l.path],
                  },
              ],
            },
        ],
        'settings': {'align': _align()},
        'minOverlap': buildPlan.minOverlap,
        'minRetainedArea': buildPlan.minRetainedArea,
      });
      return DarkroomRegistrationPreview.fromJson(result);
    } catch (e) {
      if (DarkroomCanceledOutcome.tryDecode(e) != null) {
        throw DarkroomBuildStopped('Stopped during the framing check.');
      }
      rethrow;
    } finally {
      _runId = null;
    }
  }

  Future<void> stop() async {
    _stop = true;
    if (_runId != null) {
      await bridgeJsonReply(
        () => bridge.apiPostSessionCancel(
          argsJson: jsonEncode({'runId': _runId, 'op': 'cancel'}),
        ),
      );
    }
  }

  static String _filterKey(String filter) {
    var hash = 0x811c9dc5;
    for (final unit in utf8.encode(filter)) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    final safe = filter.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return '$safe-${hash.toRadixString(16)}';
  }

  /// Whether a fresh framing check may update this target's build. Changes
  /// to the reference, limits or calibration invalidate the filters they affect.
  static bool _sameBuild(Map saved, Map next) {
    const free = {
      'groups',
      'excluded',
      'minRetainedArea',
      'noFlatFilters',
      'referencePath',
      'minOverlap',
      'maxEccentricity',
      'processing',
    };
    for (final key in {...saved.keys, ...next.keys}) {
      if (free.contains(key)) continue;
      if (jsonEncode(saved[key]) != jsonEncode(next[key])) return false;
    }
    return true;
  }

  /// Everything a filter's master depends on, per filter, as one string: its
  /// groups' lights and calibration and those files' sizes and times. Two
  /// plans build the same master for a filter exactly when these match.
  static Map<String, String> _filterInputs(DarkroomBuildPlan plan, Map inputs) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final group in plan.groups) {
      final lights = [for (final l in group.lights) l.path]..sort();
      final files = [
        ...lights,
        for (final kind in darkroomCalibrationKinds)
          if (group.master(kind) case final String path) path,
      ];
      groups.putIfAbsent(group.filter, () => []).add({
        'label': group.label,
        'calibration': group.calibration,
        if (group.toJson()['temporalFlats'] == false) 'temporalFlats': false,
        'lights': lights,
        'files': {for (final f in files) f: inputs[f]},
      });
    }
    final referenceGroup = plan.referenceGroup;
    return {
      for (final entry in groups.entries)
        entry.key: jsonEncode({
          'referencePath': plan.referencePath,
          'referenceInput': inputs[plan.referencePath],
          'referenceCalibration': referenceGroup.calibration,
          'referenceCalibrationInputs': {
            for (final kind in darkroomCalibrationKinds)
              if (referenceGroup.master(kind) case final String path)
                kind: inputs[path],
          },
          'minOverlap': plan.minOverlap,
          'maxEccentricity': plan.maxEccentricity,
          'processing': plan.processing.toJson(),
          'groups': entry.value
            ..sort(
              (a, b) => (a['label'] as String).compareTo(b['label'] as String),
            ),
        }),
    };
  }

  // Resolve automatic flats when the build runs so turning on Temporal Flats
  // after framing also uses the nearest matching reference. A manual choice
  // (including no flat) stays in the plan. The resolved file participates in
  // the same on-disk input signatures as every other calibration master.
  Future<DarkroomBuildPlan> _temporalReferences(DarkroomBuildPlan plan) async {
    final find = findTemporalFlat;
    if (!plan.processing.temporalFlats || find == null) return plan;
    final groups = <Map<String, dynamic>>[];
    for (final group in plan.groups) {
      final calibration = group.calibration;
      final old = group.toJson()..remove('temporalFlats');
      var adapt = true;
      if (group.autoFlat != false && group.lights.isNotEmpty) {
        final flat = await find(group.lights.first.path, filter: group.filter);
        if (group.autoFlat == true && flat != null) {
          calibration['flat'] = flat;
        } else {
          // A pre-option plan does not distinguish a pin from an automatic
          // choice. Keep its flat and learn only if the library confirms it.
          adapt = flat != null && flat == calibration['flat'];
        }
      }
      groups.add({
        ...old,
        'calibration': calibration,
        if (!adapt) 'temporalFlats': false,
      });
    }
    return DarkroomBuildPlan.fromJson({
      ...plan.toJson(),
      'groups': groups,
      'noFlatFilters': [
        for (final filter in plan.filters)
          if (groups
              .where((g) => g['filter'] == filter)
              .every((g) => (g['calibration'] as Map)['flat'] == null))
            filter,
      ],
    });
  }

  /// Build every filter of [buildPlan] into [directory] and export the common
  /// crop.
  ///
  /// A fresh build needs an [accepted] pre-pass whose crop meets the plan's
  /// minimum. A folder that already holds this plan resumes: completed filters
  /// are reused and an interrupted filter starts over without adding any
  /// exposure twice. A plan for the same target and reference whose lights,
  /// calibration or input files differ (frames left out, a new night folded
  /// in) replaces the saved one after a framing check: filters whose inputs
  /// changed are built again from all their lights, the others are kept. If the
  /// reference or registration limits change, every filter is rebuilt. A
  /// filter that fails is reported and the others continue.
  Future<Map<String, dynamic>> run(
    DarkroomBuildPlan buildPlan,
    Directory directory, {
    DarkroomRegistrationPreview? accepted,
    void Function(DarkroomBuildStep)? onStep,
  }) async {
    if (_running) {
      throw StateError('A master build is already running.');
    }
    _running = true;
    _stop = false;
    try {
      buildPlan = await _temporalReferences(buildPlan);
      final plan = buildPlan.toJson();
      await directory.create(recursive: true);
      final inputs = await _inputs(buildPlan);
      final journal = File(p.join(directory.path, 'plan.json'));
      if (await journal.exists()) {
        final saved = jsonDecode(await journal.readAsString()) as Map;
        final savedPlan = DarkroomBuildPlan.fromJson(
          Map<String, dynamic>.from(saved['plan'] as Map),
        );
        final savedInputs = saved['inputs'] as Map;
        final before = _filterInputs(savedPlan, savedInputs);
        final after = _filterInputs(buildPlan, inputs);
        final unchanged =
            jsonEncode(savedPlan.toJson()) == jsonEncode(plan) &&
            jsonEncode(before) == jsonEncode(after);
        if (!unchanged) {
          if (!_sameBuild(savedPlan.toJson(), plan)) {
            throw StateError(
              'The saved plan or its input files changed. Start a new build to avoid mixing different data.',
            );
          }
          if (accepted == null || !accepted.meetsMinimum) {
            throw StateError(
              'The saved plan or its input files changed. Check framing again '
              'to rebuild the filters they touch.',
            );
          }
          for (final filter in {...before.keys, ...after.keys}) {
            if (before[filter] != after[filter]) {
              await _deleteIfPresent(
                File(
                  p.join(directory.path, 'filter-${_filterKey(filter)}.json'),
                ),
              );
            }
          }
          await _deleteIfPresent(File(p.join(directory.path, 'delivery.json')));
          await _write(journal, {
            'plan': plan,
            'inputs': inputs,
            'framing': _framingRecord(accepted),
          });
        }
      } else {
        if (accepted == null) {
          throw StateError('Check framing before building.');
        }
        if (!accepted.meetsMinimum) {
          throw StateError(accepted.describeLimit());
        }
        await _write(journal, {
          'plan': plan,
          'inputs': inputs,
          'framing': _framingRecord(accepted),
        });
      }
      final groups = buildPlan.groups;
      final filters = buildPlan.filters;
      final referencePath = buildPlan.referencePath;
      final referenceGroup = buildPlan.referenceGroup;
      await checkWorkingSpace(
        directory,
        referencePath: referencePath,
        processing: buildPlan.processing,
        lightsPerFilter: {
          for (final filter in filters)
            if (!await File(
              p.join(directory.path, 'filter-${_filterKey(filter)}.json'),
            ).exists())
              filter: groups
                  .where((g) => g.filter == filter)
                  .fold<int>(0, (n, g) => n + g.lights.length),
        },
      );
      final results = <Map<String, dynamic>>[];
      final failures = <Map<String, dynamic>>[];
      List<Map<String, dynamic>> finished() => [...results, ...failures];
      for (var i = 0; i < filters.length; i++) {
        if (_stop) {
          throw DarkroomBuildStopped(
            'Stopped. Resume this folder to keep completed filters.',
          );
        }
        final filter = filters[i];
        final key = _filterKey(filter);
        final selected = groups.where((g) => g.filter == filter).toList();
        final lights = selected.fold<int>(0, (n, g) => n + g.lights.length);
        final receipt = File(p.join(directory.path, 'filter-$key.json'));
        if (await receipt.exists()) {
          final result = Map<String, dynamic>.from(
            jsonDecode(await receipt.readAsString()) as Map,
          );
          if (!await File(result['masterPath'] as String).exists() ||
              !await File(result['coveragePath'] as String).exists()) {
            throw StateError(
              'Completed $filter files are missing. Restore them or start a new build.',
            );
          }
          if (result['filter'] != filter) {
            throw StateError('Saved filter receipt does not match this plan.');
          }
          results.add(result);
          continue;
        }
        onStep?.call(
          DarkroomBuildStep(
            stage: 'building',
            message: 'Building $filter (${i + 1} of ${filters.length})',
            filter: filter,
            filterIndex: i,
            filterCount: filters.length,
            filterLights: lights,
            filterResults: finished(),
          ),
        );
        _runId = 'darkroom-${DateTime.now().microsecondsSinceEpoch}';
        try {
          final result = await operation(
            DarkroomNativeOp.build,
            masterBuildRequest(
              runId: _runId!,
              target: buildPlan.target,
              filter: filter,
              gridReference: {
                'path': referencePath,
                'calibration': referenceGroup.calibration,
              },
              normalizationReference: {
                'path': selected.first.lights.first.path,
                'calibration': selected.first.calibration,
              },
              groups: [
                for (final g in selected) g.toJson()..remove('autoFlat'),
              ],
              minOverlap: buildPlan.minOverlap,
              maxEccentricity: buildPlan.maxEccentricity,
              processing: buildPlan.processing,
              masterFitsPath: p.join(directory.path, 'full-$key.fits'),
              previewPngPath: p.join(directory.path, 'full-$key.png'),
              coverageFitsPath: p.join(directory.path, 'coverage-$key.fits'),
            ),
          );
          await _write(receipt, result);
          results.add(result);
        } catch (e) {
          if (_stop || DarkroomCanceledOutcome.tryDecode(e) != null) {
            throw DarkroomBuildStopped(
              'Stopped. Resume this folder to keep completed filters.',
            );
          }
          failures.add({'filter': filter, 'error': describeFilterFailure(e)});
        } finally {
          _runId = null;
        }
      }
      if (_stop) {
        throw DarkroomBuildStopped(
          'Stopped before export. Resume to export completed filters.',
        );
      }
      if (results.isEmpty) {
        throw StateError(
          'No filter could be built. ${failures.map((f) => '${f['filter']}: ${f['error']}').join(' ')}',
        );
      }
      onStep?.call(
        DarkroomBuildStep(
          stage: 'exporting',
          message: 'Cropping all filters to full shared coverage',
          filterIndex: filters.length,
          filterCount: filters.length,
          filterResults: finished(),
        ),
      );
      final built = [for (final r in results) r['filter'] as String];
      final deliveryReceipt = File(p.join(directory.path, 'delivery.json'));
      Map<String, dynamic>? delivery;
      if (await deliveryReceipt.exists()) {
        delivery = Map<String, dynamic>.from(
          jsonDecode(await deliveryReceipt.readAsString()) as Map,
        );
        final saved = DarkroomUniformDelivery(delivery);
        if (jsonEncode(saved.filters) != jsonEncode(built) ||
            (saved.composites != null &&
                saved.compositeFilters('rgb') == null)) {
          delivery = null;
        }
      }
      final newExport = delivery == null;
      if (delivery == null) {
        try {
          // Each attempt has its own folder, so a partial export is never overwritten.
          delivery = await operation(DarkroomNativeOp.deliverUniform, {
            'outputDir': p.join(
              directory.path,
              'masters-${DateTime.now().microsecondsSinceEpoch}',
            ),
            'minRetainedArea': buildPlan.minRetainedArea,
            'masters': [
              for (final r in results)
                {
                  'path': r['masterPath'],
                  'coveragePath': r['coveragePath'],
                  'filter': _filterKey(r['filter'] as String),
                },
            ],
          });
        } catch (e) {
          throw StateError(
            '$e${accepted == null ? '' : ' ${accepted.describeLimit()}'}',
          );
        }
        final files = delivery['masters'] as List;
        for (var i = 0; i < files.length; i++) {
          files[i]['filter'] = built[i];
        }
        await _write(deliveryReceipt, delivery);
      }
      await _registerMasters(directory, buildPlan, results, delivery);
      final pruneFailures = newExport
          ? await _pruneExports(directory)
          : const <String>[];
      final report = {
        'plan': plan,
        'results': results,
        'failures': failures,
        'delivery': delivery,
        if (pruneFailures.isNotEmpty) 'pruneFailures': pruneFailures,
      };
      await _write(File(p.join(directory.path, 'report.json')), report);
      await _writeAudit(directory, buildPlan, results);
      onStep?.call(
        DarkroomBuildStep(
          stage: 'done',
          message: 'Masters ready',
          filterIndex: filters.length,
          filterCount: filters.length,
          filterResults: finished(),
        ),
      );
      return report;
    } finally {
      _running = false;
      _runId = null;
    }
  }

  static Map<String, dynamic> _framingRecord(DarkroomRegistrationPreview p) => {
    'retainedArea': p.retainedArea,
    'crop': p.crop,
    'acceptedAt': DateTime.now().toUtc().toIso8601String(),
  };

  static Future<void> _deleteIfPresent(File file) async {
    if (await file.exists()) await file.delete();
  }

  static Future<Map<String, dynamic>> _inputs(DarkroomBuildPlan plan) async {
    final inputPaths = <String>{};
    for (final group in plan.groups) {
      for (final light in group.lights) {
        inputPaths.add(light.path);
      }
      for (final kind in darkroomCalibrationKinds) {
        if (group.master(kind) case final String path) inputPaths.add(path);
      }
    }
    final inputs = <String, dynamic>{};
    for (final path in inputPaths.toList()..sort()) {
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file) {
        throw StateError('Input file is missing: $path');
      }
      inputs[path] = {
        'bytes': stat.size,
        'modified': stat.modified.toUtc().toIso8601String(),
      };
    }
    return inputs;
  }

  /// How many export folders a build folder keeps: the current one and the
  /// one before it, as a backup.
  static const int keptExports = 2;

  static final RegExp _exportName = RegExp(r'^masters-(\d+)$');

  /// The export folders in [directory], newest first.
  static Future<List<Directory>> _exports(Directory directory) async {
    final found = <(int, Directory)>[];
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final match = _exportName.firstMatch(p.basename(entry.path));
      if (match == null) continue;
      found.add((int.parse(match.group(1)!), entry));
    }
    found.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final (_, dir) in found) dir];
  }

  /// Whether [path] lies in one of [directory]'s export folders.
  static bool _inExport(Directory directory, String? path) {
    if (path == null || !p.isWithin(directory.path, path)) return false;
    final first = p.split(p.relative(path, from: directory.path)).first;
    return _exportName.hasMatch(first);
  }

  /// Delete all but the newest [keptExports] export folders of [directory],
  /// and the library rows that point into them. Returns the folders that
  /// could not be deleted, with the reason.
  Future<List<String>> _pruneExports(Directory directory) async {
    final failures = <String>[];
    final stale = (await _exports(directory)).skip(keptExports).toList();
    if (stale.isEmpty) return failures;
    for (final row in await masters.getAll()) {
      final path = row.masterFitsPath;
      if (path != null && stale.any((d) => p.isWithin(d.path, path))) {
        await masters.deleteMaster(row.id);
      }
    }
    for (final dir in stale) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException catch (e) {
        failures.add('${dir.path}: ${e.message}');
      }
    }
    return failures;
  }

  /// Replace the library rows for [filter] that an earlier export of
  /// [directory] registered with [currentId] at [current]; their recipes
  /// move to the new master.
  Future<void> _replaceEarlier(
    Directory directory,
    List<IntegratedMaster> library,
    String filter,
    int currentId,
    String current,
  ) async {
    for (final row in library) {
      if (row.filter == filter &&
          row.masterFitsPath != current &&
          _inExport(directory, row.masterFitsPath)) {
        await masters.replaceMaster(
          oldId: row.id,
          oldPath: row.masterFitsPath,
          newId: currentId,
          newPath: current,
        );
      }
    }
  }

  Future<void> _registerMasters(
    Directory directory,
    DarkroomBuildPlan plan,
    List<Map<String, dynamic>> results,
    Map<String, dynamic> delivery,
  ) async {
    final library = await masters.getAll();
    final inputsByPath = <String, int>{
      for (final light in plan.lights) light.path: light.id,
    };
    final delivered = DarkroomUniformDelivery(delivery);
    for (var i = 0; i < results.length; i++) {
      final file = delivered.master(i);
      final filter = results[i]['filter'] as String;
      if (!await File(file.path).exists()) {
        throw StateError(
          'Exported $filter master is missing. Restore it before resuming.',
        );
      }
      final existing = library
          .where((m) => m.masterFitsPath == file.path)
          .firstOrNull;
      if (existing != null) continue;
      final masterId = await masters.insertMaster(
        name: '${plan.target} $filter',
        masterFitsPath: file.path,
        previewPngPath: file.previewPath,
        filter: filter,
        channels: file.channels,
        status: IntegratedMasterStatus.finalized,
        accumulationMode: AccumulationMode.runningWeightedMean,
        width: delivered.width,
        height: delivered.height,
        frameCount: results[i]['frameCount'] as int,
        totalIntegrationSeconds: (results[i]['totalIntegrationSec'] as num)
            .toDouble(),
        settingsJson: jsonEncode(plan.toJson()),
        statsJson: jsonEncode(results[i]),
      );
      await _replaceEarlier(directory, library, filter, masterId, file.path);
      for (final frame in results[i]['folded'] as List) {
        final id = inputsByPath[frame['path']];
        if (id == null) continue;
        await masters.recordFoldedFrame(
          masterId: masterId,
          imageId: id,
          weight: (frame['weight'] as num?)?.toDouble(),
          alignmentResidualPx: (frame['rmsPx'] as num?)?.toDouble(),
        );
      }
      for (final frame in results[i]['skipped'] as List) {
        final id = inputsByPath[frame['path']];
        if (id == null) continue;
        await masters.recordFoldedFrame(
          masterId: masterId,
          imageId: id,
          accepted: false,
          rejectionReason: frame['reason'] as String,
        );
      }
    }
    await _registerComposites(directory, plan, results, delivery, library);
  }

  /// Register the RGB and LRGB composites the export wrote as color masters,
  /// so they open in the Darkroom like the per-filter masters they combine.
  ///
  /// A composite's frame count and integration are those of the masters the
  /// export names as combined into it. Registered once per file, so a resumed
  /// build adds nothing.
  Future<void> _registerComposites(
    Directory directory,
    DarkroomBuildPlan plan,
    List<Map<String, dynamic>> results,
    Map<String, dynamic> delivery,
    List<IntegratedMaster> library,
  ) async {
    final delivered = DarkroomUniformDelivery(delivery);
    final composites = delivered.composites;
    if (composites == null) return;
    for (final kind in const ['RGB', 'LRGB']) {
      final key = kind.toLowerCase();
      final path = composites['${key}Path'];
      if (path is! String) continue;
      if (!await File(path).exists()) {
        throw StateError(
          'Exported $kind composite is missing. Restore it before resuming.',
        );
      }
      if (library.any((m) => m.masterFitsPath == path)) continue;
      final combined = delivered.compositeFilters(key)!.toSet();
      final used = [
        for (final r in results)
          if (combined.contains(_filterKey(r['filter'] as String))) r,
      ];
      final preview = composites['${key}PreviewPath'];
      final compositeId = await masters.insertMaster(
        name: '${plan.target} $kind',
        masterFitsPath: path,
        previewPngPath: preview is String ? preview : null,
        filter: kind,
        channels: 3,
        status: IntegratedMasterStatus.finalized,
        accumulationMode: AccumulationMode.runningWeightedMean,
        width: delivered.width,
        height: delivered.height,
        frameCount: used.fold<int>(0, (n, r) => n + (r['frameCount'] as int)),
        totalIntegrationSeconds: used.fold<double>(
          0,
          (n, r) => n + (r['totalIntegrationSec'] as num).toDouble(),
        ),
        settingsJson: jsonEncode(plan.toJson()),
        statsJson: jsonEncode({
          'composite': kind,
          'filters': [for (final r in used) r['filter']],
          if (composites['${key}XisfPath'] != null)
            'xisfPath': composites['${key}XisfPath'],
        }),
      );
      await _replaceEarlier(directory, library, kind, compositeId, path);
    }
  }

  static Future<void> _writeAudit(
    Directory directory,
    DarkroomBuildPlan plan,
    List<Map<String, dynamic>> results,
  ) async {
    final audit = StringBuffer('Filter,Path,Included,Reason\n');
    String cell(Object? value) => '"${value.toString().replaceAll('"', '""')}"';
    for (final f in plan.excluded) {
      audit.writeln(
        '${cell(f.filter)},${cell(f.path)},false,${cell(f.reason)}',
      );
    }
    for (final r in results) {
      for (final f in r['folded'] as List) {
        audit.writeln('${cell(r['filter'])},${cell(f['path'])},true,');
      }
      for (final f in r['skipped'] as List) {
        audit.writeln(
          '${cell(r['filter'])},${cell(f['path'])},false,${cell(f['reason'])}',
        );
      }
    }
    await File(
      p.join(directory.path, 'frame-audit.csv'),
    ).writeAsString(audit.toString());
  }

  /// Preflight an unattended build without registering or integrating lights.
  Future<void> requireCompleteCalibration(
    List<DbCapturedImage> frames, {
    Map<String, String> selectedFlats = const {},
  }) async {
    await _requireCalibration(
      await prepare(
        frames,
        shareFlats: false,
        selectedFlats: selectedFlats,
        temporalFlats:
            (await processingSettings?.call())?.temporalFlats ?? false,
      ),
    );
  }

  Future<void> _requireCalibration(List<DarkroomBuildGroup> groups) async {
    for (final group in groups) {
      final missing = [
        if (!group.hasFlat) 'master flat',
        if (group.calibration['dark'] == null) 'master dark',
        if (group.calibration['scaleDark'] == true)
          'dark at the light exposure (automatic dark scaling is disabled)',
      ];
      if (missing.isNotEmpty) {
        throw StateError(
          '${group.label}: needs ${missing.join(' and ')}. '
          'Add matching calibration in Darkroom, then retry the night-end build.',
        );
      }
    }
    await checkCalibration(groups);
  }

  /// Build every filter from all nights, retaining a uniform common field.
  /// Missing or invalid calibration stops the build unless the operator
  /// explicitly permits incomplete calibration. Selected flats stay pinned.
  Future<DarkroomUnattendedOutcome> buildUnattended({
    required String target,
    required List<DbCapturedImage> frames,
    required Directory directory,
    double minRetainedArea = defaultMinRetainedArea,
    void Function(DarkroomBuildStep)? onStep,
    void Function(DarkroomRegistrationPreview, DarkroomBuildPlan)? onPreview,
    bool requireCalibration = true,
    Map<String, String> selectedFlats = const {},
  }) async {
    final processing =
        await processingSettings?.call() ?? const DarkroomProcessingOptions();
    final groups = await prepare(
      frames,
      shareFlats: !requireCalibration,
      temporalFlats: processing.temporalFlats,
      selectedFlats: selectedFlats,
    );
    if (groups.isEmpty) {
      throw StateError('$target has no accepted light frames.');
    }
    final warnings = <String>[];
    if (requireCalibration) await _requireCalibration(groups);
    // Omitting invalid masters is allowed only by explicit provisional-build policy.
    for (final g in requireCalibration ? <DarkroomBuildGroup>[] : [...groups]) {
      Object? failure;
      var usable = false;
      for (final kind in [null, 'flat', 'dark', 'bias']) {
        if (kind != null) {
          if (g.calibration.remove(kind) == null) continue;
          if (kind == 'flat') g.autoFlat = false;
          warnings.add('${g.label}: left out the $kind master. $failure');
        }
        try {
          await checkCalibration([g]);
          usable = true;
          break;
        } catch (e) {
          failure = e;
        }
      }
      if (!usable) {
        groups.remove(g);
        warnings.add('${g.label}: not built. $failure');
      }
    }
    if (groups.isEmpty) {
      throw StateError(
        '$target: no group passed the calibration check. ${warnings.join(' ')}',
      );
    }
    final coverage = flatCoverage(groups);
    if (coverage.warning != null) warnings.add(coverage.warning!);
    // A folder that already holds this target's build keeps its reference,
    // so filters without new lights stay on the same grid and are reused,
    // and its saved pre-pass spares registering those lights again.
    final saved = await _savedBuild(directory);
    final lightPaths = {
      for (final g in groups)
        for (final f in g.frames) f.filePath,
    };
    final buildPlan = plan(
      target: target,
      groups: groups,
      referencePath: lightPaths.contains(saved.referencePath)
          ? saved.referencePath!
          : chooseReference(groups),
      minRetainedArea: minRetainedArea,
      processing: processing,
      excluded: [
        for (final f in frames.where((f) => !f.isAccepted))
          {
            'filter': f.filter,
            'path': f.filePath,
            'reason': f.rejectionReason ?? 'Capture quality rejection',
          },
      ],
    );
    final preview = await previewRegistration(
      buildPlan,
      previous: saved.referencePath == buildPlan.referencePath
          ? saved.preview
          : null,
    );
    await directory.create(recursive: true);
    await _write(
      File(p.join(directory.path, savedPreviewFile)),
      preview.toJson(),
    );
    onPreview?.call(preview, buildPlan);
    if (!preview.meetsMinimum) {
      return DarkroomUnattendedOutcome(
        directory: directory,
        preview: preview,
        plan: buildPlan,
        warnings: warnings,
      );
    }
    final report = await run(
      buildPlan,
      directory,
      accepted: preview,
      onStep: onStep,
    );
    return DarkroomUnattendedOutcome(
      directory: directory,
      preview: preview,
      plan: buildPlan,
      report: report,
      warnings: warnings,
    );
  }

  /// The pre-pass an unattended build saves beside its plan.
  static const savedPreviewFile = 'framing-preview.json';

  /// The reference and pre-pass of the build already in [directory], when
  /// there is one that can be read.
  static Future<({String? referencePath, DarkroomRegistrationPreview? preview})>
  _savedBuild(Directory directory) async {
    String? reference;
    DarkroomRegistrationPreview? preview;
    try {
      final journal = File(p.join(directory.path, 'plan.json'));
      if (await journal.exists()) {
        final saved = jsonDecode(await journal.readAsString()) as Map;
        reference = (saved['plan'] as Map)['referencePath'] as String?;
      }
      final framing = File(p.join(directory.path, savedPreviewFile));
      if (await framing.exists()) {
        preview = DarkroomRegistrationPreview.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(await framing.readAsString()) as Map,
          ),
        );
      }
    } on FormatException {
      // An unreadable record only costs registering every light again.
    }
    return (referencePath: reference, preview: preview);
  }

  /// Fail before any filter is built when the working folder the native
  /// build writes registered subs to cannot fit on the master's volume.
  ///
  /// A filter whose subs, as `f32` on the reference grid, fit in
  /// [darkroomSpoolMemoryBudgetMb] is integrated in memory and needs no
  /// folder; a larger one writes every sub beside the master. Filters are
  /// built one at a time and each folder is removed after its filter, so the
  /// largest one is what has to fit.
  Future<void> checkWorkingSpace(
    Directory directory, {
    required String referencePath,
    required Map<String, int> lightsPerFilter,
    DarkroomProcessingOptions processing = const DarkroomProcessingOptions(),
  }) async {
    if (lightsPerFilter.isEmpty) return;
    final header = await _readHeader(referencePath);
    final size = header.imageSize;
    if (size == null) {
      throw StateError(
        'The reference light $referencePath has no image size in its header, '
        'so the space the build needs cannot be worked out.',
      );
    }
    final channels = header.channels;
    final subBytes =
        size.width *
        size.height *
        (channels + (processing.drizzleScale > 0 ? 1 : 0)) *
        4 *
        processing.outputScale *
        processing.outputScale;
    const budget = darkroomSpoolMemoryBudgetMb << 20;
    var largest = 0;
    var largestFilter = '';
    for (final entry in lightsPerFilter.entries) {
      final bytes = entry.value * subBytes;
      if (bytes > budget && bytes > largest) {
        largest = bytes;
        largestFilter = entry.key;
      }
    }
    if (largest == 0 && processing.drizzleScale == 0) return;
    // Keep room for full masters/coverage, cropped exports and RGB/LRGB output.
    final outputBytes = processing.drizzleScale == 0
        ? 0
        : subBytes * (lightsPerFilter.length * 2 + 4);
    final needed = largest + outputBytes + darkroomSpoolHeadroomBytes;
    final free = await _freeSpace(directory.path);
    if (free >= needed) return;
    final spoolDetail = largest == 0
        ? ''
        : ' (${lightsPerFilter[largestFilter]} subs of ${ByteFormat.size(subBytes)} each)';
    throw StateError(
      'Not enough free disk space to build masters in ${directory.path}: '
      'This build needs ${ByteFormat.size(needed)} for registered subs and outputs'
      '$spoolDetail and '
      '${ByteFormat.size(free)} is free. Free up space on that drive or choose an '
      'output folder on a larger one.',
    );
  }

  static Future<void> _write(File file, Map<String, dynamic> data) =>
      writeStringAtomically(
        file,
        const JsonEncoder.withIndent('  ').convert(data),
      );
}
