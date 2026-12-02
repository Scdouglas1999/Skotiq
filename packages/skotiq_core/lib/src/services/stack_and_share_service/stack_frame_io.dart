part of '../stack_and_share_service.dart';

extension _StackFrameIo on StackAndShareService {
  /// The build's groups for [selection]: the lights that calibrate alike,
  /// each group with its masters. With no [context] every light is one group
  /// with no calibration.
  ///
  /// Each light gets the dark the dark library matches to its exposure, gain,
  /// offset, binning and temperature, used the way a Darkroom build uses one
  /// (a dark of another exposure is scaled with the bias, or left out when
  /// there is none), and the Settings master flat and bias. A light with no
  /// matching dark is calibrated without one rather than dropped, since the
  /// selector already decided it belongs in the stack.
  Future<List<Map<String, dynamic>>> _calibrationGroups(
    StackSelectionSummary selection,
    _CalibrationContext? context,
  ) async {
    final byCalibration = <String, List<StackedFrameSelection>>{};
    final calibrationOf = <String, Map<String, dynamic>>{};
    for (final frame in selection.selected) {
      final calibration = context == null
          ? <String, dynamic>{}
          : await _calibrationOf(frame, context);
      _ensureSameHost();
      final key = [
        for (final kind in const [
          'dark',
          'scaleDark',
          'darkTemperatureToleranceC',
          'flat',
          'bias',
        ])
          '${calibration[kind]}',
      ].join('\u0000');
      calibrationOf[key] = calibration;
      byCalibration.putIfAbsent(key, () => []).add(frame);
    }
    return [
      for (final (index, entry) in byCalibration.entries.indexed)
        {
          'label': switch (calibrationOf[entry.key]!['dark']) {
            final String dark => 'Group ${index + 1}, dark ${p.basename(dark)}',
            _ => 'Group ${index + 1}, no dark',
          },
          'calibration': calibrationOf[entry.key],
          'lights': [
            for (final frame in entry.value)
              {'path': frame.filePath, 'exposureSec': frame.exposureSecs},
          ],
        },
    ];
  }

  Future<Map<String, dynamic>> _calibrationOf(
    StackedFrameSelection frame,
    _CalibrationContext context,
  ) async {
    final meta = await _imagesDaoOf().getImageById(frame.imageId);
    _ensureSameHost();
    final match = meta == null
        ? null
        : await _darkLibraryOf().findMatchingDark(
            exposureTime: meta.exposureDuration,
            gain: meta.gain,
            offset: meta.offset,
            binX: meta.binX,
            binY: meta.binY,
            temperature: meta.sensorTemp,
            tolerances: context.tolerances,
          );
    final darkAndBias = lightDarkAndBias(
      dark: match == null ? null : darkLibraryRecord(match),
      biasPath: context.biasPath,
      exposureSeconds: meta?.exposureDuration ?? frame.exposureSecs,
    );
    return {
      if (darkAndBias.darkPath case final String dark) 'dark': dark,
      if (darkAndBias.scaleDark) 'scaleDark': true,
      if (darkAndBias.darkPath != null)
        'darkTemperatureToleranceC': context.tolerances.temperatureC,
      if (context.flatPath case final String flat) 'flat': flat,
      if (darkAndBias.biasPath case final String bias) 'bias': bias,
      'cosmeticCorrection': true,
    };
  }

  /// The run's shared calibration inputs: the dark-match tolerances and the
  /// Settings master flat / bias, checked to exist once per run.
  _CalibrationContext _buildCalibrationContext() {
    final settings = _calibrationSettings();
    String? existing(String? path, String label) {
      if (path == null || path.isEmpty) return null;
      if (!File(path).existsSync()) {
        throw FileSystemException('Master $label file not found', path);
      }
      return path;
    }

    return _CalibrationContext(
      tolerances: _darkMatchTolerances(),
      flatPath: existing(settings.masterFlatPath, 'flat'),
      biasPath: existing(settings.masterBiasPath, 'bias'),
    );
  }

  /// The built master as 16-bit samples, channel-interleaved: one plane for a
  /// mono master, three for a color one.
  Future<StackedRawResult> _readMaster(String path) async {
    final read = await _engine.readLinearFrame(path);
    final pixels = read.width * read.height;
    final channels = pixels == 0 ? 0 : read.linearData.length ~/ pixels;
    if ((channels != 1 && channels != 3) ||
        read.linearData.length != pixels * channels) {
      throw StateError(
        'The built master holds ${read.linearData.length} samples for a '
        '${read.width}x${read.height} frame; only a mono or an RGB master '
        'can be shown and saved.',
      );
    }
    final data = Uint16List(read.linearData.length);
    for (var i = 0; i < data.length; i++) {
      final v = read.linearData[i];
      data[i] = v.isFinite ? v.round().clamp(0, 65535) : 0;
    }
    return StackedRawResult(
      width: read.width,
      height: read.height,
      channels: channels,
      data: data,
    );
  }
}
