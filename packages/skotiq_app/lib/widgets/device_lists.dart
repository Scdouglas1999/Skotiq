// Choice lists that come from what the connected device reports: binning
// factors from the camera, jog steps from the focuser, the cooler's setpoint
// range. Each falls back to the app's own list only while the device has not
// said; a value already chosen that the device does not offer stays listed so
// it can be seen and changed, never silently swapped.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

/// The binning factors offered while the camera has not reported its own.
const List<int> kFallbackBinFactors = <int>[1, 2, 3, 4];

/// The camera's own binning factors per axis, or null while they are not
/// known (no capabilities, or a range no camera has).
({List<int> x, List<int> y})? cameraBinAxes(CameraCapabilities? caps) {
  if (caps == null) return null;
  if (!caps.canBin) return (x: const <int>[1], y: const <int>[1]);
  final maxX = caps.maxBinX;
  final maxY = caps.maxBinY;
  if (maxX < 1 || maxY < 1 || maxX > 8 || maxY > 8) return null;
  return (
    x: <int>[for (var n = 1; n <= maxX; n++) n],
    y: <int>[for (var n = 1; n <= maxY; n++) n],
  );
}

/// The N×N factors [caps] allows, or null while they are not known.
List<int>? cameraSquareBinFactors(CameraCapabilities? caps) {
  final axes = cameraBinAxes(caps);
  if (axes == null) return null;
  final max = axes.x.length < axes.y.length ? axes.x.length : axes.y.length;
  return <int>[for (var n = 1; n <= max; n++) n];
}

/// The capabilities of [deviceId] while it is the connected camera; null
/// otherwise, so a profile edited away from the rig keeps the full list.
final connectedCameraCapabilitiesProvider =
    Provider.family<CameraCapabilities?, String?>((ref, deviceId) {
  if (deviceId == null || deviceId.isEmpty) return null;
  final connected = ref.watch(
    cameraStateProvider.select(
      (s) =>
          s.deviceId == deviceId &&
          s.connectionState == DeviceConnectionState.connected,
    ),
  );
  if (!connected) return null;
  return ref.watch(cameraCapabilitiesProvider(deviceId)).valueOrNull;
});

/// [reported] when known, else [fallback]; with [current] added at its place
/// when the list does not hold it.
List<int> withCurrent(List<int>? reported, int? current,
    {List<int> fallback = kFallbackBinFactors}) {
  final list = reported ?? fallback;
  if (current == null || list.contains(current)) return list;
  return <int>[...list, current]..sort();
}

/// The focuser jog steps, smallest first. Tonight's jog buttons and the
/// Imaging step-size choice both use it.
const List<int> kFocuserJogSteps = <int>[10, 50, 100, 500];

/// [kFocuserJogSteps] without the steps a focuser reporting [maxIncrement]
/// refuses in one move. An unknown increment (0 or less) keeps them all; a
/// focuser that cannot take even the smallest gets its own largest move.
List<int> focuserJogSteps(int? maxIncrement) {
  if (maxIncrement == null || maxIncrement <= 0) return kFocuserJogSteps;
  final steps = [
    for (final step in kFocuserJogSteps)
      if (step <= maxIncrement) step,
  ];
  return steps.isEmpty ? <int>[maxIncrement] : steps;
}

/// "50 µm" for [steps] of a focuser whose step is [micronsPerStep], or null
/// when the focuser does not say.
String? focuserStepsInMicrons(int steps, double? micronsPerStep) {
  if (micronsPerStep == null ||
      !micronsPerStep.isFinite ||
      micronsPerStep <= 0) {
    return null;
  }
  final microns = steps.abs() * micronsPerStep;
  final text = microns >= 100 || microns == microns.roundToDouble()
      ? microns.round().toString()
      : microns.toStringAsFixed(1);
  return '$text µm';
}

/// What the connected focuser reports, or null while unknown.
final connectedFocuserCapabilitiesProvider =
    Provider<FocuserCapabilities?>((ref) {
  final focuser = ref.watch(
    focuserStateProvider.select(
      (s) => s.connectionState == DeviceConnectionState.connected
          ? s.deviceId
          : null,
    ),
  );
  if (focuser == null || focuser.isEmpty) return null;
  return ref.watch(equipmentFocuserCapabilitiesProvider(focuser)).valueOrNull;
});

/// The cooler setpoint range the camera reports, or null when it reports
/// none or one with its ends the wrong way round.
({double min, double max})? coolerSetpointRange(CameraCapabilities? caps) {
  final min = caps?.coolerMinTempC;
  final max = caps?.coolerMaxTempC;
  if (min == null || max == null || !min.isFinite || !max.isFinite) {
    return null;
  }
  if (min >= max) return null;
  return (min: min, max: max);
}
