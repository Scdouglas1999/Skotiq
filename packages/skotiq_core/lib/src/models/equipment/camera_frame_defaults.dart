/// What the imaging camera takes a frame at when the frame does not name it.
/// Null is a value the profile does not state or a control the camera does
/// not have; the camera keeps its own for it.
typedef CameraFrameDefaults = ({int? gain, int? offset, String? readoutMode});

/// Tells the device layer what the camera [deviceId] takes its frames at
/// when a frame does not name it.
typedef StateCameraFrameDefaults =
    void Function(String deviceId, CameraFrameDefaults defaults);
