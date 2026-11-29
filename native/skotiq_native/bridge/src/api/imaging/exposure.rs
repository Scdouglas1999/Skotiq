use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use crate::unified_device_ops::create_unified_device_ops;
use serde::{Deserialize, Serialize};

/// Captured image result containing display-ready data
#[derive(Debug, Clone)]
pub struct CapturedImageResult {
    pub width: u32,
    pub height: u32,
    pub display_data: Vec<u8>, // Always RGBA (width*height*4), alpha=255
    pub histogram: Vec<u32>,   // 256-bin histogram (computed from pre-RGBA pixel values)
    pub stats: ImageStatsResult,
    pub exposure_time: f64,
    pub timestamp: String,
    pub is_color: bool, // true if source was color (RGB), false if grayscale — retained for stretch/analysis paths
}

/// Image statistics
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImageStatsResult {
    pub min: f64,
    pub max: f64,
    pub mean: f64,
    pub median: f64,
    pub std_dev: f64,
    pub hfr: Option<f64>,
    /// Per-frame median star eccentricity (0.0 = round, →1.0 = trailed).
    /// `None` when too few reliable stars to honestly measure — never a
    /// fabricated value.
    pub eccentricity: Option<f64>,
    pub fwhm: Option<f64>,
    pub star_count: u32,
}

/// Start an exposure without collapsing omitted controls to zero and with the
/// complete per-frame geometry/frame-type contract.
#[allow(clippy::too_many_arguments)]
pub async fn api_camera_start_exposure_configured(
    device_id: String,
    duration_secs: f64,
    gain: Option<i32>,
    offset: Option<i32>,
    bin_x: i32,
    bin_y: i32,
    start_x: Option<u32>,
    start_y: Option<u32>,
    width: Option<u32>,
    height: Option<u32>,
    frame_type: String,
) -> Result<(), SkotiqError> {
    let supplied = [
        start_x.is_some(),
        start_y.is_some(),
        width.is_some(),
        height.is_some(),
    ];
    let subframe = if supplied.iter().all(|value| *value) {
        let width = width.expect("checked above");
        let height = height.expect("checked above");
        if width == 0 || height == 0 {
            return Err(SkotiqError::InvalidParameter(
                "Camera subframe width and height must be positive".to_string(),
            ));
        }
        Some(skotiq_sequencer::CameraSubframe {
            start_x: start_x.expect("checked above"),
            start_y: start_y.expect("checked above"),
            width,
            height,
        })
    } else if supplied.iter().any(|value| *value) {
        return Err(SkotiqError::InvalidParameter(
            "Camera subframe requires start_x, start_y, width, and height together".to_string(),
        ));
    } else {
        None
    };

    camera_start_exposure_configured_opt(
        device_id,
        duration_secs,
        gain,
        offset,
        bin_x,
        bin_y,
        subframe,
        requested_frame_type(&frame_type),
    )
    .await
}

/// The frame a capture from the app asks for. A name the capture does not
/// know is taken as a light, so a night never loses a frame to a spelling,
/// and is logged the first time it is seen.
fn requested_frame_type(name: &str) -> skotiq_device::FrameType {
    skotiq_device::FrameType::from_app_name(name).unwrap_or_else(|| {
        if first_sight_of_unknown_frame_type(name) {
            tracing::warn!(
                "Capture asked for an unknown frame type {name:?}; taking it as a light"
            );
        }
        skotiq_device::FrameType::Light
    })
}

/// Whether `name` is an unknown frame type name not seen before.
fn first_sight_of_unknown_frame_type(name: &str) -> bool {
    static SEEN: std::sync::Mutex<std::collections::BTreeSet<String>> =
        std::sync::Mutex::new(std::collections::BTreeSet::new());
    SEEN.lock()
        .unwrap_or_else(|p| p.into_inner())
        .insert(name.to_string())
}

/// Start a camera exposure with *optional* gain/offset.
///
/// `None` takes the gain or offset stated for the camera (its profile's
/// default) and is never collapsed to `0`, which on drivers that honor it
/// would command a gain or offset of zero.
pub(crate) async fn camera_start_exposure_opt(
    device_id: String,
    duration_secs: f64,
    gain: Option<i32>,
    offset: Option<i32>,
    bin_x: i32,
    bin_y: i32,
) -> Result<(), SkotiqError> {
    camera_start_exposure_configured_opt(
        device_id,
        duration_secs,
        gain,
        offset,
        bin_x,
        bin_y,
        None,
        skotiq_device::FrameType::Light,
    )
    .await
}

/// Turn a `DeviceOps` capture error into the narrowest `SkotiqError` that
/// still describes it.
///
/// A frame rejected by image validation (saturated, all-zero) is the operator's
/// exposure to fix, not a fault: it becomes [`SkotiqError::ExposureFailed`],
/// which the headless mapper renders as 422. Everything else falls through to
/// [`SkotiqError::OperationFailed`] (HTTP 500). The split matters because a
/// client retrying on 5xx would otherwise retry a request that can only fail again.
fn classify_exposure_failure(device_id: &str, error: skotiq_sequencer::DeviceError) -> SkotiqError {
    use skotiq_sequencer::DeviceError;
    match error {
        DeviceError::InvalidFrame(reason) => SkotiqError::ExposureFailed {
            camera_id: device_id.to_string(),
            reason,
        },
        DeviceError::NotConnected { .. } => SkotiqError::NotConnected(device_id.to_string()),
        DeviceError::Unsupported(operation) => SkotiqError::NotSupported {
            device_id: device_id.to_string(),
            operation,
        },
        DeviceError::Rejected(reason) => SkotiqError::InvalidParameter(reason),
        DeviceError::Timeout(reason) => SkotiqError::Timeout(reason),
        DeviceError::Cancelled(_) => SkotiqError::ExposureCancelled,
        other @ (DeviceError::NotConfigured { .. }
        | DeviceError::Failed(_)
        | DeviceError::SessionLost(_)) => SkotiqError::OperationFailed(other.to_string()),
    }
}

/// Expose, download, and make the frame the camera's last frame (see
/// `crate::last_frame`). Simulated and real cameras take the same path.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn camera_start_exposure_configured_opt(
    device_id: String,
    duration_secs: f64,
    gain: Option<i32>,
    offset: Option<i32>,
    bin_x: i32,
    bin_y: i32,
    subframe: Option<skotiq_sequencer::CameraSubframe>,
    frame_type: skotiq_device::FrameType,
) -> Result<(), SkotiqError> {
    tracing::info!(
        "Starting {}s exposure with gain={:?}, offset={:?}, bin={}x{}",
        duration_secs,
        gain,
        offset,
        bin_x,
        bin_y
    );
    create_unified_device_ops()
        .camera_start_exposure(
            skotiq_sequencer::ExposureRequest::new(&device_id, duration_secs)
                .gain(gain)
                .offset(offset)
                .binning(bin_x, bin_y)
                .subframe(subframe)
                .frame_type(frame_type),
        )
        .await
        .map_err(|e| classify_exposure_failure(&device_id, e))?;
    Ok(())
}

/// The device's last captured frame, display-ready.
pub async fn api_get_last_image(device_id: String) -> Result<CapturedImageResult, SkotiqError> {
    // Debug, not info: dashboards and companions poll this every few seconds,
    // and "no image yet" is a normal state the typed error already reports.
    tracing::debug!("API: api_get_last_image called for device: {}", device_id);
    crate::last_frame::display(&device_id)
        .await
        .ok_or(SkotiqError::NoImageAvailable)
}

/// The device's last captured frame as the camera delivered it (u16).
pub async fn api_get_last_raw_image_data(device_id: String) -> Result<Vec<u16>, SkotiqError> {
    crate::last_frame::raw(&device_id)
        .await
        .map(|frame| frame.data)
        .ok_or(SkotiqError::NoImageAvailable)
}

/// Free the device's stored frame (camera disconnected or on request).
pub async fn api_clear_device_image(device_id: String) -> Result<(), SkotiqError> {
    tracing::info!("API: Clearing stored image for device: {}", device_id);
    crate::last_frame::clear(&device_id).await;
    Ok(())
}

/// Cancel current exposure.
pub async fn api_camera_cancel_exposure(device_id: String) -> Result<(), SkotiqError> {
    get_device_manager()
        .abort_capture(&device_id)
        .await
        .map_err(SkotiqError::from)
}

#[cfg(test)]
mod exposure_failure_classification_tests;

#[cfg(test)]
mod sim_exposure_tests;

#[cfg(test)]
mod requested_frame_type_tests {
    use super::*;

    /// F1-4: an unknown name is still taken as a light (a capture never
    /// fails at night for a spelling), and is reported once.
    #[test]
    fn an_unknown_frame_type_is_taken_as_a_light_and_reported_once() {
        assert_eq!(
            requested_frame_type("Darks-f1-4"),
            skotiq_device::FrameType::Light
        );
        assert!(!first_sight_of_unknown_frame_type("Darks-f1-4"));
        assert!(first_sight_of_unknown_frame_type("Lights-f1-4"));
        assert_eq!(
            requested_frame_type("darkFlat"),
            skotiq_device::FrameType::DarkFlat
        );
    }
}
