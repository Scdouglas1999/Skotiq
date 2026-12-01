import 'dart:async';
import 'dart:io';

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:path/path.dart' as path;

import '../backend/skotiq_backend.dart';
import '../models/imaging/frame_files.dart';
import 'calibration/calibration_tools.dart';
import '../utils/logging_service.dart';
import '../settings/setting.dart';
import '../settings/store_settings.dart';
import '../utils/host_paths.dart';
import '../utils/async_scope.dart';

/// Sentinel object used by [CalibrationSettings.copyWith] to distinguish
/// "parameter not passed" from an explicit `null`.
const Object _sentinel = Object();

class CalibrationSettings {
  /// Whether to auto-calibrate captured light frames.
  final bool autoCalibrate;

  /// Path to a master flat file, used for every light when
  /// [autoFlatFromLibrary] is off (null = skip flat correction).
  final String? masterFlatPath;

  /// Path to a master bias file (null = skip bias correction).
  final String? masterBiasPath;

  /// Whether to auto-find darks from the dark library.
  final bool autoDarkFromLibrary;

  /// Manual dark path override (used if [autoDarkFromLibrary] is false).
  final String? manualDarkPath;

  /// Whether each light's flat is picked from the flat library by its filter
  /// (exact name), its capture tuple and its binning. No matching flat means
  /// no flat, never another filter's.
  final bool autoFlatFromLibrary;

  /// True while a remote controller is loading the imaging host's snapshot.
  /// Local/host settings are fed by the Drift stream and never use this flag.
  final bool isLoading;

  /// The last remote snapshot error. Keeping it in the state prevents a
  /// disconnected phone from presenting default values as the host's truth.
  final Object? loadError;

  const CalibrationSettings({
    this.autoCalibrate = false,
    this.masterFlatPath,
    this.masterBiasPath,
    this.autoDarkFromLibrary = true,
    this.manualDarkPath,
    this.autoFlatFromLibrary = true,
    this.isLoading = false,
    this.loadError,
  });

  /// Returns a copy with the given fields replaced.
  ///
  /// For nullable String fields, pass an empty string to explicitly clear them.
  CalibrationSettings copyWith({
    bool? autoCalibrate,
    Object? masterFlatPath = _sentinel,
    Object? masterBiasPath = _sentinel,
    bool? autoDarkFromLibrary,
    Object? manualDarkPath = _sentinel,
    bool? autoFlatFromLibrary,
    bool? isLoading,
    Object? loadError = _sentinel,
  }) {
    return CalibrationSettings(
      autoCalibrate: autoCalibrate ?? this.autoCalibrate,
      masterFlatPath: masterFlatPath == _sentinel
          ? this.masterFlatPath
          : masterFlatPath as String?,
      masterBiasPath: masterBiasPath == _sentinel
          ? this.masterBiasPath
          : masterBiasPath as String?,
      autoDarkFromLibrary: autoDarkFromLibrary ?? this.autoDarkFromLibrary,
      manualDarkPath: manualDarkPath == _sentinel
          ? this.manualDarkPath
          : manualDarkPath as String?,
      autoFlatFromLibrary: autoFlatFromLibrary ?? this.autoFlatFromLibrary,
      isLoading: isLoading ?? this.isLoading,
      loadError: loadError == _sentinel ? this.loadError : loadError,
    );
  }

  /// What the stored [rows] hold.
  factory CalibrationSettings.fromRows(Map<String, String> rows) =>
      CalibrationField.all.fold(
        const CalibrationSettings(),
        (settings, field) => field._stored(settings, rows),
      );

  /// The snapshot `GET /api/calibration/settings` returns.
  Map<String, dynamic> toRemoteJson() => {
    for (final field in CalibrationField.all) field.wire: field._read(this),
  };

  /// Strictly decode the complete host snapshot returned by
  /// `GET /api/calibration/settings`.
  factory CalibrationSettings.fromRemoteJson(Map<String, dynamic> json) =>
      CalibrationField.all.fold(
        const CalibrationSettings(),
        (settings, field) => field._fromSnapshot(settings, json),
      );
}

/// One calibration setting: its stored row, its name on the host's
/// calibration route (`/api/calibration/settings`), and its field of
/// [CalibrationSettings].
final class CalibrationField<T> {
  const CalibrationField._(
    this.wire,
    this.setting,
    this._read,
    this._write, {
    this.isPath = false,
    this.requiredInSnapshot = false,
  });

  final String wire;
  final Setting<T> setting;
  final T Function(CalibrationSettings settings) _read;
  final CalibrationSettings Function(CalibrationSettings settings, T value)
  _write;

  /// A master file on the imaging host: text or null on the wire, blank
  /// meaning none.
  final bool isPath;

  /// A host snapshot without it is malformed. Otherwise a host from before
  /// the setting stores none, which reads as its default.
  final bool requiredInSnapshot;

  static final autoCalibrate = CalibrationField<bool>._(
    'autoCalibrate',
    StoreSettings.calibrationAutoCalibrate,
    (s) => s.autoCalibrate,
    (s, v) => s.copyWith(autoCalibrate: v),
    requiredInSnapshot: true,
  );
  static final masterFlatPath = CalibrationField<String?>._(
    'masterFlatPath',
    StoreSettings.calibrationMasterFlatPath,
    (s) => s.masterFlatPath,
    (s, v) => s.copyWith(masterFlatPath: v),
    isPath: true,
  );
  static final masterBiasPath = CalibrationField<String?>._(
    'masterBiasPath',
    StoreSettings.calibrationMasterBiasPath,
    (s) => s.masterBiasPath,
    (s, v) => s.copyWith(masterBiasPath: v),
    isPath: true,
  );
  static final autoDarkFromLibrary = CalibrationField<bool>._(
    'autoDarkFromLibrary',
    StoreSettings.calibrationAutoDarkFromLibrary,
    (s) => s.autoDarkFromLibrary,
    (s, v) => s.copyWith(autoDarkFromLibrary: v),
    requiredInSnapshot: true,
  );
  static final manualDarkPath = CalibrationField<String?>._(
    'manualDarkPath',
    StoreSettings.calibrationManualDarkPath,
    (s) => s.manualDarkPath,
    (s, v) => s.copyWith(manualDarkPath: v),
    isPath: true,
  );
  static final autoFlatFromLibrary = CalibrationField<bool>._(
    'autoFlatFromLibrary',
    StoreSettings.calibrationAutoFlatFromLibrary,
    (s) => s.autoFlatFromLibrary,
    (s, v) => s.copyWith(autoFlatFromLibrary: v),
  );

  /// In the order the host snapshot lists them.
  static final List<CalibrationField<Object?>> all = [
    autoCalibrate,
    masterFlatPath,
    masterBiasPath,
    autoDarkFromLibrary,
    manualDarkPath,
    autoFlatFromLibrary,
  ];

  /// [settings] with this field set to [value].
  CalibrationSettings withValue(CalibrationSettings settings, T value) =>
      _write(settings, value);

  CalibrationSettings _stored(
    CalibrationSettings settings,
    Map<String, String> rows,
  ) => _write(settings, setting.valueIn(rows));

  CalibrationSettings _fromSnapshot(
    CalibrationSettings settings,
    Map<String, dynamic> json,
  ) {
    final value = json[wire];
    if (isPath) {
      if (value == null) return _write(settings, null as T);
      if (value is! String) {
        throw FormatException('Malformed calibration path "$wire"');
      }
      final trimmed = value.trim();
      return _write(settings, (trimmed.isEmpty ? null : trimmed) as T);
    }
    if (value == null && !requiredInSnapshot) {
      return _write(settings, setting.fallback);
    }
    if (value is! T) {
      throw const FormatException(
        'Malformed calibration settings from imaging host',
      );
    }
    return _write(settings, value);
  }
}

class CalibrationResult {
  final String outputPath;

  final bool darkApplied;

  final bool flatApplied;

  final bool biasApplied;

  final String? darkUsed;

  final String? flatUsed;

  final String? biasUsed;

  const CalibrationResult({
    required this.outputPath,
    required this.darkApplied,
    required this.flatApplied,
    required this.biasApplied,
    this.darkUsed,
    this.flatUsed,
    this.biasUsed,
  });
}

/// Service for calibrating captured astrophotography images.
///
/// Matches darks and flats in the imaging host's libraries and runs the
/// native calibration (dark subtraction, flat division, bias correction)
/// where the rig is, through [CalibrationTools].
class CalibrationService {
  final AsyncScope<SkotiqBackend> _host;
  final LoggingService _logger;
  final CalibrationTools _tools;

  /// [host] says whether the backend this service calibrates through still
  /// answers for the app.
  CalibrationService({
    required AsyncScope<SkotiqBackend> host,
    required LoggingService logger,
    required CalibrationTools tools,
  }) : _host = host,
       _logger = logger,
       _tools = tools;

  /// The library flat for a light of [filter], or null, with a log line.
  Future<String?> _matchFlat({
    required String? filter,
    required int? gain,
    required int? offset,
    required int binX,
    required int binY,
    required double? temperature,
  }) async {
    final matched = await _tools.matchFlat(
      filter: filter,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      temperature: temperature,
    );
    _host.ensureCurrent('calibration was in progress');
    final label = filter == null || filter.trim().isEmpty
        ? 'no filter'
        : 'filter "${filter.trim()}"';
    _logger.info(
      matched == null
          ? 'No library flat for $label; the light gets no flat'
          : 'Library flat for $label: $matched',
      source: 'CalibrationService',
    );
    return matched;
  }

  /// Calibrate a light frame file using the provided settings.
  ///
  /// If [settings.autoDarkFromLibrary] is true, the best-matching dark
  /// will be found from the dark library based on the light frame's
  /// exposure parameters.
  ///
  /// The calibrated image is saved to [outputPath]. When [outputPath] is
  /// null, a sibling `*_cal` file is written and the original light is left
  /// as it is. A `.uncal` copy is kept only when the calibrated file replaces
  /// the light itself.
  Future<CalibrationResult> calibrateFile({
    required String lightPath,
    required CalibrationSettings settings,
    String? outputPath,
    double? exposureTime,
    int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? sensorTemperature,
    String? filter,
  }) async {
    _host.ensureCurrent('calibration was in progress');
    _logger.info('Calibrating: $lightPath', source: 'CalibrationService');

    final backend = _host.value;
    final filesAreHere = _tools.filesAreHere;

    // A manual override always wins; the library match runs only when no
    // manual dark was supplied.
    String? darkPath = settings.manualDarkPath;
    if (settings.autoDarkFromLibrary &&
        darkPath == null &&
        exposureTime != null) {
      final matched = await _tools.matchDark(
        exposureTime: exposureTime,
        gain: gain,
        offset: offset,
        binX: binX,
        binY: binY,
        temperature: sensorTemperature,
      );
      _host.ensureCurrent('calibration was in progress');
      if (matched != null) darkPath = matched;
    }

    final flatPath = settings.autoFlatFromLibrary
        ? await _matchFlat(
            filter: filter,
            gain: gain,
            offset: offset,
            binX: binX,
            binY: binY,
            temperature: sensorTemperature,
          )
        : settings.masterFlatPath;
    final biasPath = settings.masterBiasPath;

    if (darkPath == null && flatPath == null && biasPath == null) {
      throw StateError(
        'No calibration frames available. '
        'Provide a dark, flat, or bias frame.',
      );
    }

    // A linked host's paths are checked by the host's calibrate route.
    if (filesAreHere) {
      _host.ensureCurrent('calibration was in progress');
      if (darkPath != null && !File(darkPath).existsSync()) {
        throw FileSystemException('Dark frame file not found', darkPath);
      }
      if (flatPath != null && !File(flatPath).existsSync()) {
        throw FileSystemException('Flat frame file not found', flatPath);
      }
      if (biasPath != null && !File(biasPath).existsSync()) {
        throw FileSystemException('Bias frame file not found', biasPath);
      }
    }

    // A linked host's light path is in the host's path style; the `_cal`
    // sibling is derived in that style too.
    final effectiveOutputPath =
        outputPath ??
        _generateCalOutputPath(
          lightPath,
          filesAreHere ? path.context : hostPathContext(lightPath),
        );

    if (filesAreHere) {
      final outDir = Directory(path.dirname(effectiveOutputPath));
      if (!outDir.existsSync()) {
        outDir.createSync(recursive: true);
      }

      // If overwriting in place, back up original
      if (path.equals(effectiveOutputPath, lightPath)) {
        final backupPath = '$lightPath.uncal';
        if (!File(backupPath).existsSync()) {
          await File(lightPath).copy(backupPath);
          _host.ensureCurrent('calibration was in progress');
          _logger.info(
            'Backed up original to: $backupPath',
            source: 'CalibrationService',
          );
        }
      }
    }

    _host.ensureCurrent('calibration was in progress');
    await backend.calibrateImageFile(
      lightPath: lightPath,
      darkPath: darkPath,
      flatPath: flatPath,
      biasPath: biasPath,
      outputPath: effectiveOutputPath,
    );
    _host.ensureCurrent('calibration was in progress');

    _logger.info(
      'Calibration complete: $effectiveOutputPath '
      '(dark=${darkPath != null}, flat=${flatPath != null}, '
      'bias=${biasPath != null})',
      source: 'CalibrationService',
    );

    return CalibrationResult(
      outputPath: effectiveOutputPath,
      darkApplied: darkPath != null,
      flatApplied: flatPath != null,
      biasApplied: biasPath != null,
      darkUsed: darkPath,
      flatUsed: flatPath,
      biasUsed: biasPath,
    );
  }

  /// The single-plane light at [lightPath] calibrated with the masters at
  /// these paths, as 16-bit pixels, by the same rule as [calibrateFile]. A
  /// null path skips that correction. The result states the output pedestal
  /// its samples carry.
  Future<bridge.ApiCalibratedPixels> calibrateData({
    required String lightPath,
    String? darkPath,
    String? flatPath,
    String? biasPath,
  }) {
    return _tools.calibratedPixels(
      lightPath: lightPath,
      darkPath: darkPath,
      flatPath: flatPath,
      biasPath: biasPath,
    );
  }

  /// Generate a calibrated output path from a light frame path.
  ///
  /// Adds "_cal" suffix before the extension:
  ///   "image_001.fits" -> "image_001_cal.fits"
  /// The calibrated copy keeps the light's format; a camera raw light, which
  /// Skotiq cannot write, gets a FITS copy.
  String _generateCalOutputPath(String lightPath, path.Context paths) {
    final dir = paths.dirname(lightPath);
    final ext = FrameFiles.isCameraRaw(lightPath)
        ? '.${FrameFiles.fits.first}'
        : paths.extension(lightPath);
    final baseName = paths.basenameWithoutExtension(lightPath);
    return paths.join(dir, '${baseName}_cal$ext');
  }
}
