//! ZWO camera discovery and SDK status.

use super::*;
use crate::vendor::sdk_loader::{SdkLockGuard, SdkScan};
use std::time::Duration;

#[derive(Clone)]
pub struct ZwoDiscoveryInfo {
    /// Stable SDK CameraID used by ASIOpenCamera and all subsequent operations.
    pub camera_id: i32,
    pub name: String,
    /// Discovery index (0-based) for disambiguation when multiple same-model cameras
    /// ZWO SDK doesn't expose serial numbers, so we use index instead
    pub discovery_index: usize,
    /// ZWO ASI SDK version reported by the loaded native library
    pub sdk_version: Option<String>,
}

pub fn is_sdk_available() -> bool {
    AsiSdk::is_available()
}

/// Check if ZWO SDK is loaded and return status message
pub fn get_sdk_status() -> (bool, String) {
    match AsiSdk::installed() {
        Ok(sdk) => (
            true,
            // Unlocked on purpose: ASIGetSDKVersion takes no arguments, returns a
            // pointer to a string compiled into the library and touches no camera,
            // and this synchronous status helper cannot wait for the lock.
            asi_sdk_version_from_sdk(sdk.unlocked())
                .map(|version| format!("{version} loaded successfully"))
                .unwrap_or_else(|| "ZWO ASI SDK loaded successfully".to_string()),
        ),
        Err(_) => (false, "ZWO ASI SDK (ASICamera2.dll) not found. Install the ASI SDK or use ASCOM drivers instead.".to_string()),
    }
}

pub(crate) fn asi_sdk_version_from_sdk(sdk: &AsiSdk) -> Option<String> {
    // SAFETY: ASIGetSDKVersion takes no arguments and returns a static C string.
    unsafe { c_static_text((sdk.get_sdk_version)()) }
        .map(|version| format!("ZWO ASI SDK v{version}"))
}

const DISCOVERY_TIMEOUT: Duration = Duration::from_secs(10);
static CAMERA_SCANS: SdkScan<Vec<ZwoDiscoveryInfo>> = SdkScan::new("ZWO camera");

/// Discover ZWO cameras without blocking discovery of other equipment.
pub async fn discover_devices() -> Result<Vec<ZwoDiscoveryInfo>, DriverError> {
    AsiSdk::slot()
        .scan(&CAMERA_SCANS, DISCOVERY_TIMEOUT, discover_devices_locked)
        .await
}

fn discover_devices_locked(
    lock: SdkLockGuard<AsiSdk>,
) -> Result<Vec<ZwoDiscoveryInfo>, DriverError> {
    let sdk = match lock.load() {
        Ok(sdk) => sdk,
        Err(_) => {
            // Log prominently so users know why discovery returned nothing
            tracing::debug!("ZWO native camera discovery skipped: ASI SDK not loaded");
            return Ok(Vec::new());
        }
    };

    let sdk_version = asi_sdk_version_from_sdk(&sdk);

    tracing::debug!("Discovering ZWO cameras via native ASI SDK...");
    // SAFETY: ASIGetNumOfConnectedCameras takes no arguments and only reads internal SDK state.
    let num_cameras = unsafe { (sdk.get_num_cameras)() };
    tracing::debug!(
        "ASI SDK reports {} connected camera{}",
        num_cameras,
        if num_cameras == 1 { "" } else { "s" }
    );

    let mut cameras = Vec::new();
    let mut failed_count = 0;

    for i in 0..num_cameras {
        // SAFETY: ASICameraInfo is `#[repr(C)]` POD; zeroed is a valid initial state before SDK populates it.
        let mut info: ASICameraInfo = unsafe { std::mem::zeroed() };
        // ASIGetCameraProperty(ASI_CAMERA_INFO *pASICameraInfo, int iCameraIndex)
        // SAFETY: `i` is bounded by num_cameras returned by the SDK; `info` is a valid stack pointer.
        let result = unsafe { (sdk.get_camera_property)(&mut info, i) };

        if result == 0 {
            let name = c_text(&info.name);
            tracing::info!(
                "Found ZWO camera: {} (ID: {}, index: {})",
                name,
                info.camera_id,
                i
            );

            cameras.push(ZwoDiscoveryInfo {
                camera_id: info.camera_id,
                name,
                // Why: `i` ranges 0..num_cameras (c_int) and is non-negative by loop
                // bound; ZWO advertises a small camera count (<= ~10). `as usize` is
                // widening with verified non-negative value.
                discovery_index: i as usize,
                sdk_version: sdk_version.clone(),
            });
        } else {
            failed_count += 1;
            let hint = match result {
                1 | 16 => " - camera may be in use by another application",
                _ => "",
            };
            tracing::warn!(
                "Failed to query camera index {}: ASI error {} ({}{})",
                i,
                result,
                asi_error_words(result),
                hint
            );
        }
    }

    if cameras.is_empty() && num_cameras > 0 {
        tracing::error!(
            "ASI SDK detected {} camera{} but none could be queried. \
            Check the per-camera SDK errors above for disconnection, timeout, or access failures.",
            num_cameras,
            if num_cameras == 1 { "" } else { "s" }
        );
    } else if failed_count > 0 {
        tracing::warn!(
            "Successfully discovered {} of {} cameras. {} camera{} may be in use by other software.",
            cameras.len(),
            num_cameras,
            failed_count,
            if failed_count == 1 { "" } else { "s" }
        );
    }

    Ok(cameras)
}
