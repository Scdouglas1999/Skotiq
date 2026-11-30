//! QHY camera discovery and SDK status.

use super::*;
use crate::vendor::sdk_loader::SdkScan;

#[derive(Clone)]
pub struct QhyCameraInfo {
    /// Full camera ID string (e.g., "QHY183M-123456789")
    pub camera_id: String,
    /// Model name parsed from ID (e.g., "QHY183M")
    pub name: String,
    /// Serial number parsed from ID (e.g., "123456789")
    pub serial_number: Option<String>,
    /// QHY SDK version reported by the loaded native library, when available
    pub sdk_version: Option<String>,
}

impl QhyCameraInfo {
    /// Parse a QHY camera ID string into model name and serial number
    /// Format: "ModelName-SerialNumber" e.g., "QHY183M-123456789"
    pub(crate) fn parse_id(id: &str) -> (String, Option<String>) {
        if let Some(dash_pos) = id.rfind('-') {
            let model = id[..dash_pos].to_string();
            let serial = id[dash_pos + 1..].to_string();
            // Only treat as serial if it looks like a number/serial
            if !serial.is_empty() && serial.chars().all(|c| c.is_alphanumeric()) {
                return (model, Some(serial));
            }
        }
        // No serial number found, use full ID as name
        (id.to_string(), None)
    }
}

pub fn is_sdk_available() -> bool {
    QhySdk::is_available()
}

/// The cameras the SDK lists, with model and serial parsed from their ids.
pub(crate) fn discover_devices_internal(sdk: &QhySdk) -> Vec<QhyCameraInfo> {
    let sdk_version = sdk_version_from_sdk(sdk);
    let cameras: Vec<QhyCameraInfo> = session::scan(sdk)
        .into_iter()
        .map(|camera_id| {
            let (name, serial_number) = QhyCameraInfo::parse_id(&camera_id);
            QhyCameraInfo {
                camera_id,
                name,
                serial_number,
                sdk_version: sdk_version.clone(),
            }
        })
        .collect();
    tracing::info!("Found {} QHY cameras", cameras.len());
    cameras
}

static CAMERA_SCANS: SdkScan<Vec<QhyCameraInfo>> = SdkScan::new("QHY camera");

/// Discover QHY cameras. Returns an empty list while the user has QHY
/// discovery switched off (`set_qhy_discovery_enabled(false)`), the escape
/// hatch for hosts where the QHY SDK crashes or hangs during enumeration.
///
/// The scan is bounded by the discovery timeout (10 s unless the quirks
/// database sets another); a scan that times out keeps the SDK lock on its
/// blocking thread until the SDK returns, and the next discovery scans again.
pub async fn discover_devices() -> Result<Vec<QhyCameraInfo>, DriverError> {
    let config = get_discovery_config();

    if !config.enabled {
        tracing::debug!("QHY discovery is disabled, returning empty list");
        return Ok(Vec::new());
    }

    QhySdk::ensure_initialized()?;
    QhySdk::slot()
        .scan(
            &CAMERA_SCANS,
            Duration::from_millis(config.timeout_ms),
            |lock| Ok(discover_devices_internal(&*lock.load()?)),
        )
        .await
}
