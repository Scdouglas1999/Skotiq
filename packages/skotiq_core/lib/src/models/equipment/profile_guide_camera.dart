import '../equipment_profile_model.dart';

/// Whether [deviceId] is [profile]'s guide camera: a second camera the
/// built-in guider takes its frames with. It never takes the imaging camera's
/// place in the app's device state, so its connect, disconnect and error
/// events leave the camera slot alone.
bool isProfileGuideCamera(EquipmentProfileModel? profile, String? deviceId) {
  final guideCamera = profile?.guideCameraId?.trim();
  return deviceId != null &&
      guideCamera != null &&
      guideCamera.isNotEmpty &&
      deviceId == guideCamera &&
      deviceId != profile?.cameraId;
}
