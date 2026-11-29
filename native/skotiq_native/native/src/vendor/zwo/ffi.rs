//! ASI SDK FFI type definitions.

// The declarations mirror the SDK header in full, used or not.
#![allow(dead_code)]

use super::*;

/// ASI Camera Info structure from SDK - matches ASI_CAMERA_INFO from ASICamera2.h
#[repr(C)]
#[derive(Debug, Clone)]
pub(crate) struct ASICameraInfo {
    pub(crate) name: [c_char; 64],                 // Name[64] - camera name
    pub(crate) camera_id: c_int,                   // CameraID - unique camera ID
    pub(crate) max_height: c_long,                 // MaxHeight - max height
    pub(crate) max_width: c_long,                  // MaxWidth - max width
    pub(crate) is_color_cam: c_int,                // IsColorCam (ASI_BOOL)
    pub(crate) bayer_pattern: c_int,               // BayerPattern (ASI_BAYER_PATTERN)
    pub(crate) supported_bins: [c_int; 16],        // SupportedBins[16] - ends with 0
    pub(crate) supported_video_format: [c_int; 8], // SupportedVideoFormat[8] - ends with ASI_IMG_END
    pub(crate) pixel_size: f64,                    // PixelSize (double) - in um
    pub(crate) mechanical_shutter: c_int,          // MechanicalShutter (ASI_BOOL)
    pub(crate) st4_port: c_int,                    // ST4Port (ASI_BOOL)
    pub(crate) is_cooler_cam: c_int,               // IsCoolerCam (ASI_BOOL)
    pub(crate) is_usb3_host: c_int,                // IsUSB3Host (ASI_BOOL)
    pub(crate) is_usb3_camera: c_int,              // IsUSB3Camera (ASI_BOOL)
    pub(crate) elec_per_adu: f32,                  // ElecPerADU (float)
    pub(crate) bit_depth: c_int,                   // BitDepth (int)
    pub(crate) is_trigger_cam: c_int,              // IsTriggerCam (ASI_BOOL)
    pub(crate) unused: [c_char; 16],               // Unused[16] - padding
}

/// ZWO serial-number payload — `typedef struct _ASI_SN { unsigned char id[8]; } ASI_SN;`
#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct AsiSerialNumber {
    pub(crate) id: [c_uchar; 8],
}

/// `ASI_ERROR_CODE ASIGetSerialNumber(int iCameraID, ASI_SN *pSN)`
pub(crate) type AsiGetSerialNumberFn = unsafe extern "C" fn(c_int, *mut AsiSerialNumber) -> c_int;

/// ASI Exposure Status
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) enum ASIExposureStatus {
    Idle = 0,
    Working = 1,
    Success = 2,
    Failed = 3,
}

/// ASI Bool type
pub(crate) type ASIBool = c_int;
pub(crate) const ASI_FALSE: ASIBool = 0;
pub(crate) const ASI_TRUE: ASIBool = 1;

/// `ASI_ERROR_CODE` from ASICamera2.h, indexed by code: each code's name and
/// what it means.
pub(crate) const ASI_ERRORS: [(&str, &str); 23] = [
    ("ASI_SUCCESS", "Success"),
    (
        "ASI_ERROR_INVALID_INDEX",
        "No camera connected or camera index out of bounds",
    ),
    (
        "ASI_ERROR_INVALID_ID",
        "Invalid camera ID - camera may have been disconnected",
    ),
    ("ASI_ERROR_INVALID_CONTROL_TYPE", "Invalid control type"),
    ("ASI_ERROR_CAMERA_CLOSED", "Camera is not open"),
    ("ASI_ERROR_CAMERA_REMOVED", "Camera was removed"),
    ("ASI_ERROR_INVALID_PATH", "Cannot find file path"),
    ("ASI_ERROR_INVALID_FILEFORMAT", "Invalid file format"),
    ("ASI_ERROR_INVALID_SIZE", "Invalid video format size"),
    ("ASI_ERROR_INVALID_IMGTYPE", "Unsupported image format"),
    ("ASI_ERROR_OUTOF_BOUNDARY", "Start position out of boundary"),
    ("ASI_ERROR_TIMEOUT", "Operation timed out"),
    (
        "ASI_ERROR_INVALID_SEQUENCE",
        "Invalid operation sequence - stop capture first",
    ),
    ("ASI_ERROR_BUFFER_TOO_SMALL", "Buffer size is too small"),
    (
        "ASI_ERROR_VIDEO_MODE_ACTIVE",
        "Camera is in video mode - may be in use by another application",
    ),
    ("ASI_ERROR_EXPOSURE_IN_PROGRESS", "Exposure in progress"),
    (
        "ASI_ERROR_GENERAL_ERROR",
        "General error - camera may be in use by another application (NINA, SharpCap, etc.)",
    ),
    ("ASI_ERROR_INVALID_MODE", "Invalid mode"),
    ("ASI_ERROR_GPS_NOT_SUPPORTED", "Camera does not support GPS"),
    ("ASI_ERROR_GPS_VER_ERR", "FPGA GPS version is too low"),
    (
        "ASI_ERROR_GPS_FPGA_ERR",
        "Failed to read or write data to FPGA",
    ),
    (
        "ASI_ERROR_GPS_PARAM_OUT_OF_RANGE",
        "Start line or end line out of range",
    ),
    (
        "ASI_ERROR_GPS_DATA_INVALID",
        "GPS has not yet found a satellite",
    ),
];

/// An ASI error code in words: its name and meaning, or that it is unknown.
pub(crate) fn asi_error_words(code: c_int) -> String {
    match usize::try_from(code).ok().and_then(|i| ASI_ERRORS.get(i)) {
        Some((name, meaning)) => format!("{name}: {meaning}"),
        None => format!("Unknown ASI error code: {code}"),
    }
}

/// ASI Control types - matches ASI_CONTROL_TYPE enum from ASICamera2.h
#[repr(C)]
#[derive(Debug, Clone, Copy)]
#[allow(non_camel_case_types)]
pub(crate) enum ASIControlType {
    ASI_GAIN = 0,
    ASI_EXPOSURE = 1,
    ASI_GAMMA = 2,
    ASI_WB_R = 3,
    ASI_WB_B = 4,
    ASI_OFFSET = 5,
    ASI_BANDWIDTHOVERLOAD = 6,
    ASI_OVERCLOCK = 7,
    ASI_TEMPERATURE = 8, // returns 10*temperature
    ASI_FLIP = 9,
    ASI_AUTO_MAX_GAIN = 10,
    ASI_AUTO_MAX_EXP = 11, // micro second
    ASI_AUTO_TARGET_BRIGHTNESS = 12,
    ASI_HARDWARE_BIN = 13,
    ASI_HIGH_SPEED_MODE = 14,
    ASI_COOLER_POWER_PERC = 15,
    ASI_TARGET_TEMP = 16, // NOT multiplied by 10 (direct degrees C)
    ASI_COOLER_ON = 17,
    ASI_MONO_BIN = 18, // reduces grid at software bin for color camera
    ASI_FAN_ON = 19,
    ASI_PATTERN_ADJUST = 20,
    ASI_ANTI_DEW_HEATER = 21,
    ASI_FAN_ADJUST = 22,
    ASI_PWRLED_BRIGNT = 23,
    ASI_USBHUB_RESET = 24,
    ASI_GPS_SUPPORT = 25,
    ASI_GPS_START_LINE = 26,
    ASI_GPS_END_LINE = 27,
    ASI_ROLLING_INTERVAL = 28, // microsecond
}

/// ASI Image type
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub(crate) enum ASIImgType {
    Raw8 = 0,
    Rgb24 = 1,
    Raw16 = 2,
    Y8 = 3,
    End = -1,
}

/// ASI Flip Status
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) enum ASIFlipStatus {
    None = 0,
    Horiz = 1,
    Vert = 2,
    Both = 3,
}

/// ASI Control Capabilities
#[repr(C)]
#[derive(Debug, Clone)]
pub(crate) struct ASIControlCaps {
    pub(crate) name: [c_char; 64],
    pub(crate) description: [c_char; 128],
    pub(crate) max_value: c_long,
    pub(crate) min_value: c_long,
    pub(crate) default_value: c_long,
    pub(crate) is_auto_supported: ASIBool,
    pub(crate) is_writable: ASIBool,
    /// An `ASI_CONTROL_TYPE` value, kept as the C int the SDK writes: a newer
    /// SDK may report a control this table does not name.
    pub(crate) control_type: c_int,
    pub(crate) unused: [c_char; 32],
}

/// ASI Bayer pattern
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub(crate) enum ASIBayerPattern {
    Rg = 0,
    Bg = 1,
    Gr = 2,
    Gb = 3,
}
