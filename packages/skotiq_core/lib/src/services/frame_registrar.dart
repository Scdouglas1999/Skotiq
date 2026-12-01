import '../database/rows/frame_row.dart';
import '../models/imaging/imaging_models.dart' show FrameType;
import '../utils/logging_service.dart';
import 'dark_library_service.dart';

/// What a saved frame's row brings with it once it is written, for a manual
/// frame and a run's frame alike: a dark or bias joins the dark library.
class FrameRegistrar {
  const FrameRegistrar({
    required DarkLibraryService darkLibrary,
    required LoggingService logger,
  }) : _darkLibrary = darkLibrary,
       _logger = logger;

  final DarkLibraryService _darkLibrary;
  final LoggingService _logger;

  /// Whether a frame of [type] joins the dark library.
  static bool joinsDarkLibrary(FrameType type) =>
      type == FrameType.dark || type == FrameType.bias;

  /// File [row]'s frame in the dark library when it is a dark or bias. The
  /// file must be on this machine. A failure is logged; the row stays.
  Future<void> fileCalibrationFrame(
    FrameRow row, {
    required String source,
  }) async {
    if (!joinsDarkLibrary(row.frameType)) return;
    try {
      await _darkLibrary.addDarkFrame(
        filePath: row.filePath,
        exposureTime: row.exposureDuration,
        frameType: row.frameType.record,
        temperature: row.sensorTemp,
        gain: row.gain,
        offset: row.offset,
        binX: row.binX ?? 1,
        binY: row.binY ?? 1,
      );
    } catch (e) {
      _logger.warning(
        'Recorded ${row.frameType.record} frame ${row.filePath} but could not '
        'add it to the dark library: $e',
        source: source,
      );
    }
  }
}
