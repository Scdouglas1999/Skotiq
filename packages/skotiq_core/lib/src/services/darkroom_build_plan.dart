import 'dart:convert';
import 'darkroom_processing_options.dart';
export 'darkroom_processing_options.dart';

/// Smallest crop, as a fraction of the field, a build accepts by default.
const double defaultMinRetainedArea = .8;

/// Calibration kinds a group may name a master for.
const List<String> darkroomCalibrationKinds = ['dark', 'bias', 'flat'];

/// One light of a build group.
class DarkroomPlanLight {
  const DarkroomPlanLight._({
    required this.id,
    required this.path,
    required num exposureSec,
    required this.side,
    required Map<String, Object?> extra,
  }) : _exposureSec = exposureSec,
       _extra = extra;

  /// The captured-image row id.
  final int id;
  final String path;
  final num _exposureSec;

  /// Pier side the light was taken on, when known.
  final String? side;
  final Map<String, Object?> _extra;

  double get exposureSec => _exposureSec.toDouble();

  static DarkroomPlanLight _parse(Object? raw) {
    if (raw is! Map ||
        raw['path'] is! String ||
        (raw['path'] as String).isEmpty ||
        raw['id'] is! int ||
        raw['exposureSec'] is! num ||
        !(raw['exposureSec'] as num).isFinite ||
        (raw['exposureSec'] as num) <= 0 ||
        (raw['side'] != null && raw['side'] is! String)) {
      throw const FormatException(
        'A light is invalid or appears more than once in this build.',
      );
    }
    return DarkroomPlanLight._(
      id: raw['id'] as int,
      path: raw['path'] as String,
      exposureSec: raw['exposureSec'] as num,
      side: raw['side'] as String?,
      extra: _rest(raw, const {'id', 'path', 'exposureSec', 'side'}),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'exposureSec': _exposureSec,
    if (side != null) 'side': side,
    ..._copy(_extra),
  };
}

/// One calibration group of a build: lights of one filter and setup that
/// share calibration masters.
class DarkroomPlanGroup {
  const DarkroomPlanGroup._({
    required this.label,
    required this.filter,
    required Map<String, Object?> calibration,
    required this.warnings,
    required this.lights,
    required this.groupId,
    required Map<String, Object?> extra,
  }) : _calibration = calibration,
       _extra = extra;

  final String label;
  final String filter;
  final Map<String, Object?> _calibration;
  final List<String>? warnings;
  final List<DarkroomPlanLight> lights;

  /// Stable identity of the group across framing edits.
  final String groupId;
  final Map<String, Object?> _extra;

  /// The calibration request the native build reads, as stored.
  Map<String, dynamic> get calibration => _copy(_calibration);

  /// The master path for [kind] (`dark`, `bias` or `flat`), if any.
  String? master(String kind) => _calibration[kind] as String?;

  bool get hasFlat => _calibration['flat'] != null;

  /// This group with [lights] in place of its own.
  DarkroomPlanGroup withLights(List<DarkroomPlanLight> lights) =>
      DarkroomPlanGroup._(
        label: label,
        filter: filter,
        calibration: _calibration,
        warnings: warnings,
        lights: List.unmodifiable(lights),
        groupId: groupId,
        extra: _extra,
      );

  static DarkroomPlanGroup _parse(Object? raw, Set<String> paths) {
    if (raw is! Map ||
        raw['filter'] is! String ||
        (raw['filter'] as String).isEmpty ||
        raw['label'] is! String ||
        raw['lights'] is! List ||
        (raw['lights'] as List).isEmpty ||
        raw['calibration'] is! Map) {
      throw const FormatException('Invalid calibration group in saved build.');
    }
    final calibration = Map<String, Object?>.from(raw['calibration'] as Map);
    if (calibration['dark'] != null &&
        calibration['bias'] != null &&
        calibration['scaleDark'] != true) {
      throw const FormatException(
        'Choose dark or bias for lights; master darks already include bias.',
      );
    }
    for (final key in darkroomCalibrationKinds) {
      if (calibration[key] != null &&
          (calibration[key] is! String ||
              (calibration[key] as String).isEmpty)) {
        throw const FormatException('Invalid calibration path.');
      }
    }
    final lights = <DarkroomPlanLight>[];
    for (final rawLight in raw['lights'] as List) {
      final light = DarkroomPlanLight._parse(rawLight);
      if (!paths.add(light.path)) {
        throw const FormatException(
          'A light is invalid or appears more than once in this build.',
        );
      }
      lights.add(light);
    }
    // Paths are unique within a plan. Keep the original anchor through
    // framing edits, even when that light is temporarily excluded.
    final id = raw['groupId'] ?? lights.first.path;
    if (id is! String || id.isEmpty) {
      throw const FormatException('Invalid or duplicate build group ID.');
    }
    final warnings = _optionalList(
      raw['warnings'],
      'Invalid calibration group in saved build.',
    );
    return DarkroomPlanGroup._(
      label: raw['label'] as String,
      filter: raw['filter'] as String,
      calibration: Map.unmodifiable(calibration),
      warnings: warnings != null
          ? List.unmodifiable([for (final w in warnings) '$w'])
          : null,
      lights: List.unmodifiable(lights),
      groupId: id,
      extra: _rest(raw, const {
        'label',
        'filter',
        'calibration',
        'warnings',
        'lights',
        'groupId',
      }),
    );
  }

  Map<String, dynamic> toJson() => {
    'label': label,
    'filter': filter,
    'calibration': calibration,
    if (warnings != null) 'warnings': [...warnings!],
    'lights': [for (final l in lights) l.toJson()],
    'groupId': groupId,
    ..._copy(_extra),
  };
}

/// A light left out of a build, with the reason.
class DarkroomExcludedLight {
  const DarkroomExcludedLight({
    required this.filter,
    required this.path,
    required this.reason,
  }) : _extra = const {};

  const DarkroomExcludedLight._({
    required this.filter,
    required this.path,
    required this.reason,
    required Map<String, Object?> extra,
  }) : _extra = extra;

  final String? filter;
  final String path;
  final String reason;
  final Map<String, Object?> _extra;

  static DarkroomExcludedLight _parse(Object? raw) {
    if (raw is! Map ||
        raw['path'] is! String ||
        raw['reason'] is! String ||
        (raw['filter'] != null && raw['filter'] is! String)) {
      throw const FormatException('Invalid left-out light in saved build.');
    }
    return DarkroomExcludedLight._(
      filter: raw['filter'] as String?,
      path: raw['path'] as String,
      reason: raw['reason'] as String,
      extra: _rest(raw, const {'filter', 'path', 'reason'}),
    );
  }

  Map<String, dynamic> toJson() => {
    'filter': filter,
    'path': path,
    'reason': reason,
    ..._copy(_extra),
  };
}

/// Validated, frozen native build inputs. Kept with a run so recovery cannot
/// silently substitute another target, reference, calibration set or filter.
///
/// Saved in `build_jobs.v1`, each build folder's `plan.json` and
/// `report.json`, and the masters' settings, so [toJson] writes the keys and
/// values [fromJson] read; keys this version does not know are kept.
class DarkroomBuildPlan {
  const DarkroomBuildPlan._({
    required this.processing,
    required this.target,
    required List<DarkroomExcludedLight>? excluded,
    required this.groups,
    required this.referencePath,
    required num minOverlap,
    required num maxEccentricity,
    required num minRetainedArea,
    required this.noFlatFilters,
    required Map<String, Object?> extra,
  }) : _excluded = excluded,
       _minOverlap = minOverlap,
       _maxEccentricity = maxEccentricity,
       _minRetainedArea = minRetainedArea,
       _extra = extra;

  final DarkroomProcessingOptions processing;
  final String target;
  final List<DarkroomExcludedLight>? _excluded;
  final List<DarkroomPlanGroup> groups;

  /// The alignment reference: one of the plan's lights.
  final String referencePath;
  final num _minOverlap;
  final num _maxEccentricity;
  final num _minRetainedArea;

  /// Filters no group of which has a flat, as found when the plan was made.
  final List<String>? noFlatFilters;
  final Map<String, Object?> _extra;

  /// Lights left out of the build, with their reasons.
  List<DarkroomExcludedLight> get excluded => _excluded ?? const [];
  double get minOverlap => _minOverlap.toDouble();
  double get maxEccentricity => _maxEccentricity.toDouble();
  double get minRetainedArea => _minRetainedArea.toDouble();

  factory DarkroomBuildPlan.fromJson(Map<String, dynamic> value) {
    if (value['version'] != 1) {
      throw const FormatException('Unsupported master-build plan version.');
    }
    final rawGroups = value['groups'];
    if (value['target'] is! String ||
        value['referencePath'] is! String ||
        rawGroups is! List ||
        rawGroups.isEmpty) {
      throw const FormatException(
        'A build needs a target, reference and frame groups.',
      );
    }
    final overlap = value['minOverlap'];
    final eccentricity = value['maxEccentricity'];
    final retained = value['minRetainedArea'] ?? defaultMinRetainedArea;
    if (overlap is! num ||
        !overlap.isFinite ||
        overlap < .5 ||
        overlap > 1 ||
        eccentricity is! num ||
        !eccentricity.isFinite ||
        eccentricity <= 0 ||
        eccentricity > 1 ||
        retained is! num ||
        !retained.isFinite ||
        retained < .1 ||
        retained > 1) {
      throw const FormatException('Invalid framing or star-shape limits.');
    }
    final paths = <String>{};
    final groupIds = <String>{};
    final groups = <DarkroomPlanGroup>[];
    for (final raw in rawGroups) {
      final group = DarkroomPlanGroup._parse(raw, paths);
      if (!groupIds.add(group.groupId)) {
        throw const FormatException('Invalid or duplicate build group ID.');
      }
      groups.add(group);
    }
    if (!paths.contains(value['referencePath'])) {
      throw const FormatException('Reference must be an included light.');
    }
    final options = value['processing'];
    if (options != null && options is! Map) {
      throw const FormatException('Invalid processing options.');
    }
    final excluded = _optionalList(
      value['excluded'],
      'Invalid left-out light in saved build.',
    );
    final noFlat = _optionalList(
      value['noFlatFilters'],
      'Invalid filter list in saved build.',
    );
    return DarkroomBuildPlan._(
      processing: DarkroomProcessingOptions.fromJson(options as Map? ?? {}),
      target: value['target'] as String,
      excluded: excluded != null
          ? List.unmodifiable([
              for (final e in excluded) DarkroomExcludedLight._parse(e),
            ])
          : null,
      groups: List.unmodifiable(groups),
      referencePath: value['referencePath'] as String,
      minOverlap: overlap,
      maxEccentricity: eccentricity,
      minRetainedArea: retained,
      noFlatFilters: noFlat != null
          ? List.unmodifiable([for (final f in noFlat) '$f'])
          : null,
      extra: _rest(value, _planKeys),
    );
  }

  static const _planKeys = {
    'version',
    'processing',
    'target',
    'excluded',
    'groups',
    'referencePath',
    'minOverlap',
    'maxEccentricity',
    'minRetainedArea',
    'noFlatFilters',
  };

  Map<String, dynamic> toJson() => {
    'version': 1,
    'processing': processing.toJson(),
    'target': target,
    if (_excluded != null) 'excluded': [for (final e in _excluded) e.toJson()],
    'groups': [for (final g in groups) g.toJson()],
    'referencePath': referencePath,
    'minOverlap': _minOverlap,
    'maxEccentricity': _maxEccentricity,
    'minRetainedArea': _minRetainedArea,
    if (noFlatFilters != null) 'noFlatFilters': [...noFlatFilters!],
    ..._copy(_extra),
  };

  /// This plan with the given parts replaced, validated as a whole.
  DarkroomBuildPlan copyWith({
    DarkroomProcessingOptions? processing,
    List<DarkroomExcludedLight>? excluded,
    List<DarkroomPlanGroup>? groups,
    String? referencePath,
    double? minOverlap,
    double? maxEccentricity,
    double? minRetainedArea,
  }) => DarkroomBuildPlan.fromJson({
    ...toJson(),
    if (processing != null) 'processing': processing.toJson(),
    if (excluded != null) 'excluded': [for (final e in excluded) e.toJson()],
    if (groups != null) 'groups': [for (final g in groups) g.toJson()],
    if (referencePath != null) 'referencePath': referencePath,
    if (minOverlap != null) 'minOverlap': minOverlap,
    if (maxEccentricity != null) 'maxEccentricity': maxEccentricity,
    if (minRetainedArea != null) 'minRetainedArea': minRetainedArea,
  });

  DarkroomBuildPlan withProcessing(DarkroomProcessingOptions options) =>
      copyWith(processing: options);

  /// Every light in the plan, in build order.
  List<DarkroomPlanLight> get lights => [for (final g in groups) ...g.lights];

  /// Filters in the order they are built.
  List<String> get filters =>
      {for (final g in groups) g.filter}.toList()..sort();

  /// The group holding the alignment reference.
  DarkroomPlanGroup get referenceGroup =>
      groups.firstWhere((g) => g.lights.any((l) => l.path == referencePath));

  /// Observing nights the plan's groups come from, named by the first part
  /// of each group's label.
  Set<String> get nights => {
    for (final g in groups) g.label.split(' · ').first,
  };

  /// This plan without the lights at [reasons]' keys, each recorded as
  /// excluded with its reason. Groups left empty are dropped. The reference
  /// cannot be excluded; choose another reference first.
  DarkroomBuildPlan withoutLights(Map<String, String> reasons) {
    if (reasons.containsKey(referencePath)) {
      throw ArgumentError(
        'The alignment reference cannot be excluded. Choose another reference first.',
      );
    }
    final excluded = [...this.excluded];
    final kept = <DarkroomPlanGroup>[];
    for (final group in groups) {
      final lights = <DarkroomPlanLight>[];
      for (final light in group.lights) {
        final reason = reasons[light.path];
        if (reason == null) {
          lights.add(light);
        } else {
          excluded.add(
            DarkroomExcludedLight(
              filter: group.filter,
              path: light.path,
              reason: reason,
            ),
          );
        }
      }
      if (lights.isNotEmpty) kept.add(group.withLights(lights));
    }
    return copyWith(groups: kept, excluded: excluded);
  }

  /// This plan with [groups] and [excluded], and every other part that
  /// [edited] changed against [baseline] (the plan [edited] was made from)
  /// taken from [edited]. Processing stays this plan's: it is edited on its
  /// own.
  DarkroomBuildPlan withEdit({
    required DarkroomBuildPlan baseline,
    required DarkroomBuildPlan edited,
    required List<DarkroomPlanGroup> groups,
    required List<DarkroomExcludedLight> excluded,
  }) {
    T pick<T>(T Function(DarkroomBuildPlan plan) part) =>
        jsonEncode(part(edited)) == jsonEncode(part(baseline))
        ? part(this)
        : part(edited);
    final extra = <String, Object?>{};
    for (final key in {
      ..._extra.keys,
      ...baseline._extra.keys,
      ...edited._extra.keys,
    }) {
      final changed =
          edited._extra.containsKey(key) != baseline._extra.containsKey(key) ||
          jsonEncode(edited._extra[key]) != jsonEncode(baseline._extra[key]);
      final from = changed ? edited._extra : _extra;
      if (from.containsKey(key)) extra[key] = from[key];
    }
    return DarkroomBuildPlan.fromJson(
      DarkroomBuildPlan._(
        processing: processing,
        target: pick((p) => p.target),
        excluded: excluded,
        groups: groups,
        referencePath: pick((p) => p.referencePath),
        minOverlap: pick((p) => p._minOverlap),
        maxEccentricity: pick((p) => p._maxEccentricity),
        minRetainedArea: pick((p) => p._minRetainedArea),
        noFlatFilters: pick((p) => p.noFlatFilters),
        extra: extra,
      ).toJson(),
    );
  }

  /// The plan with a different smallest acceptable crop.
  DarkroomBuildPlan withMinRetainedArea(double value) =>
      copyWith(minRetainedArea: value);
}

/// [raw]'s entries other than [known], kept so a plan written by a newer
/// version survives a read and write by this one.
Map<String, Object?> _rest(Map raw, Set<String> known) => Map.unmodifiable({
  for (final entry in raw.entries)
    if (!known.contains(entry.key)) entry.key as String: entry.value,
});

/// [value] as a list, or null when absent; anything else is a
/// [FormatException] with [message].
List? _optionalList(Object? value, String message) {
  if (value == null || value is List) return value as List?;
  throw FormatException(message);
}

Map<String, dynamic> _copy(Map<String, Object?> value) =>
    Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);
