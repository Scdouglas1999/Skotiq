import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import '../../models/defect_map.dart';
import '../../backend/remote_host.dart';

/// The defect-map / bad-pixel cosmetic correction pipeline of the imaging
/// host: this process's native one ([LocalDefectMapService]) or the linked
/// host's ([LinkedDefectMapService]), chosen once by `defectMapServiceProvider`.
///
/// The dark frames and the on-disk defect map live where the rig is, so a
/// client asks its host; asking its own library would inspect a different
/// process.
abstract interface class DefectMapService {
  /// Minimum dark frame count the bridge requires before it will run
  /// the defect detection. Mirrored from the Rust constant.
  static const int minRequiredDarkFrames = 5;

  /// Build a defect map for `cameraId` from the supplied dark / bias frame
  /// paths. At least [minRequiredDarkFrames] frames are required for the
  /// consistency check; supplying fewer is an error.
  ///
  /// On a linked client the supplied paths are host paths; when the caller
  /// instead picked a host directory (the host's dark frames are not
  /// enumerable here), it passes [darkFramesDirectory] and the host
  /// enumerates the FITS/XISF darks itself.
  Future<DefectMapStatus> build({
    required String cameraId,
    required List<String> darkFramePaths,
    required double sensorTemperatureCelsius,
    String? darkFramesDirectory,
  });

  /// Turn correction of `cameraId`'s lights during capture on, with the map
  /// stored for this sensor size and temperature and the given strategy, or
  /// off. The status reports the change and the sequencer applies it from the
  /// next exposure; enabling fails when no map is stored.
  Future<void> applyToSequencer({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
    required bool enabled,
    required DefectMapMethod method,
    required DefectMapKernelSize kernel,
    required bool saveOriginal,
  });

  /// Remove the stored defect map for `cameraId` at the sensor size and
  /// temperature bucket implied by the inputs. Correction with that map, if
  /// on, stops from the next exposure.
  Future<void> clear({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
  });

  /// The status of the stored defect map, or null if no map has been built
  /// yet for the supplied camera/size/bucket.
  Future<DefectMapStatus?> getStatus({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
  });
}

/// This process's defect maps, through the native bridge.
class LocalDefectMapService implements DefectMapService {
  const LocalDefectMapService();

  @override
  Future<DefectMapStatus> build({
    required String cameraId,
    required List<String> darkFramePaths,
    required double sensorTemperatureCelsius,
    String? darkFramesDirectory,
  }) async {
    final result = await bridge.apiDefectMapBuild(
      cameraId: cameraId,
      darkFramePaths: darkFramePaths,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
    );
    return _fromBridge(result);
  }

  @override
  Future<void> applyToSequencer({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
    required bool enabled,
    required DefectMapMethod method,
    required DefectMapKernelSize kernel,
    required bool saveOriginal,
  }) {
    return bridge.apiDefectMapSetCorrection(
      cameraId: cameraId,
      width: width,
      height: height,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
      enabled: enabled,
      method: method.wireValue,
      kernelDiameter: kernel.diameter,
      saveOriginal: saveOriginal,
    );
  }

  @override
  Future<void> clear({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
  }) {
    return bridge.apiDefectMapClear(
      cameraId: cameraId,
      width: width,
      height: height,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
    );
  }

  @override
  Future<DefectMapStatus?> getStatus({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
  }) async {
    final raw = await bridge.apiDefectMapGetStatus(
      cameraId: cameraId,
      width: width,
      height: height,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
    );
    if (raw == null) return null;
    return _fromBridge(raw);
  }

  DefectMapStatus _fromBridge(bridge.ApiDefectMapStatus s) => DefectMapStatus(
    cameraId: s.cameraId,
    width: s.width,
    height: s.height,
    temperatureBucket: DefectMapTemperatureBucket(
      s.temperatureBucketDecicelsius,
    ),
    defectivePixelCount: s.defectivePixelCount,
    lastRebuiltUnixSeconds: s.lastRebuiltUnixSeconds,
    applyDuringCapture: s.applyDuringCapture,
    storedOnDisk: s.storedOnDisk,
  );
}

/// The linked host's defect maps, over `/api/calibration/defect-maps/*`.
class LinkedDefectMapService implements DefectMapService {
  const LinkedDefectMapService(this._host);

  final HostCalibrationTools _host;

  @override
  Future<DefectMapStatus> build({
    required String cameraId,
    required List<String> darkFramePaths,
    required double sensorTemperatureCelsius,
    String? darkFramesDirectory,
  }) {
    return _host.buildDefectMap(
      cameraId: cameraId,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
      darkFramePaths: darkFramePaths.isEmpty ? null : darkFramePaths,
      darkFramesDirectory: darkFramesDirectory,
    );
  }

  @override
  Future<void> applyToSequencer({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
    required bool enabled,
    required DefectMapMethod method,
    required DefectMapKernelSize kernel,
    required bool saveOriginal,
  }) {
    return _host.applyDefectMapToSequencer(
      cameraId: cameraId,
      width: width,
      height: height,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
      enabled: enabled,
      method: method,
      kernel: kernel,
      saveOriginal: saveOriginal,
    );
  }

  @override
  Future<void> clear({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
  }) {
    return _host.clearDefectMap(
      cameraId: cameraId,
      width: width,
      height: height,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
    );
  }

  @override
  Future<DefectMapStatus?> getStatus({
    required String cameraId,
    required int width,
    required int height,
    required double sensorTemperatureCelsius,
  }) {
    return _host.getDefectMapStatus(
      cameraId: cameraId,
      width: width,
      height: height,
      sensorTemperatureCelsius: sensorTemperatureCelsius,
    );
  }
}
