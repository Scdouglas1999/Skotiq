import 'host_role.dart';
import 'temporal_flat_reference_provider.dart';
import 'equipment/camera_state_provider.dart';
import 'equipment/filter_wheel_state_provider.dart';
import 'profiles_provider.dart';
import 'logging_service_provider.dart';
import '../services/live_stacking_service.dart';

/// The live stacker of the imaging host: this process's native one, or the
/// linked host's.
final liveStackingServiceProvider = hostRoleProvider<LiveStackingService>(
  here: (ref) => LocalLiveStackingService(
    ref.read(loggingServiceProvider),
    findFlatForLight: (path, filter) => ref
        .read(temporalFlatReferenceServiceProvider)
        .referenceForLight(
          path,
          filter: filter,
          equipmentProfileId: ref.read(activeEquipmentProfileProvider)?.id,
        ),
    findDarkForLight: (path) =>
        ref.read(temporalFlatReferenceServiceProvider).findDarkForLight(path),
    findFlatForCapture: (width, height, filter) async {
      final camera = ref.read(cameraStateProvider);
      if (camera.deviceName == null && camera.deviceId == null) return null;
      final bin = camera.binning?.toLowerCase().split('x');
      return ref
          .read(temporalFlatReferenceServiceProvider)
          .referenceForCapture(
            width: width,
            height: height,
            filter:
                filter ?? ref.read(filterWheelStateProvider).currentFilterName,
            equipmentProfileId: ref.read(activeEquipmentProfileProvider)?.id,
            camera: camera.deviceName ?? camera.deviceId,
            gain: camera.gain,
            offset: camera.offset,
            binX: bin == null ? null : int.tryParse(bin.first),
            binY: bin == null ? null : int.tryParse(bin.last),
            capturedAt: DateTime.now(),
          );
    },
  ),
  linked: (ref, host) => LinkedLiveStackingService(
    ref.read(loggingServiceProvider),
    host.liveStack,
  ),
);

/// Registration and stretching run where the independent filter stacks live.
final liveStackColorRendererProvider = hostRoleProvider<LiveStackColorRenderer>(
  here: (_) => renderLocalLiveStackColor,
  linked: (_, host) => host.liveStack.renderColorPreview,
);
