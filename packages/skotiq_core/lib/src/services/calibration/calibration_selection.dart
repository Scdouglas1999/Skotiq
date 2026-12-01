import '../../database/database.dart';
import '../../models/calibration/calibration_library_models.dart';
import '../../models/calibration/dark_library_match_tolerances.dart';
import 'package:skotiq_astro/filters.dart';
import 'package:skotiq_astro/format.dart';

import '../../models/imaging/imaging_models.dart' show FrameType;
import '../../models/imaging/integrated_master.dart';
import 'calibration_frame_groups.dart';

/// The dark chosen for a set of lights, and how far it is from an exact match.
class DarkSelection {
  const DarkSelection({
    required this.record,
    required this.exposureScaled,
    required this.temperatureFellBack,
  });

  final CalibrationMasterRecord record;

  /// No dark is within the exposure tolerance, so [record] is the nearest
  /// exposure and only calibrates correctly when its dark current is scaled to
  /// the lights' exposure (which needs a bias).
  final bool exposureScaled;

  /// The lights state a temperature and no candidate is within the temperature
  /// tolerance, so [record] is the nearest one outside it.
  final bool temperatureFellBack;
}

/// How far a dark's exposure may be from the lights', as a fraction of
/// theirs, and still be of the lights' exposure. The native light
/// calibration uses the same fraction: it scales a dark further away to the
/// lights' exposure, which needs a bias to tell the dark's thermal signal
/// from its pedestal.
const darkExposureFraction = 0.01;

/// The dark and bias handed to the light calibration for a set of lights.
class LightDarkAndBias {
  const LightDarkAndBias({
    this.darkPath,
    this.biasPath,
    this.scaleDark = false,
    this.warning,
  });

  final String? darkPath;
  final String? biasPath;

  /// [darkPath] is of another exposure and is scaled with [biasPath].
  final bool scaleDark;

  /// What the operator is told about the dark, when anything.
  final String? warning;
}

/// What the light calibration applies of [dark] and the bias at [biasPath]
/// for lights of [exposureSeconds]. A dark of the lights' exposure is
/// subtracted as it is and needs no bias. A dark of another exposure is
/// scaled with the bias; with no bias, or no exposure on the dark, it is
/// left out and the operator told.
LightDarkAndBias lightDarkAndBias({
  required CalibrationMasterRecord? dark,
  required String? biasPath,
  required double exposureSeconds,
}) {
  if (dark == null) return LightDarkAndBias(biasPath: biasPath);
  final darkSeconds = dark.exposureSeconds;
  if (darkSeconds != null &&
      (darkSeconds - exposureSeconds).abs() <=
          darkExposureFraction * exposureSeconds) {
    return LightDarkAndBias(darkPath: dark.filePath);
  }
  if (darkSeconds != null && biasPath != null) {
    return LightDarkAndBias(
      darkPath: dark.filePath,
      biasPath: biasPath,
      scaleDark: true,
      warning:
          'The ${QuantityFormat.exposure(darkSeconds)} dark is scaled to '
          '${QuantityFormat.exposure(exposureSeconds)} using the bias.',
    );
  }
  return LightDarkAndBias(
    biasPath: biasPath,
    warning:
        'Dark exposure differs and there is no bias to scale it with; '
        'no dark will be applied.',
  );
}

extension DarkLibraryEntryFile on DarkLibraryEntry {
  /// The file to subtract: the stacked master when the row has one.
  String get calibrationPath => masterDarkPath ?? filePath;
}

/// A `dark_library` row (dark or bias) as a library record.
CalibrationMasterRecord darkLibraryRecord(DarkLibraryEntry row) =>
    CalibrationMasterRecord(
      type: row.frameType == 'bias'
          ? CalibrationMasterType.bias
          : CalibrationMasterType.dark,
      id: row.id,
      filePath: row.calibrationPath,
      isMaster: row.masterDarkPath != null,
      frameCount: row.masterFrameCount,
      exposureSeconds: row.exposureTime,
      temperature: row.temperature,
      gain: row.gain,
      offset: row.offset,
      binX: row.binX,
      binY: row.binY,
      width: row.width,
      height: row.height,
      createdAt: row.createdAt,
    );

/// The master type that calibrates frames of [type]: a dark flat is a dark.
/// Null for a light or snapshot.
CalibrationMasterType? calibrationMasterTypeOf(FrameType type) =>
    switch (type) {
      FrameType.dark || FrameType.darkFlat => CalibrationMasterType.dark,
      FrameType.bias => CalibrationMasterType.bias,
      FrameType.flat => CalibrationMasterType.flat,
      FrameType.light || FrameType.snapshot => null,
    };

/// The capture setting a calibration master, a set of calibration frames or
/// a need for one is matched on.
class CalibrationKey {
  const CalibrationKey({
    required this.type,
    this.exposureSecs,
    required this.gain,
    required this.offset,
    this.binX = 1,
    this.binY = 1,
    this.readMode,
    this.camera,
    this.opticalTrainId,
    this.filter,
    this.setPointC,
    this.temperatureC,
  });

  /// A library record's setting.
  factory CalibrationKey.ofRecord(CalibrationMasterRecord r) => CalibrationKey(
    type: r.type,
    exposureSecs: r.exposureSeconds,
    gain: r.gain,
    offset: r.offset,
    binX: r.binX,
    binY: r.binY,
    readMode: r.readoutMode,
    camera: r.cameraId,
    opticalTrainId: r.opticalTrainId?.trim(),
    filter: r.filter,
    setPointC: r.setPointC,
    temperatureC: r.temperature,
  );

  /// What lights of [ctx] need of a master of [type]. A camera, train or
  /// filter the lights do not name is left open; the train and filter only
  /// matter to a flat.
  factory CalibrationKey.ofLights(
    LightFrameContext ctx,
    CalibrationMasterType type,
  ) {
    final flat = type == CalibrationMasterType.flat;
    return CalibrationKey(
      type: type,
      exposureSecs: ctx.exposureSeconds,
      gain: ctx.gain,
      offset: ctx.offset,
      binX: ctx.binX,
      binY: ctx.binY,
      readMode: ctx.readoutMode,
      camera: _named(ctx.cameraId),
      opticalTrainId: flat ? _named(ctx.opticalTrainId) : null,
      filter: flat ? _named(ctx.filter) : null,
      temperatureC: ctx.temperature,
    );
  }

  /// The setting [s] of dark or bias frames from [camera], standing at
  /// [temperatureC] when it has no set-point.
  factory CalibrationKey.ofSetting(
    CalibrationFrameSetting s, {
    double? temperatureC,
    String? camera,
  }) => CalibrationKey(
    type: calibrationMasterTypeOf(s.type)!,
    exposureSecs: s.exposureSecs,
    gain: s.gain,
    offset: s.offset,
    binX: s.binX,
    binY: s.binY,
    readMode: s.readMode,
    camera: _named(camera),
    setPointC: s.setPointC,
    temperatureC: temperatureC,
  );

  final CalibrationMasterType type;
  final double? exposureSecs;
  final int? gain;
  final int? offset;
  final int binX;
  final int binY;

  /// The read mode (`READOUTM`); compared when both sides state one.
  final String? readMode;

  /// The camera (`INSTRUME`); compared when both sides name one.
  final String? camera;

  /// Compared when both sides name one.
  final String? opticalTrainId;

  /// A flat's filter, by the filter-name rule; a blank name is "no filter".
  /// Null leaves the filter open.
  final String? filter;

  /// The cooler set-point the frames were taken at; null for a camera that
  /// was not cooling to one.
  final double? setPointC;

  /// The temperature the frames stand for when there is no set-point to
  /// compare: the sensor reading.
  final double? temperatureC;

  /// Whether frames taken at [have] calibrate what this key needs, read by
  /// [rule]: same type, binning and gain and offset, the read mode, camera
  /// and optical train when both name one, the filter when this key names
  /// one, and the exposure (darks) and temperature as close as [rule] asks.
  bool coveredBy(CalibrationKey have, CoverRule rule) {
    if (have.type != type) return false;
    if (!rule._settingAgrees(have.gain, gain) ||
        !rule._settingAgrees(have.offset, offset)) {
      return false;
    }
    if (have.binX != binX || have.binY != binY) return false;
    if (!_bothNameTheSame(have.readMode, readMode) ||
        !_bothNameTheSame(have.camera, camera) ||
        !_bothNameTheSame(have.opticalTrainId, opticalTrainId)) {
      return false;
    }
    final wanted = filter;
    if (wanted != null && !_sameFilterName(have.filter, wanted)) return false;
    return rule._exposureAgrees(have, this) &&
        rule._temperatureAgrees(have, this);
  }

  static String? _named(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// A record that names no filter was taken through none.
  static bool _sameFilterName(String? have, String need) =>
      have == null ? filterIdentity(need).isEmpty : sameFilter(have, need);

  static bool _bothNameTheSame(String? have, String? need) =>
      have == null || need == null || have == need;
}

/// How closely a covering setting has to agree with a need beyond the
/// dimensions [CalibrationKey.coveredBy] always compares. Each caller keeps
/// its own rule: picking a master for lights compares no exposure or
/// temperature (those are preferences there); the end-of-night library check
/// and the backlog compare both.
class CoverRule {
  const CoverRule({
    this.exposureSecs,
    this.temperatureC,
    this.setPointC,
    this.unknownTemperatureCovers = true,
    this.unstatedSettingMatchesAny = true,
  });

  /// The rule for picking a master for lights.
  static const lights = CoverRule();

  /// How far a dark's exposure may be from the need's, compared to the
  /// millisecond; null compares no exposure. Bias and flats never compare it.
  final double? exposureSecs;

  /// How far the temperature may be from the need's set-point (or, with none,
  /// its sensor reading); null compares no temperature.
  final double? temperatureC;

  /// How far a set-point may be from the need's when both state one; null
  /// uses [temperatureC].
  final double? setPointC;

  /// Whether a setting with no temperature at all covers a need that states
  /// one.
  final bool unknownTemperatureCovers;

  /// Whether a gain or offset the need does not state is left open (a light
  /// that never recorded it) rather than required to be absent too (a camera
  /// without that control).
  final bool unstatedSettingMatchesAny;

  bool _settingAgrees(int? have, int? need) =>
      need == null ? unstatedSettingMatchesAny || have == null : have == need;

  bool _exposureAgrees(CalibrationKey have, CalibrationKey need) {
    final tolerance = exposureSecs;
    if (tolerance == null || need.type != CalibrationMasterType.dark) {
      return true;
    }
    final exposure = have.exposureSecs;
    final wanted = need.exposureSecs;
    if (exposure == null || wanted == null) return false;
    int ms(double secs) => (secs * 1000).round();
    return (ms(exposure) - ms(wanted)).abs() <= ms(tolerance);
  }

  bool _temperatureAgrees(CalibrationKey have, CalibrationKey need) {
    final tolerance = temperatureC;
    if (tolerance == null) return true;
    final needSetPoint = need.setPointC;
    final haveSetPoint = have.setPointC;
    if (needSetPoint != null && haveSetPoint != null) {
      return (haveSetPoint - needSetPoint).abs() <= (setPointC ?? tolerance);
    }
    final wanted = needSetPoint ?? need.temperatureC;
    if (wanted == null) return true;
    final at = have.temperatureC;
    if (at == null) return unknownTemperatureCovers;
    return (at - wanted).abs() <= tolerance;
  }
}

/// The one rule for whether a library [record] covers [need]: its setting
/// covers the need ([CalibrationKey.coveredBy] by [rule]) and it was not built
/// from frames off its set-point ([CalibrationMasterRecord.offSetPoint]).
bool covers(
  CalibrationMasterRecord record,
  CalibrationKey need,
  CoverRule rule,
) =>
    record.offSetPoint == null &&
    need.coveredBy(CalibrationKey.ofRecord(record), rule);

/// [candidates] narrowed to those that state the lights' gain and offset
/// exactly (a missing value included) when any does. A camera without gain or
/// offset control records neither on its lights or its masters, and two such
/// frames agree.
List<CalibrationMasterRecord> preferExactCalibrationTuple(
  List<CalibrationMasterRecord> candidates,
  LightFrameContext ctx,
) {
  final exact = candidates
      .where((r) => r.gain == ctx.gain && r.offset == ctx.offset)
      .toList();
  return exact.isEmpty ? candidates : exact;
}

/// The [type] records that [covers] the lights of [ctx], narrowed by
/// [preferExactCalibrationTuple].
List<CalibrationMasterRecord> calibrationTupleCandidates(
  Iterable<CalibrationMasterRecord> records,
  LightFrameContext ctx,
  CalibrationMasterType type,
) {
  final need = CalibrationKey.ofLights(ctx, type);
  return preferExactCalibrationTuple(
    records.where((r) => covers(r, need, CoverRule.lights)).toList(),
    ctx,
  );
}

double _exposureDelta(CalibrationMasterRecord r, LightFrameContext ctx) =>
    r.exposureSeconds == null
    ? double.maxFinite
    : (r.exposureSeconds! - ctx.exposureSeconds).abs();

/// Distance in °C between [r] and the lights; unknown on either side sorts
/// last.
double calibrationTemperatureDelta(
  CalibrationMasterRecord r,
  LightFrameContext ctx,
) => (ctx.temperature == null || r.temperature == null)
    ? double.maxFinite
    : (r.temperature! - ctx.temperature!).abs();

bool _withinTemperature(
  CalibrationMasterRecord r,
  LightFrameContext ctx,
  double toleranceC,
) =>
    ctx.temperature == null ||
    r.temperature == null ||
    (r.temperature! - ctx.temperature!).abs() <= toleranceC;

/// The darks that calibrate [ctx] with no caveat: same tuple, exposure and
/// temperature both within [tolerances]. A dark with no recorded temperature
/// counts as within.
List<CalibrationMasterRecord> darksWithinTolerance(
  Iterable<CalibrationMasterRecord> darks,
  LightFrameContext ctx,
  DarkLibraryMatchTolerances tolerances,
) => [
  for (final r in calibrationTupleCandidates(
    darks,
    ctx,
    CalibrationMasterType.dark,
  ))
    if (_exposureDelta(r, ctx) <= tolerances.exposureSecs &&
        _withinTemperature(r, ctx, tolerances.temperatureC))
      r,
];

/// The one rule for which dark calibrates a light.
///
/// Gain, offset, binning and camera are requirements
/// ([calibrationTupleCandidates]). Among those, a dark within the exposure
/// tolerance is used as it is; with none, the nearest exposure is returned
/// flagged [DarkSelection.exposureScaled]. Temperature is a preference, as in
/// PixInsight's WeightedBatchPreprocessing, which pairs darks by binning and
/// exposure and never refuses one for its temperature: candidates within the
/// temperature tolerance win, and with none the nearest is returned flagged
/// [DarkSelection.temperatureFellBack]. A stacked master beats a raw frame,
/// then nearest exposure (only when scaling), nearest temperature, a local
/// record over a shared one, newest.
DarkSelection? selectDark(
  Iterable<CalibrationMasterRecord> darks,
  LightFrameContext ctx,
  DarkLibraryMatchTolerances tolerances,
) {
  final candidates = calibrationTupleCandidates(
    darks,
    ctx,
    CalibrationMasterType.dark,
  );
  if (candidates.isEmpty) return null;

  final exact = candidates
      .where((r) => _exposureDelta(r, ctx) <= tolerances.exposureSecs)
      .toList();
  final scaled = exact.isEmpty;
  var pool = scaled ? candidates : exact;

  final within = pool
      .where((r) => _withinTemperature(r, ctx, tolerances.temperatureC))
      .toList();
  final fellBack = within.isEmpty;
  if (!fellBack) pool = within;

  pool.sort((a, b) {
    if (a.isMaster != b.isMaster) return a.isMaster ? -1 : 1;
    if (scaled) {
      final byExposure = _exposureDelta(
        a,
        ctx,
      ).compareTo(_exposureDelta(b, ctx));
      if (byExposure != 0) return byExposure;
    }
    final byTemperature = calibrationTemperatureDelta(
      a,
      ctx,
    ).compareTo(calibrationTemperatureDelta(b, ctx));
    if (byTemperature != 0) return byTemperature;
    if (a.isRemote != b.isRemote) return a.isRemote ? 1 : -1;
    return b.createdAt.compareTo(a.createdAt);
  });
  return DarkSelection(
    record: pool.first,
    exposureScaled: scaled,
    temperatureFellBack: fellBack,
  );
}

/// The flat chosen for a set of lights.
class FlatSelection {
  const FlatSelection({
    required this.record,
    required this.qualifyingCount,
    required this.temperatureFellBack,
  });

  final CalibrationMasterRecord record;

  /// How many flats met every requirement; [record] is the newest of them.
  final int qualifyingCount;

  /// The lights state a temperature and no candidate is within the
  /// temperature tolerance, so [record] is the newest one outside it.
  final bool temperatureFellBack;
}

/// A `flat_library` row as a library record.
CalibrationMasterRecord flatLibraryRecord(FlatLibraryEntry row) =>
    CalibrationMasterRecord(
      type: CalibrationMasterType.flat,
      id: row.id,
      filePath: row.filePath,
      isMaster: true,
      frameCount: row.masterFrameCount,
      temperature: row.temperature,
      gain: row.gain,
      offset: row.offset,
      binX: row.binX,
      binY: row.binY,
      filter: row.filter,
      flatKind: row.flatKind,
      width: row.width,
      height: row.height,
      opticalTrainId: row.opticalTrainId,
      createdAt: row.createdAt,
    );

/// The one rule for which flat calibrates a light.
///
/// Requirements: the capture tuple as for darks ([calibrationTupleCandidates],
/// so a gain or offset the lights never recorded is not compared and an exact
/// tuple is preferred), the lights' filter by the filter-name rule when they
/// name one ("Ha" lights take an "H-alpha" flat), and the lights'
/// optical train when both name one.
/// Temperature is a preference, as in PixInsight's
/// WeightedBatchPreprocessing, which pairs flats by filter and binning only:
/// flats within [temperatureToleranceC] win, and with none every qualifying
/// flat stays and the pick is flagged [FlatSelection.temperatureFellBack].
/// Dust and the optical train change from night to night, so the newest flat
/// wins, a local record over a shared one on the same instant.
FlatSelection? selectFlat(
  Iterable<CalibrationMasterRecord> flats,
  LightFrameContext ctx, {
  required double temperatureToleranceC,
}) {
  var pool = calibrationTupleCandidates(flats, ctx, CalibrationMasterType.flat);
  if (pool.isEmpty) return null;

  final within = pool
      .where((r) => _withinTemperature(r, ctx, temperatureToleranceC))
      .toList();
  final fellBack = within.isEmpty;
  if (!fellBack) pool = within;

  pool.sort((a, b) {
    final byDate = b.createdAt.compareTo(a.createdAt);
    if (byDate != 0) return byDate;
    if (a.isRemote != b.isRemote) return a.isRemote ? 1 : -1;
    return 0;
  });
  return FlatSelection(
    record: pool.first,
    qualifyingCount: pool.length,
    temperatureFellBack: fellBack,
  );
}

/// The one rule for which bias calibrates a light: same tuple
/// ([calibrationTupleCandidates]), a stacked master over a raw frame, a local
/// record over a shared one, newest. Returns the ranked candidates, best
/// first.
List<CalibrationMasterRecord> rankBiases(
  Iterable<CalibrationMasterRecord> biases,
  LightFrameContext ctx,
) {
  final pool = calibrationTupleCandidates(
    biases,
    ctx,
    CalibrationMasterType.bias,
  );
  pool.sort((a, b) {
    if (a.isMaster != b.isMaster) return a.isMaster ? -1 : 1;
    if (a.isRemote != b.isRemote) return a.isRemote ? 1 : -1;
    return b.createdAt.compareTo(a.createdAt);
  });
  return pool;
}
