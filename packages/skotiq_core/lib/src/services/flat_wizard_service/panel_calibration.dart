part of '../flat_wizard_service.dart';

/// Panel flats: hold one short exposure and tune the panel brightness to the
/// target, moving the exposure only when brightness alone cannot get there.
extension FlatWizardPanelCalibration on FlatWizardService {
  /// Find a brightness (and, when needed, an exposure) that puts [filter]'s
  /// flat at [targetAdu].
  ///
  /// The search holds [panelExposure] and tunes the brightness between 1 and
  /// [maxBrightness], starting at [startBrightness] when one is known. When
  /// full brightness is still too dim it lengthens the exposure up to
  /// [maxExposure]; when the lowest brightness is still too bright it
  /// shortens it down to [minExposure]; when no whole brightness lands inside
  /// the tolerance it settles the exposure at the closest one. Every test
  /// exposure counts against one budget of [maxIterations].
  ///
  /// [setBrightness] lights the panel and returns once it reads ready; an
  /// error from it stops the whole run.
  Future<FlatResult> calibrateFilterWithPanel({
    required String deviceId,
    required String filter,
    int? gain,
    int? offset,
    required double targetAdu,
    required double tolerance,
    required double minExposure,
    required double maxExposure,
    required double panelExposure,
    required int maxBrightness,
    int? startBrightness,
    required Future<void> Function(int brightness) setBrightness,
    int? maxIterations,
    int binX = 1,
    int binY = 1,
    FlatCancelToken? cancelToken,
    void Function(int iteration, double exposure, double adu, int brightness)?
    onProgress,
  }) async {
    final attempts = (maxIterations ?? defaultMaxIterations).clamp(1, 100);
    final exposure = panelExposure.clamp(minExposure, maxExposure).toDouble();
    final top = math.max(1, maxBrightness);
    var brightness = (startBrightness ?? (top / 2).round()).clamp(1, top);
    // Highest brightness known to be too dim, lowest known to be too bright.
    var dimBelow = 0;
    var brightAbove = top + 1;
    final readings = <int, double>{};
    var used = 0;
    // The last brightness measured and its level, for a search that runs out
    // of attempts.
    late int lastBrightness;
    late double lastAdu;

    FlatResult stopped(FlatResult base) =>
        base.copyWith(panelBrightness: brightness);

    while (used < attempts) {
      if (cancelToken != null && cancelToken.isCancelled) {
        return stopped(_cancelledResult(filter, exposure, used));
      }
      try {
        await setBrightness(brightness);
      } on Object catch (error) {
        return FlatResult(
          filter: filter,
          exposure: exposure,
          adu: 0,
          success: false,
          iterations: used,
          haltRun: true,
          panelBrightness: brightness,
          errorMessage: '$error',
        );
      }
      used++;
      final (:adu, :outcome) = await captureTestFrame(
        deviceId: deviceId,
        exposureTime: exposure,
        gain: gain,
        offset: offset,
        filterName: filter,
        binX: binX,
        binY: binY,
        cancelToken: cancelToken,
      );
      final failure = _testFrameFailure(filter, exposure, used, adu, outcome);
      if (failure != null) {
        return stopped(
          failure.cancelled || (cancelToken != null && cancelToken.isCancelled)
              ? _cancelledResult(filter, exposure, used)
              : failure,
        );
      }
      final measured = adu!;
      readings[brightness] = measured;
      lastBrightness = brightness;
      lastAdu = measured;
      onProgress?.call(used, exposure, measured, brightness);

      final error = ((measured - targetAdu).abs() / targetAdu) * 100;
      if (error <= tolerance) {
        return FlatResult(
          filter: filter,
          exposure: exposure,
          adu: measured,
          success: true,
          iterations: used,
          panelBrightness: brightness,
          note:
              'Brightness $brightness of $top at '
              '${QuantityFormat.exposure(exposure)}.',
        );
      }
      if (measured < targetAdu) {
        dimBelow = math.max(dimBelow, brightness);
      } else {
        brightAbove = math.min(brightAbove, brightness);
      }

      if (measured < targetAdu && brightness == top) {
        return _settleExposure(
          deviceId: deviceId,
          filter: filter,
          gain: gain,
          offset: offset,
          targetAdu: targetAdu,
          tolerance: tolerance,
          minExposure: exposure,
          maxExposure: maxExposure,
          startExposure: exposure * targetAdu / math.max(1.0, measured),
          brightness: brightness,
          maxBrightness: top,
          used: used,
          attempts: attempts,
          binX: binX,
          binY: binY,
          cancelToken: cancelToken,
          onProgress: onProgress,
          limit: FlatPanelLimit.tooDim,
          heldNote:
              'Full brightness ($top) was too dim at '
              '${QuantityFormat.exposure(exposure)}',
        );
      }
      if (measured > targetAdu && brightness == 1) {
        return _settleExposure(
          deviceId: deviceId,
          filter: filter,
          gain: gain,
          offset: offset,
          targetAdu: targetAdu,
          tolerance: tolerance,
          minExposure: minExposure,
          maxExposure: exposure,
          startExposure: exposure * targetAdu / measured,
          brightness: brightness,
          maxBrightness: top,
          used: used,
          attempts: attempts,
          binX: binX,
          binY: binY,
          cancelToken: cancelToken,
          onProgress: onProgress,
          limit: FlatPanelLimit.tooBright,
          heldNote:
              'The lowest brightness (1) was too bright at '
              '${QuantityFormat.exposure(exposure)}',
        );
      }

      final next = _nextBrightness(
        brightness: brightness,
        adu: measured,
        targetAdu: targetAdu,
        readings: readings,
        dimBelow: dimBelow,
        brightAbove: brightAbove,
        top: top,
      );
      if (next == null) {
        // No whole brightness between the two closest tries: keep the
        // closer one and settle the exposure there.
        final closest = readings.entries.reduce(
          (a, b) => (a.value - targetAdu).abs() <= (b.value - targetAdu).abs()
              ? a
              : b,
        );
        brightness = closest.key;
        if (used >= attempts) break;
        try {
          await setBrightness(brightness);
        } on Object catch (error) {
          return FlatResult(
            filter: filter,
            exposure: exposure,
            adu: closest.value,
            success: false,
            iterations: used,
            haltRun: true,
            panelBrightness: brightness,
            errorMessage: '$error',
          );
        }
        return _settleExposure(
          deviceId: deviceId,
          filter: filter,
          gain: gain,
          offset: offset,
          targetAdu: targetAdu,
          tolerance: tolerance,
          minExposure: minExposure,
          maxExposure: maxExposure,
          startExposure: exposure * targetAdu / math.max(1.0, closest.value),
          brightness: brightness,
          maxBrightness: top,
          used: used,
          attempts: attempts,
          binX: binX,
          binY: binY,
          cancelToken: cancelToken,
          onProgress: onProgress,
          limit: null,
          heldNote:
              'No whole brightness step reached the target at '
              '${QuantityFormat.exposure(exposure)}',
        );
      }
      brightness = next;
    }

    return FlatResult(
      filter: filter,
      exposure: exposure,
      adu: lastAdu,
      success: false,
      iterations: used,
      panelBrightness: lastBrightness,
      errorMessage: FlatWizardService.notConvergedMessage(attempts),
    );
  }

  /// The brightness to try next: a straight line through the two closest
  /// readings when there are two, else proportional to the shortfall, kept
  /// strictly between the brightest too-dim and the dimmest too-bright tries.
  /// Null when no whole brightness is left between them.
  int? _nextBrightness({
    required int brightness,
    required double adu,
    required double targetAdu,
    required Map<int, double> readings,
    required int dimBelow,
    required int brightAbove,
    required int top,
  }) {
    final low = math.max(1, dimBelow + 1);
    final high = math.min(top, brightAbove - 1);
    if (low > high) return null;
    double estimate;
    final dim = readings[dimBelow];
    final bright = readings[brightAbove];
    if (dim != null && bright != null && bright > dim) {
      estimate =
          dimBelow +
          (targetAdu - dim) * (brightAbove - dimBelow) / (bright - dim);
    } else if (adu > 0) {
      estimate = brightness * targetAdu / adu;
    } else {
      estimate = brightness * 2.0;
    }
    final next = estimate.round().clamp(low, high);
    return next == brightness ? null : next;
  }

  /// Hold [brightness] and search the exposure, saying what was chosen or,
  /// when the exposure also runs out, which end of the panel's range failed.
  Future<FlatResult> _settleExposure({
    required String deviceId,
    required String filter,
    required int? gain,
    required int? offset,
    required double targetAdu,
    required double tolerance,
    required double minExposure,
    required double maxExposure,
    required double startExposure,
    required int brightness,
    required int maxBrightness,
    required int used,
    required int attempts,
    required int binX,
    required int binY,
    required FlatCancelToken? cancelToken,
    required void Function(
      int iteration,
      double exposure,
      double adu,
      int brightness,
    )?
    onProgress,
    required FlatPanelLimit? limit,
    required String heldNote,
  }) async {
    final remaining = attempts - used;
    if (remaining < 1) {
      return FlatResult(
        filter: filter,
        exposure: startExposure.clamp(minExposure, maxExposure).toDouble(),
        adu: 0,
        success: false,
        iterations: used,
        panelBrightness: brightness,
        errorMessage: FlatWizardService.notConvergedMessage(attempts),
      );
    }
    final result = await calibrateFilter(
      deviceId: deviceId,
      filter: filter,
      gain: gain,
      offset: offset,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      maxIterations: remaining,
      binX: binX,
      binY: binY,
      cancelToken: cancelToken,
      startExposure: startExposure,
      onProgress: (iteration, exposure, adu) =>
          onProgress?.call(used + iteration, exposure, adu, brightness),
    );
    final total = used + result.iterations;
    if (result.success) {
      return result.copyWith(
        iterations: total,
        panelBrightness: brightness,
        note:
            '$heldNote; used ${QuantityFormat.exposure(result.exposure)} '
            'at brightness $brightness.',
      );
    }
    if (result.cancelled || result.haltRun) {
      return result.copyWith(iterations: total, panelBrightness: brightness);
    }
    final atBound =
        limit != null &&
        _atExposureBound(result, limit, minExposure, maxExposure);
    if (!atBound) {
      return result.copyWith(iterations: total, panelBrightness: brightness);
    }
    final target = targetAdu.round();
    final reached = result.adu.round();
    final message = switch (limit) {
      FlatPanelLimit.tooDim =>
        'The panel is too dim: at full brightness ($maxBrightness) and the '
            '${QuantityFormat.exposure(maxExposure)} longest exposure it '
            'reached $reached of the $target ADU target. Raise the longest '
            'exposure, raise the gain, or turn the panel up on its own '
            'control.',
      FlatPanelLimit.tooBright =>
        'The panel is too bright: at the lowest brightness (1) and the '
            '${QuantityFormat.exposure(minExposure)} shortest exposure it '
            'gave $reached ADU, over the $target target. Lower the shortest '
            'exposure, or dim the panel with a diffuser or a sheet of paper.',
    };
    return result.copyWith(
      iterations: total,
      panelBrightness: brightness,
      panelLimit: limit,
      errorMessage: message,
    );
  }

  bool _atExposureBound(
    FlatResult result,
    FlatPanelLimit limit,
    double minExposure,
    double maxExposure,
  ) {
    final bound = limit == FlatPanelLimit.tooDim ? maxExposure : minExposure;
    return (result.exposure - bound).abs() <= bound * 1e-6;
  }

  FlatResult _cancelledResult(String filter, double exposure, int used) =>
      FlatResult(
        filter: filter,
        exposure: exposure,
        adu: 0,
        success: false,
        cancelled: true,
        iterations: used,
        errorMessage: 'Cancelled',
      );

  /// The result for a test frame that produced no measurement, or null when
  /// [adu] is usable.
  FlatResult? _testFrameFailure(
    String filter,
    double exposure,
    int used,
    double? adu,
    FlatFrameCapture? outcome,
  ) {
    if (outcome != null && outcome.isCancelled) {
      return _cancelledResult(filter, exposure, used);
    }
    if (outcome != null && outcome.isTimedOut) {
      return FlatResult(
        filter: filter,
        exposure: exposure,
        adu: 0,
        success: false,
        iterations: used,
        haltRun: true,
        cameraStateUnknown: !outcome.cameraQuiescent,
        errorMessage: outcome.error ?? 'Exposure timed out',
      );
    }
    if (adu == null) {
      return FlatResult(
        filter: filter,
        exposure: exposure,
        adu: 0,
        success: false,
        iterations: used,
        errorMessage: 'Failed to capture test frame',
      );
    }
    return null;
  }
}
