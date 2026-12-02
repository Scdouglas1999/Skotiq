import 'dart:typed_data';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'phd2_models.freezed.dart';
part 'phd2_models.g.dart';

/// The `AppState` PHD2 itself reports, as carried on `phd2StateProvider`.
enum Phd2State {
  stopped,
  selected,
  calibrating,
  guiding,
  looping,
  settling,
  paused,
  lostLock,

  /// PHD2 reported a state string we do not recognize (new/unmapped AppState),
  /// or the process is in an indeterminate phase. Distinct from [stopped] so
  /// the UI never falsely offers "Start" over a possibly-live process — an
  /// unknown state is treated as potentially active (Stop is offered, Start is
  /// not). See `phd2StateAfterEvent`.
  unknown,
}

/// The guider state a guider word names: a word a guider status carries
/// (`test_fixtures/guider_state/words.json`; an idle PHD2 says `Connected`)
/// or one of PHD2's own `AppState` words (`Selected`). Null for
/// `Disconnected` and for a word this build does not know.
Phd2State? phd2StateFromGuiderWord(String? word) => switch (word) {
  'Connected' || 'Stopped' => Phd2State.stopped,
  'Selected' => Phd2State.selected,
  'Calibrating' => Phd2State.calibrating,
  'Guiding' => Phd2State.guiding,
  'LostLock' => Phd2State.lostLock,
  'Paused' => Phd2State.paused,
  'Looping' || 'LoopingCameraLost' => Phd2State.looping,
  'Settling' => Phd2State.settling,
  _ => null,
};

extension Phd2StateSession on Phd2State {
  /// The guider is in a guide session: calibrating, guiding, settling,
  /// paused, or holding through a lost star. An unknown state counts, since
  /// it may be any of those.
  bool get inGuideSession => switch (this) {
    Phd2State.calibrating ||
    Phd2State.guiding ||
    Phd2State.settling ||
    Phd2State.paused ||
    Phd2State.lostLock ||
    Phd2State.unknown => true,
    Phd2State.stopped || Phd2State.selected || Phd2State.looping => false,
  };
}

/// What a guider command surface may offer in each state. The desktop and
/// phone guiding controls share `GuideControlsPanel` and read these, so the
/// two cannot disagree about, e.g., whether Start is legal.
///
/// Start and Loop are legal only from an idle connected guider ([stopped], or
/// [selected]: a star chosen but not guiding). Every live, transitional or
/// unknown state offers Stop and never Start: an unknown state may be live.
extension Phd2GuidingCapabilities on Phd2State {
  bool get _idle => this == Phd2State.stopped || this == Phd2State.selected;

  bool get canStart => _idle;

  bool get canStop => !_idle;

  bool get canPause => this == Phd2State.guiding;

  bool get canResume => this == Phd2State.paused;

  bool get canDither => this == Phd2State.guiding;

  bool get canLoop => _idle;
}

/// Thrown when a guiding command is rejected because another command is
/// already in flight. The per-controller command gate raises this so a rapid
/// double-tap (or a UI command racing a programmatic one) resolves to exactly
/// one native call plus a deterministic, surfaced rejection — never two
/// conflicting hardware commands.
class GuidingCommandBusyException implements Exception {
  const GuidingCommandBusyException(this.command);

  /// The command that was rejected (e.g. 'start', 'dither').
  final String command;

  @override
  String toString() =>
      'A guiding command is already in progress; "$command" was ignored. '
      'Wait for the current operation to finish, then try again.';
}

/// Star image data from PHD2's get_star_image API
@freezed
abstract class Phd2StarImage with _$Phd2StarImage {
  const factory Phd2StarImage({
    required int frame,

    /// Image width in pixels
    required int width,

    /// Image height in pixels
    required int height,

    /// Star centroid X position within the subframe
    required double starX,

    /// Star centroid Y position within the subframe
    required double starY,

    /// Raw pixel data (16-bit grayscale, row-major order)
    /// Note: This is stored as Uint8List but represents 16-bit values
    @Uint8ListConverter() required Uint8List pixels,
  }) = _Phd2StarImage;

  factory Phd2StarImage.fromJson(Map<String, dynamic> json) =>
      _$Phd2StarImageFromJson(json);

  factory Phd2StarImage.empty() => Phd2StarImage(
    frame: 0,
    width: 0,
    height: 0,
    starX: 0,
    starY: 0,
    pixels: Uint8List(0),
  );
}

/// PHD2 Brain algorithm parameter
@freezed
abstract class Phd2AlgoParam with _$Phd2AlgoParam {
  const factory Phd2AlgoParam({
    /// Parameter name (e.g., "Aggressiveness", "Hysteresis")
    required String name,

    required double value,
  }) = _Phd2AlgoParam;

  factory Phd2AlgoParam.fromJson(Map<String, dynamic> json) =>
      _$Phd2AlgoParamFromJson(json);
}

/// Collection of PHD2 Brain parameters for both axes
@freezed
abstract class Phd2BrainParams with _$Phd2BrainParams {
  const factory Phd2BrainParams({
    required List<String> raParamNames,

    required List<String> decParamNames,

    /// RA axis parameters (name -> value)
    required Map<String, double> raParams,

    /// Dec axis parameters (name -> value)
    required Map<String, double> decParams,
  }) = _Phd2BrainParams;

  factory Phd2BrainParams.fromJson(Map<String, dynamic> json) =>
      _$Phd2BrainParamsFromJson(json);

  factory Phd2BrainParams.empty() => const Phd2BrainParams(
    raParamNames: [],
    decParamNames: [],
    raParams: {},
    decParams: {},
  );
}

/// Guide error point for target display history
///
/// Same unit contract as [Phd2GuideStats]: these come from the raw `GuideStep`
/// residuals, i.e. **guide-camera pixels**, and are converted for display only
/// where a pixel scale is known.
@freezed
abstract class GuideErrorPoint with _$GuideErrorPoint {
  const factory GuideErrorPoint({
    /// RA error (guide-camera pixels; see class docs)
    required double raError,

    /// Dec error (guide-camera pixels; see class docs)
    required double decError,

    required DateTime timestamp,
  }) = _GuideErrorPoint;

  factory GuideErrorPoint.fromJson(Map<String, dynamic> json) =>
      _$GuideErrorPointFromJson(json);
}

/// PHD2 guide statistics snapshot
///
/// UNITS — read before formatting any of these values:
/// `GuideStatsNotifier` computes the RMS/peak fields from the raw per-step
/// residuals carried on `GuideStep` events (`RADistanceRaw`/`DECDistanceRaw`
/// from PHD2, `ra_raw`/`dec_raw` from the built-in guider). Both report those
/// in **guide-camera pixels**, so these fields are pixels, NOT arcseconds —
/// they only become arcseconds after multiplying by the guide camera's scale,
/// which the guider reports separately (`GuiderState.pixelScaleArcsecPerPixel`)
/// and which may be unknown.
///
/// Do not relabel these as arcseconds to make a display read consistently: at
/// a 0.78"/px guide scale a 0.53 px residual is 0.41", so the suffix change
/// alone overstates the error by ~28%. Either convert with a real scale
/// or say px.
@freezed
abstract class Phd2GuideStats with _$Phd2GuideStats {
  const factory Phd2GuideStats({
    /// RMS error in RA (guide-camera pixels; see class docs)
    @Default(0.0) double rmsRa,

    /// RMS error in Dec (guide-camera pixels; see class docs)
    @Default(0.0) double rmsDec,

    /// Total RMS error (guide-camera pixels; see class docs)
    @Default(0.0) double rmsTotal,

    /// Peak RA error (guide-camera pixels; see class docs)
    @Default(0.0) double peakRa,

    /// Peak Dec error (guide-camera pixels; see class docs)
    @Default(0.0) double peakDec,

    /// SNR of guide star
    @Default(0.0) double snr,

    /// Star mass (brightness)
    @Default(0.0) double starMass,

    /// HFD (Half Flux Diameter)
    @Default(0.0) double hfd,

    @Default(0.0) double starX,

    @Default(0.0) double starY,

    /// Number of guide STEPS measured — corrections, not exposures.
    ///
    /// Zero while Loop Exposures is running (looping takes no corrections), so
    /// this is also the gate the RMS/Peak readouts use to decide whether they
    /// have anything to report. See [loopFrameCount] for the loop's own count.
    @Default(0) int frameCount,

    /// Number of frames captured in the CURRENT Loop Exposures run.
    ///
    /// Looping exists so the operator can judge star quality and exposure
    /// length before picking a star, and `Frame Count` read `0` for the whole
    /// loop because [frameCount] counts guide steps and a loop takes none. A
    /// loop frame is not a guide correction, so it gets its own count, and each
    /// new loop starts that count again — the number answers "how many frames
    /// has THIS loop taken", not "how many since the guider connected".
    @Default(0) int loopFrameCount,
  }) = _Phd2GuideStats;

  factory Phd2GuideStats.fromJson(Map<String, dynamic> json) =>
      _$Phd2GuideStatsFromJson(json);
}

@freezed
abstract class Phd2CalibrationData with _$Phd2CalibrationData {
  const factory Phd2CalibrationData({
    @Default(false) bool isCalibrated,

    DateTime? calibratedAt,

    /// RA calibration rate (pixels/ms)
    double? raRate,

    /// Dec calibration rate (pixels/ms)
    double? decRate,

    /// Camera rotation angle (degrees)
    double? rotationAngle,

    /// Dec guide mode ("Auto", "North", "South", "Off")
    String? decGuideMode,
  }) = _Phd2CalibrationData;

  factory Phd2CalibrationData.fromJson(Map<String, dynamic> json) =>
      _$Phd2CalibrationDataFromJson(json);
}

class Uint8ListConverter implements JsonConverter<Uint8List, List<int>> {
  const Uint8ListConverter();

  @override
  Uint8List fromJson(List<int> json) => Uint8List.fromList(json);

  @override
  List<int> toJson(Uint8List object) => object.toList();
}
