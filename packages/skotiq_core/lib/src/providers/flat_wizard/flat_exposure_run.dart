// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

part of '../flat_wizard_provider.dart';

/// A filter whose flat exposure is searched: its name and the wheel slot
/// that holds it, or null when the wheel stays where it is.
typedef FlatExposureFilter = ({String filter, int? wheelPosition});

/// Why [FlatExposureRun.searchExposures] stopped.
enum FlatSearchStop {
  /// The rig is busy with something else; nothing moved.
  refused,

  /// Every filter was searched; some searches may have failed.
  finished,
  canceled,

  /// The camera timed out or its state is unknown: no further exposure.
  halted,

  /// The wheel did not reach a filter.
  wheelFailed,

  /// The caller's setup changed between filters.
  setupChanged,
}

class FlatSearchOutcome {
  final FlatSearchStop stop;

  /// The filter the run stopped at, for [FlatSearchStop.wheelFailed].
  final String? filter;

  /// What went wrong, or what holds the rig for [FlatSearchStop.refused].
  final String? error;

  const FlatSearchOutcome(this.stop, {this.filter, this.error});
}

/// The flat exposure search without frames: what the Sequencer's flat
/// exposure tool runs to put exposures into a sequence.
extension FlatExposureRun on FlatWizardNotifier {
  /// Find each filter's exposure in turn: move the wheel, check
  /// [setupUnchanged], search. A search that does not converge moves on to the
  /// next filter. The search holds the rig like a flat run: it is refused
  /// while something else holds it, and [requestCancel] stops it.
  Future<FlatSearchOutcome> searchExposures({
    required String cameraId,
    required List<FlatExposureFilter> filters,
    required FlatCaptureConfig config,
    required double targetAdu,
    required double tolerance,
    required double minExposure,
    required double maxExposure,
    required FlatCancelToken cancelToken,
    required bool Function() setupUnchanged,
    required void Function(int index, FlatSearchProgress progress) onProgress,
    required void Function(FlatResult result) onResult,
  }) async {
    final blocked = startBlockReason;
    if (blocked != null) {
      return FlatSearchOutcome(FlatSearchStop.refused, error: blocked);
    }
    _running = true;
    _cancelToken = cancelToken;
    try {
      return await _searchEach(
        service: _flatService(state.globalSettings),
        cameraId: cameraId,
        filters: filters,
        config: config,
        targetAdu: targetAdu,
        tolerance: tolerance,
        minExposure: minExposure,
        maxExposure: maxExposure,
        cancelToken: cancelToken,
        setupUnchanged: setupUnchanged,
        onProgress: onProgress,
        onResult: onResult,
      );
    } finally {
      _running = false;
      if (identical(_cancelToken, cancelToken)) _cancelToken = null;
    }
  }

  Future<FlatSearchOutcome> _searchEach({
    required FlatWizardService service,
    required String cameraId,
    required List<FlatExposureFilter> filters,
    required FlatCaptureConfig config,
    required double targetAdu,
    required double tolerance,
    required double minExposure,
    required double maxExposure,
    required FlatCancelToken cancelToken,
    required bool Function() setupUnchanged,
    required void Function(int index, FlatSearchProgress progress) onProgress,
    required void Function(FlatResult result) onResult,
  }) async {
    for (var i = 0; i < filters.length; i++) {
      if (cancelToken.isCancelled) {
        return const FlatSearchOutcome(FlatSearchStop.canceled);
      }
      final (:filter, :wheelPosition) = filters[i];
      if (wheelPosition != null) {
        final moveError = await moveFilterWheelAndWait(
          wheelPosition,
          cancelToken,
        );
        if (cancelToken.isCancelled) {
          return const FlatSearchOutcome(FlatSearchStop.canceled);
        }
        if (moveError != null) {
          return FlatSearchOutcome(
            FlatSearchStop.wheelFailed,
            filter: filter,
            error: moveError,
          );
        }
      }
      if (!setupUnchanged()) {
        return const FlatSearchOutcome(FlatSearchStop.setupChanged);
      }
      final result = await service.searchExposure(
        deviceId: cameraId,
        filter: filter,
        config: config,
        targetAdu: targetAdu,
        tolerance: tolerance,
        minExposure: minExposure,
        maxExposure: maxExposure,
        light: const SteadyFlatLight(),
        cancelToken: cancelToken,
        onProgress: (progress) => onProgress(i, progress),
      );
      if (result.cancelled || cancelToken.isCancelled) {
        return const FlatSearchOutcome(FlatSearchStop.canceled);
      }
      onResult(result);
      if (result.haltRun) return const FlatSearchOutcome(FlatSearchStop.halted);
    }
    return const FlatSearchOutcome(FlatSearchStop.finished);
  }

  FlatWizardService _flatService(FlatWizardGlobalSettings settings) =>
      FlatWizardService.fromSettings(
        ref.read(backendProvider),
        settings,
        calibrationAttempts:
            ref
                .read(appSettingsProvider)
                .valueOrNull
                ?.flatCalibrationAttempts ??
            20,
      );
}
