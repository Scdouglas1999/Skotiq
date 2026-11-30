use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use crate::unified_device_ops::create_unified_device_ops;

/// What the caller of a manual capture knows about the frame it saves: what
/// it was told to take, who and where the observer is, and which devices make
/// up the rig. Everything the devices know (pointing, pier side, focuser,
/// rotator, temperatures, guiding, the camera's own exposure record) is read
/// from them when the frame is saved, as it is for a sequence's frame.
#[derive(Debug, Clone)]
pub struct FitsWriteHeader {
    pub object_name: Option<String>,
    /// Seconds the exposure was commanded for.
    pub exposure_time: f64,
    pub frame_type: String,
    /// The filter the capture was set to; `None` records the one the wheel
    /// reports.
    pub filter: Option<String>,
    /// Commanded, for a camera that does not report its own.
    pub gain: Option<i32>,
    pub offset: Option<i32>,
    pub bin_x: i32,
    pub bin_y: i32,
    pub telescope: Option<String>,
    /// The camera as the equipment profile names it; the driver's model name
    /// when `None`.
    pub instrument: Option<String>,
    pub observer: Option<String>,
    pub focal_length: Option<f64>,
    pub aperture: Option<f64>,
    pub site_latitude: Option<f64>,
    pub site_longitude: Option<f64>,
    pub site_elevation: Option<f64>,
    pub mount_id: Option<String>,
    pub focuser_id: Option<String>,
    pub filter_wheel_id: Option<String>,
    pub rotator_id: Option<String>,
}

/// Save the device's last captured frame, without moving its pixels across
/// the FFI boundary: as the archive file (FITS or XISF, the capture format)
/// at `file_path`, and, when `keep_camera_file` (a frame the operator keeps,
/// not a live-view or loop scratch frame), the camera's own file beside it as
/// the camera-file setting says.
///
/// The header is the one a sequence's frame gets, less the cards that tie a
/// frame to a run: the rig is read by `skotiq_sequencer::sample_frame_context`
/// and the file is written by the same `save_frame`.
///
/// Returns the path the frame is recorded by (the archive file when one is
/// written, else the camera's file), or an error if no image has been
/// captured yet for the specified device.
pub async fn api_save_fits_from_last_capture(
    device_id: String,
    file_path: String,
    header_data: FitsWriteHeader,
    keep_camera_file: bool,
) -> Result<String, SkotiqError> {
    tracing::info!(
        "Saving FITS from last capture for device {} to: {}",
        device_id,
        file_path
    );

    let frame = crate::last_frame::raw(&device_id).await.ok_or_else(|| {
        SkotiqError::operation_failed(format!(
            "No captured image available for device {}. Please capture an image first.",
            device_id
        ))
    })?;
    let exposure_started_at = frame.metadata.timestamp;
    let image = frame;
    let commanded_setpoint = get_device_manager()
        .camera_commanded_setpoint(&device_id)
        .await;

    let trimmed =
        |text: Option<String>| text.map(|t| t.trim().to_string()).filter(|t| !t.is_empty());
    let rig = skotiq_sequencer::RunRig {
        camera_id: Some(device_id),
        mount_id: trimmed(header_data.mount_id),
        focuser_id: trimmed(header_data.focuser_id),
        filterwheel_id: trimmed(header_data.filter_wheel_id),
        rotator_id: trimmed(header_data.rotator_id),
        latitude: header_data.site_latitude,
        longitude: header_data.site_longitude,
        ..Default::default()
    };
    let identity = skotiq_sequencer::FrameIdentity {
        observer_name: trimmed(header_data.observer),
        site_elevation_m: header_data.site_elevation,
        camera_model: trimmed(header_data.instrument),
        telescope_name: trimmed(header_data.telescope),
        telescope_focal_length_mm: header_data.focal_length,
        telescope_aperture_mm: header_data.aperture,
        ..Default::default()
    };
    let object_name = trimmed(header_data.object_name);

    let device_ops = create_unified_device_ops();
    let (filter_name, filter_index) = skotiq_sequencer::resolve_capture_filter(
        device_ops.as_ref(),
        rig.filterwheel_id.as_deref(),
        header_data.filter.as_deref(),
    )
    .await;
    let frame_ctx = skotiq_sequencer::sample_frame_context(
        device_ops.as_ref(),
        &skotiq_sequencer::CaptureFacts {
            rig: &rig,
            identity: &identity,
            commanded_secs: header_data.exposure_time,
            binning: (
                header_data.bin_x.max(1) as u32,
                header_data.bin_y.max(1) as u32,
            ),
            frame_type: &header_data.frame_type,
            exposure_started_at,
            filter: (filter_name.as_deref(), filter_index),
            target_name: object_name.as_deref(),
            set_temp_c: commanded_setpoint,
        },
        &image,
    )
    .await;

    let saved = skotiq_sequencer::save_frame(
        device_ops.as_ref(),
        &image,
        &file_path,
        &frame_ctx,
        skotiq_sequencer::executor_handle()
            .run_config()
            .camera_file_saving,
        keep_camera_file,
    )
    .await
    .map_err(|e| SkotiqError::operation_failed(e.to_string()))?;
    tracing::info!("Frame saved from last capture: {}", saved);
    Ok(saved)
}
