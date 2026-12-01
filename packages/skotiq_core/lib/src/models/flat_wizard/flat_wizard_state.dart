import 'package:freezed_annotation/freezed_annotation.dart';
import '../backend/image_result.dart' show CapturedImageResult;
import '../equipment/equipment_models.dart' show CalibratorStatus, CoverStatus;
import 'flat_wizard_settings.dart';

part 'flat_wizard_state.freezed.dart';
part 'flat_wizard_state.g.dart';

enum FlatWizardMode { quick, batch, skyFlats }

enum TwilightMode { dawn, dusk }

/// The preview frame stays in this process: its pixels travel separately.
class RuntimeOnlyImageConverter
    implements JsonConverter<CapturedImageResult?, Object?> {
  const RuntimeOnlyImageConverter();

  @override
  CapturedImageResult? fromJson(Object? json) => null;

  @override
  Object? toJson(CapturedImageResult? object) => null;
}

/// ADU measurement for tracking convergence
@freezed
abstract class AduMeasurement with _$AduMeasurement {
  const factory AduMeasurement({
    required double exposure,
    required double adu,
    required DateTime timestamp,
  }) = _AduMeasurement;

  factory AduMeasurement.fromJson(Map<String, dynamic> json) =>
      _$AduMeasurementFromJson(json);
}

/// Sky brightness measurement for rate tracking
@freezed
abstract class SkyBrightnessMeasurement with _$SkyBrightnessMeasurement {
  const factory SkyBrightnessMeasurement({
    required double adu,
    required double exposureUsed,
    required DateTime timestamp,
  }) = _SkyBrightnessMeasurement;

  factory SkyBrightnessMeasurement.fromJson(Map<String, dynamic> json) =>
      _$SkyBrightnessMeasurementFromJson(json);
}

/// The flat panel as the run last read it, and what the run is doing with it.
@freezed
abstract class FlatPanelView with _$FlatPanelView {
  const factory FlatPanelView({
    required String name,
    @Default(CoverStatus.unknown) CoverStatus cover,
    @Default(CalibratorStatus.unknown) CalibratorStatus light,

    /// Null until the panel has been read.
    int? brightness,
    int? maxBrightness,

    /// The panel step in progress, such as closing the cover.
    String? activity,
  }) = _FlatPanelView;

  factory FlatPanelView.fromJson(Map<String, dynamic> json) =>
      _$FlatPanelViewFromJson(json);
}

@freezed
abstract class FlatWizardState with _$FlatWizardState {
  const factory FlatWizardState({
    @Default(FlatWizardMode.quick) FlatWizardMode mode,

    @Default(FlatWizardGlobalSettings())
    FlatWizardGlobalSettings globalSettings,

    @Default([]) List<FlatFilterSettings> filterSettings,

    @Default([]) List<FlatFilterPreset> filterPresets,

    /// Current filter index being processed
    @Default(0) int currentFilterIndex,

    /// Current frame index for active filter
    @Default(0) int currentFrameIndex,

    /// Is capture/calibration in progress
    @Default(false) bool isCapturing,

    /// Is currently exposing (for countdown)
    @Default(false) bool isExposing,

    /// Current exposure start time (for countdown)
    DateTime? exposureStartTime,

    /// Current exposure duration (for countdown)
    double? currentExposureDuration,

    /// ADU measurements for convergence graph
    @Default([]) List<AduMeasurement> aduHistory,

    /// Sky brightness measurements for rate tracking
    @Default([]) List<SkyBrightnessMeasurement> skyBrightnessHistory,

    /// Calculated sky brightness change rate (ADU/s)
    double? skyAduRate,

    @Default(TwilightMode.dusk) TwilightMode twilightMode,

    String? lastImagePath,

    /// The last saved frame, for the preview.
    @RuntimeOnlyImageConverter() CapturedImageResult? lastImageData,

    String? errorMessage,

    /// Warning message (non-fatal, informational)
    String? warningMessage,

    /// Status message for progress display
    String? statusMessage,

    /// The flat panel a panel run drives; null when none is in use.
    FlatPanelView? panel,

    /// Visualization toggles
    @Default(true) bool showAduGraph,
    @Default(true) bool showExposureTimeline,
    @Default(true) bool showSkyBrightness,
    @Default(true) bool showFilterCards,
    @Default(false) bool showHistogramOverlay,
  }) = _FlatWizardState;

  factory FlatWizardState.fromJson(Map<String, dynamic> json) =>
      _$FlatWizardStateFromJson(json);
}
