import '../models/imaging/imaging_models.dart' show FrameType;
import '../models/sequence/sequence_models.dart';
import 'app_settings_state.g.dart';

/// Frames between dithers an Exposure step sends to the run: its own value,
/// otherwise the app's "dither every" when dithering is on. Null or 0 is no
/// dither. The run never dithers calibration frames, whatever this says.
int? exposureDitherEvery(ExposureNode node, AppSettingsState? settings) =>
    node.ditherEvery ??
    ((settings?.ditherEnabled ?? true) ? settings?.ditherEveryFrames : null);

/// How many frames apart [node] dithers as the run executes it; null when it
/// does not dither.
///
/// A light Exposure step dithers on [exposureDitherEvery]. A Smart Exposure
/// dithers on the cadence of the filter plan it is exposing, [filter] (the
/// first plan with a cadence when [filter] is null or none of its plans),
/// counted across all its filters; it takes no app fallback, and a plan
/// without a cadence dithers after none of its frames. No other step dithers
/// by itself.
int? ditherCadenceFor(
  SequenceNode node,
  AppSettingsState? settings, {
  String? filter,
}) {
  int? positive(int? every) => every != null && every > 0 ? every : null;
  switch (node) {
    case ExposureNode(frameType: FrameType.light):
      return positive(exposureDitherEvery(node, settings));
    case SmartExposureNode(:final plans):
      final exposing = plans.where((p) => p.filterName == filter).firstOrNull;
      if (exposing != null) return positive(exposing.ditherEvery);
      return plans.map((p) => positive(p.ditherEvery)).nonNulls.firstOrNull;
    default:
      return null;
  }
}
