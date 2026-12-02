import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show apiFlatExposureCannotChange, apiFlatFirstExposure, apiFlatNextExposure;

/// The flat-exposure search the sequencer's Flat Wizard step runs
/// (`sequencer/src/flat_wizard/search.rs`), for the flat-wizard screen and the
/// headless flat-wizard handlers.
abstract interface class FlatExposureSteps {
  /// The first test exposure for a search between [minSecs] and [maxSecs].
  double firstExposure({required double minSecs, required double maxSecs});

  /// The next test exposure after [currentSecs] measured [adu] against
  /// [targetAdu], kept inside [minSecs]..[maxSecs].
  double nextExposure({
    required double currentSecs,
    required double adu,
    required double targetAdu,
    required double minSecs,
    required double maxSecs,
  });

  /// Whether [nextSecs] is no change from [currentSecs]: the search is at a
  /// limit of its range.
  bool cannotChange({required double currentSecs, required double nextSecs});
}

/// The search in this process's native library.
final class NativeFlatExposureSteps implements FlatExposureSteps {
  const NativeFlatExposureSteps();

  @override
  double firstExposure({required double minSecs, required double maxSecs}) =>
      apiFlatFirstExposure(minSecs: minSecs, maxSecs: maxSecs);

  @override
  double nextExposure({
    required double currentSecs,
    required double adu,
    required double targetAdu,
    required double minSecs,
    required double maxSecs,
  }) => apiFlatNextExposure(
    currentSecs: currentSecs,
    adu: adu,
    targetAdu: targetAdu,
    minSecs: minSecs,
    maxSecs: maxSecs,
  );

  @override
  bool cannotChange({required double currentSecs, required double nextSecs}) =>
      apiFlatExposureCannotChange(currentSecs: currentSecs, nextSecs: nextSecs);
}

/// The exposure search the flat wizard steps by.
final flatExposureStepsProvider = Provider<FlatExposureSteps>(
  (_) => const NativeFlatExposureSteps(),
);
