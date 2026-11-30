import 'package:skotiq_astro/format.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import '../../backend/network_backend.dart';
import '../../models/calibration/dark_library_match_tolerances.dart';
import '../../models/imaging/integrated_master.dart';
import '../../utils/logging_service.dart';
import '../dark_library_service.dart';
import '../flat_library_service.dart';
import 'calibration_selection.dart';

/// The imaging host's calibration libraries, as a light is calibrated: this
/// process's dark and flat libraries and native calibration
/// ([LocalCalibrationTools]), or the linked host's ([LinkedCalibrationTools]),
/// chosen once by `calibrationToolsProvider`.
abstract interface class CalibrationTools {
  /// Whether lights and masters are files of this machine. A linked host's
  /// paths are in the host's file system and path style.
  bool get filesAreHere;

  /// The path of the library dark that best matches a light with these
  /// capture parameters, or null when none matches. A null gain or offset is
  /// a camera without that control, matched to darks without it.
  Future<String?> matchDark({
    required double exposureTime,
    required int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? temperature,
  });

  /// The path of the library flat for a light of [filter] (exact name, see
  /// [liveFlatFor]) and these capture parameters, or null when none matches.
  Future<String?> matchFlat({
    required String? filter,
    required int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? temperature,
  });

  /// The single-plane light at [lightPath] calibrated with the masters at
  /// these paths, as 16-bit pixels. A null path skips that correction.
  Future<bridge.ApiCalibratedPixels> calibratedPixels({
    required String lightPath,
    String? darkPath,
    String? flatPath,
    String? biasPath,
  });
}

/// This process's dark and flat libraries and its native calibration.
class LocalCalibrationTools implements CalibrationTools {
  LocalCalibrationTools({
    required DarkLibraryService Function() darkLibrary,
    required DarkLibraryMatchTolerances Function() tolerances,
    required Future<List<FlatLibraryEntry>> Function() flats,
    required LoggingService logger,
  }) : _darkLibrary = darkLibrary,
       _tolerances = tolerances,
       _flats = flats,
       _logger = logger;

  final DarkLibraryService Function() _darkLibrary;
  final DarkLibraryMatchTolerances Function() _tolerances;
  final Future<List<FlatLibraryEntry>> Function() _flats;
  final LoggingService _logger;

  @override
  bool get filesAreHere => true;

  @override
  Future<String?> matchDark({
    required double exposureTime,
    required int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? temperature,
  }) async {
    final tolerances = _tolerances();
    final matchingDark = await _darkLibrary().findMatchingDark(
      exposureTime: exposureTime,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      temperature: temperature,
      tolerances: tolerances,
    );
    if (matchingDark == null) {
      _logger.info(
        'No matching dark found in library',
        source: 'CalibrationService',
      );
      return null;
    }
    _logger.info(
      'Auto-matched dark: ${matchingDark.calibrationPath} '
      '(exposure=${QuantityFormat.exposure(matchingDark.exposureTime, space: false)}, '
      'temp=${matchingDark.temperature}C)',
      source: 'CalibrationService',
    );
    return matchingDark.calibrationPath;
  }

  @override
  Future<String?> matchFlat({
    required String? filter,
    required int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? temperature,
  }) async {
    return liveFlatFor(
      await _flats(),
      filter: filter,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      temperature: temperature,
    )?.filePath;
  }

  @override
  Future<bridge.ApiCalibratedPixels> calibratedPixels({
    required String lightPath,
    String? darkPath,
    String? flatPath,
    String? biasPath,
  }) {
    return bridge.apiCalibratedLightPixels(
      lightPath: lightPath,
      darkPath: darkPath,
      flatPath: flatPath,
      biasPath: biasPath,
    );
  }
}

/// The linked host's libraries, over `/api/calibration/*`: the host matches
/// and hands back its own paths, which the host's calibrate route reads.
class LinkedCalibrationTools implements CalibrationTools {
  LinkedCalibrationTools(this._host, {required LoggingService logger})
    : _logger = logger;

  final HostCalibrationTools _host;
  final LoggingService _logger;

  @override
  bool get filesAreHere => false;

  @override
  Future<String?> matchDark({
    required double exposureTime,
    required int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? temperature,
  }) async {
    final matched = await _host.matchDarkFromLibrary(
      exposureTime: exposureTime,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      temperature: temperature,
    );
    _logger.info(
      matched == null
          ? 'No matching dark found in host library'
          : 'Auto-matched dark on host: $matched',
      source: 'CalibrationService',
    );
    return matched;
  }

  @override
  Future<String?> matchFlat({
    required String? filter,
    required int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? temperature,
  }) {
    return _host.matchFlatFromLibrary(
      filter: filter,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      temperature: temperature,
    );
  }

  /// In-memory calibration reads the masters in this process, which has
  /// none of the host's files.
  @override
  Future<bridge.ApiCalibratedPixels> calibratedPixels({
    required String lightPath,
    String? darkPath,
    String? flatPath,
    String? biasPath,
  }) {
    throw UnsupportedError(
      'calibrateData requires local native calibration; use calibrateFile on a linked host.',
    );
  }
}
