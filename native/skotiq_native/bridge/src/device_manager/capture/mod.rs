//! Taking a camera frame: the one capture path of the host, for imaging
//! frames and built-in guider frames.

pub(crate) mod exposure_wait;

use crate::device_manager::error::DeviceOpError;
use crate::device_manager::DeviceManager;
use crate::error::SkotiqError;
use crate::event::bus::{EventPayload, SkotiqEvent};
use crate::event::equipment::{EventCategory, EventSeverity};
use crate::event::imaging::ImagingEvent;
use crate::state::SharedAppState;
use exposure_wait::{
    claim_camera_acquisition, exposure_abort_generation, exposure_completion_timeout,
    wait_for_camera_exposure_complete, watch_exposure, Watch,
};
use skotiq_sequencer::{DeviceError, DeviceResult, ExposureRequest, ImageData};
use std::time::Duration;

/// What the sequencer is told about a failed operation on its `device`: the
/// same kind of failure, in the device layer's words.
pub(crate) fn sequencer_error<E: Into<DeviceOpError>>(
    device: skotiq_sequencer::DeviceKind,
) -> impl Fn(E) -> DeviceError {
    move |error| {
        let error = error.into();
        let message = error.to_string();
        match error {
            DeviceOpError::NotConnected { .. } => DeviceError::NotConnected { device, message },
            DeviceOpError::Unsupported { .. } => DeviceError::Unsupported(message),
            DeviceOpError::Timeout { .. } => DeviceError::Timeout(message),
            DeviceOpError::DeviceNotFound(_)
            | DeviceOpError::InvalidDeviceId { .. }
            | DeviceOpError::InvalidParameter { .. }
            | DeviceOpError::InvalidState { .. } => DeviceError::Rejected(message),
            DeviceOpError::SessionLost { .. } => DeviceError::SessionLost(message),
            DeviceOpError::Hardware { .. }
            | DeviceOpError::Busy { .. }
            | DeviceOpError::FileGone { .. }
            | DeviceOpError::ConnectFailed { .. }
            | DeviceOpError::Message(_) => DeviceError::Failed(message),
        }
    }
}

impl DeviceManager {
    /// One frame from `request.camera_id`, the way every frame taker of the
    /// host gets it: the sensor claimed for the whole frame, the USB guard
    /// held, gain/offset/read mode from the request or the camera's stated
    /// defaults, the exposure announced, waited for, downloaded, validated and
    /// stored as the camera's last frame. When the camera was reopened while
    /// the frame failed (its session broke, [`DeviceManager::reopen_after`]),
    /// the frame is taken once more on the reopened camera.
    pub(crate) async fn capture(&self, request: ExposureRequest<'_>) -> DeviceResult<ImageData> {
        let reopens = self.reopen_count(request.camera_id);
        match self.capture_once(request.clone()).await {
            Err(error) if self.reopen_count(request.camera_id) != reopens => {
                tracing::warn!(
                    "[EXPOSURE] {} was reopened after \"{error}\"; taking the frame again",
                    request.camera_id
                );
                self.capture_once(request).await
            }
            result => result,
        }
    }

    /// [`Self::capture`] once: start, wait, download, validate.
    async fn capture_once(&self, request: ExposureRequest<'_>) -> DeviceResult<ImageData> {
        let ExposureRequest {
            camera_id,
            duration_secs,
            gain,
            offset,
            bin_x,
            bin_y,
            subframe,
            frame_type,
            readout_mode,
        } = request;
        let _acquisition = claim_camera_acquisition(camera_id).await?;
        let acquisition_generation = exposure_abort_generation(camera_id).await;
        let native_frame_type = frame_type.taken_as();
        let mgr = self;

        // Gain, offset and read mode have one owner: what the frame names,
        // else what is stated for the camera (its profile's defaults). The
        // camera keeps its own value only where neither gives one, so a
        // frame never takes what an earlier frame left on the camera.
        let stated = mgr.stated_frame_defaults(camera_id);
        let gain = gain.or(stated.gain);
        let offset = offset.or(stated.offset);
        let readout_mode = readout_mode.map(str::to_string).or(stated.readout_mode);
        tracing::info!(
            "Starting {:.1}s exposure on camera {}: gain {}, offset {}, bin {}x{}",
            duration_secs,
            camera_id,
            gain.map_or_else(|| "as the camera has it".to_string(), |g| g.to_string()),
            offset.map_or_else(|| "as the camera has it".to_string(), |o| o.to_string()),
            bin_x,
            bin_y
        );

        // On shared-USB rigs (a ZWO EAF/EFW behind an ASI camera) the camera
        // saturates the bus during the download and an auxiliary device's
        // liveness poll fails. While this guard lives, the heartbeat loop
        // skips the focuser, filter wheel and rotator.
        let _usb_contention = mgr.busy(camera_id, crate::device_manager::busy::Busy::Exposure);

        let mut exposure = AnnouncedExposure::start(
            &self.app_state,
            camera_id,
            ImagingEvent::ExposureStarted {
                duration_secs,
                frame_type: native_frame_type,
            },
        );

        let started_at = chrono::Utc::now();

        if let Some(mode) = readout_mode {
            mgr.camera_use_readout_mode(camera_id, &mode)
                .await
                .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Camera))
                .inspect_err(|e| exposure.fail(e))?;
        }

        // A gain or offset still `None` here is skipped by each driver, never
        // sent as 0.
        mgr.camera_start_exposure_configured(
            camera_id,
            duration_secs,
            gain,
            offset,
            bin_x,
            bin_y,
            subframe.map(|roi| skotiq_device::SubFrame {
                start_x: roi.start_x,
                start_y: roi.start_y,
                width: roi.width,
                height: roi.height,
            }),
            native_frame_type,
        )
        .await
        .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Camera))
        .inspect_err(|e| exposure.fail(e))?;

        if let Err(e) = wait_for_camera_exposure_complete(
            camera_id,
            duration_secs,
            exposure_completion_timeout(duration_secs),
            acquisition_generation,
            &self.app_state,
            || async {
                mgr.camera_is_exposure_complete(camera_id)
                    .await
                    .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Camera))
            },
        )
        .await
        {
            // The wait failed (status-poll error or the completion deadline)
            // while the camera is still physically exposing. Abort it so the
            // sensor is left idle — otherwise the sequencer's retry races a
            // still-running exposure and fails with "exposure already in
            // progress". Abort is best-effort; the original error is returned.
            let _ = mgr.camera_abort_exposure(camera_id).await;
            exposure.fail(&e);
            return Err(e);
        }

        if exposure_abort_generation(camera_id).await != acquisition_generation {
            exposure.cancel();
            return Err(DeviceError::Cancelled("Exposure cancelled".to_string()));
        }

        // A USB stall, a hub brown-out or a held vendor SDK mutex blocks the
        // download; the ceiling turns it into a failed frame recovery can act
        // on. It fires only at an await point: a vendor FFI call that blocks
        // its thread forever is not canceled.
        let native_image = match tokio::time::timeout(
            crate::timeout_ops::Timeouts::image_download_large(),
            mgr.camera_download_image(camera_id),
        )
        .await
        {
            Ok(Ok(image)) => image,
            // An abort releases the download at once; that is a canceled
            // exposure, not a failed one.
            Ok(Err(_)) if exposure_abort_generation(camera_id).await != acquisition_generation => {
                exposure.cancel();
                return Err(DeviceError::Cancelled("Exposure cancelled".to_string()));
            }
            Ok(Err(e)) => {
                let error = match sequencer_error(skotiq_sequencer::DeviceKind::Camera)(e) {
                    error @ (DeviceError::Failed(_) | DeviceError::SessionLost(_)) => {
                        error.context("Failed to download image")
                    }
                    other => other,
                };
                exposure.fail(&error);
                return Err(error);
            }
            Err(_) => {
                let error = DeviceError::Timeout(format!(
                    "Image download on {} exceeded the {}s timeout — failing the frame so recovery can run",
                    camera_id,
                    crate::timeout_ops::Timeouts::image_download_large().as_secs()
                ));
                exposure.fail(&error);
                return Err(error);
            }
        };

        if exposure_abort_generation(camera_id).await != acquisition_generation {
            exposure.cancel();
            return Err(DeviceError::Cancelled("Exposure cancelled".to_string()));
        }

        tracing::info!(
            "[EXPOSURE] Download complete: {}x{} ({} pixels)",
            native_image.width,
            native_image.height,
            native_image.data.len()
        );

        // What the camera says of itself: where it clips, and whether it has
        // gain and offset controls. Best-effort by design: a driver that cannot
        // answer its own status must not cost us the frame.
        let camera_status = match self.camera_get_status(camera_id).await {
            Ok(status) => Some(status),
            Err(e) => {
                tracing::debug!(
                    "[EXPOSURE] No status from {camera_id} ({e}); judging saturation from \
                     the frame alone and keeping its gain and offset as reported"
                );
                None
            }
        };

        // Saturation is meaningless without a ceiling, and no constant can
        // supply one: a driver that right-justifies a 12-bit sensor clips
        // at 4095 and an 8-bit container (the SVBony RAW8 connect fallback)
        // at 255, both far under any 16-bit threshold, so without this
        // every clipped frame off those cameras passes in silence.
        let sensor_max_adu = camera_status
            .as_ref()
            .map(|status| status.max_adu)
            .filter(|&max_adu| max_adu > 0);

        // Validate downloaded image data to catch corrupted/bad frames early
        // This prevents cascading failures in autofocus, plate solving, etc.
        {
            let img_for_validation = skotiq_imaging::ImageData::from_u16(
                native_image.width,
                native_image.height,
                1, // channels
                &native_image.data,
            );

            tracing::debug!("[EXPOSURE] Starting image validation...");

            // A bias may be uniform, and so may any frame under 0.1 s (what a
            // bias usually is).
            let is_bias_frame =
                native_frame_type == skotiq_device::FrameType::Bias || duration_secs < 0.1;
            let validation = skotiq_imaging::validate_image_comprehensive(
                &img_for_validation,
                skotiq_imaging::ImageValidationOptions {
                    expected_width: Some(native_image.width),
                    expected_height: Some(native_image.height),
                    is_bias_frame,
                    sensor_max_adu,
                    ..Default::default()
                },
            );

            tracing::debug!(
                "[EXPOSURE] Validation complete: valid={}",
                validation.is_valid
            );

            for warning in &validation.warnings {
                tracing::warn!("[CAMERA] Image validation warning: {}", warning);
            }
            // A dark or bias frame is meant to have no signal.
            if matches!(
                native_frame_type,
                skotiq_device::FrameType::Light | skotiq_device::FrameType::Flat
            ) {
                mgr.note_frame_signal(camera_id, duration_secs, validation.below_signal_floor)
                    .await;
            }

            // Fail on validation errors (corrupted/unusable images)
            if !validation.is_valid {
                let error = DeviceError::InvalidFrame(validation.errors.join("; "));
                tracing::error!("[CAMERA] {error}");
                exposure.fail(&error);
                return Err(error);
            }
        }
        // What the camera layer knows of the frame beside the camera's report:
        // when the exposure started, its length where the camera did not say,
        // and the gain and offset, decided here once for the file's cards, its
        // database row and the last-frame store alike.
        let mut frame = native_image;
        frame.metadata.timestamp = started_at;
        frame.metadata.max_adu = sensor_max_adu;
        if frame.metadata.exposure_time <= 0.0 {
            frame.metadata.exposure_time = duration_secs;
        }
        frame.metadata.gain = crate::device_manager::ops::camera::frame_setting(
            camera_status.as_ref().map(|status| status.can_set_gain),
            frame.metadata.gain,
            gain,
        );
        frame.metadata.offset = crate::device_manager::ops::camera::frame_setting(
            camera_status.as_ref().map(|status| status.can_set_offset),
            frame.metadata.offset,
            offset,
        );
        // The display, statistics and stars are ready in the store before the
        // exposure is announced complete, so whoever reacts to the event finds them.
        if let Err(e) = crate::last_frame::store(camera_id, frame.clone(), duration_secs).await {
            let error: DeviceError = e.to_string().into();
            exposure.fail(&error);
            return Err(error);
        }

        exposure.complete();

        tracing::info!(
            "Exposure complete: {}x{} {} image",
            frame.width,
            frame.height,
            if frame.bayer_pattern.is_some() {
                "color"
            } else {
                "monochrome"
            }
        );

        Ok(frame)
    }
}

/// The settings of a built-in guider frame.
#[derive(Debug, Clone, Copy)]
pub(crate) struct GuideExposure {
    pub(crate) secs: f64,
    pub(crate) gain: i32,
    pub(crate) offset: i32,
    pub(crate) binning: i32,
}

/// How long after the end of a guide exposure its frame is given up on.
const GUIDE_COMPLETION_MARGIN: Duration = Duration::from_secs(30);

/// How long the abort of a late guide exposure may take before the guide
/// loop goes on without it.
const GUIDE_ABORT_BOUND: Duration = Duration::from_secs(10);

/// Abort a late guide exposure on `camera_id`, giving up after `bound`, so a
/// camera whose abort never answers does not hold the guide loop.
async fn abort_late_guide_exposure<F>(camera_id: &str, abort: F, bound: Duration)
where
    F: std::future::Future<Output = Result<(), DeviceOpError>>,
{
    match tokio::time::timeout(bound, abort).await {
        Ok(Ok(())) => {}
        Ok(Err(e)) => tracing::warn!("Could not abort the late guide exposure on {camera_id}: {e}"),
        Err(_) => tracing::warn!(
            "The abort of the late guide exposure on {camera_id} did not answer within {:.0}s",
            bound.as_secs_f64()
        ),
    }
}

impl DeviceManager {
    /// A built-in guider frame from `camera_id`, started, watched and
    /// downloaded as every frame is, without what [`Self::capture`] adds
    /// around it. Guide frames run back to back, so the USB guard is not
    /// held: it would starve the auxiliary devices' heartbeats. The frame is
    /// not announced on the event stream, and it is neither validated nor
    /// stored as the camera's last frame. An exposure that does not complete
    /// in time is aborted, so the sensor is left idle.
    pub(crate) async fn capture_guide_frame(
        &self,
        camera_id: &str,
        exposure: GuideExposure,
    ) -> Result<skotiq_device::ImageData, SkotiqError> {
        self.camera_start_exposure(
            camera_id,
            exposure.secs,
            Some(exposure.gain),
            Some(exposure.offset),
            exposure.binning,
            exposure.binning,
            skotiq_device::FrameType::Light,
        )
        .await?;

        let timeout_after =
            Duration::from_secs_f64(exposure.secs.max(0.0)) + GUIDE_COMPLETION_MARGIN;
        let watched = watch_exposure(
            camera_id,
            exposure.secs,
            timeout_after,
            Watch::Guiding,
            || self.camera_is_exposure_complete(camera_id),
        )
        .await;
        match watched {
            Ok(()) => {}
            Err(exposure_wait::WatchEnd::Poll(error)) => return Err(error.into()),
            Err(exposure_wait::WatchEnd::Deadline | exposure_wait::WatchEnd::PollStalled) => {
                abort_late_guide_exposure(
                    camera_id,
                    self.camera_abort_exposure(camera_id),
                    GUIDE_ABORT_BOUND,
                )
                .await;
                return Err(SkotiqError::operation_failed(format!(
                    "Guide exposure on {} did not complete within {:.0}s",
                    camera_id,
                    exposure.secs + GUIDE_COMPLETION_MARGIN.as_secs_f64()
                )));
            }
        }

        Ok(self.camera_download_image(camera_id).await?)
    }
}

/// An exposure whose start was announced on the event stream, under its
/// camera's id. It announces the end exactly once: `end` on every path that
/// finishes the frame, and on drop when the caller gave up on it
/// mid-exposure (a stopped run drops the exposure future), so no screen is
/// left showing a camera still exposing.
struct AnnouncedExposure<'a> {
    app_state: &'a SharedAppState,
    camera_id: &'a str,
    ended: bool,
}

impl<'a> AnnouncedExposure<'a> {
    fn start(app_state: &'a SharedAppState, camera_id: &'a str, started: ImagingEvent) -> Self {
        let exposure = Self {
            app_state,
            camera_id,
            ended: false,
        };
        exposure.announce(started, EventSeverity::Info);
        exposure
    }

    fn announce(&self, event: ImagingEvent, severity: EventSeverity) {
        self.app_state.publish_event(
            SkotiqEvent::new(
                severity,
                EventCategory::Imaging,
                EventPayload::Imaging(event),
            )
            .for_device(self.camera_id),
        );
    }

    /// The frame is downloaded and stored.
    fn complete(&mut self) {
        self.ended = true;
        self.announce(
            ImagingEvent::ExposureComplete { success: true },
            EventSeverity::Info,
        );
    }

    /// The exposure failed for the reason [`DeviceError`] gives.
    fn fail(&mut self, error: &DeviceError) {
        self.ended = true;
        self.announce(
            ImagingEvent::ExposureFailed {
                error: error.to_string(),
            },
            EventSeverity::Error,
        );
    }

    /// The operator aborted the exposure.
    fn cancel(&mut self) {
        self.ended = true;
        self.announce(ImagingEvent::ExposureCancelled, EventSeverity::Info);
    }
}

impl Drop for AnnouncedExposure<'_> {
    fn drop(&mut self) {
        if !self.ended {
            self.announce(ImagingEvent::ExposureCancelled, EventSeverity::Info);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn each_cameras_exposure_events_name_that_camera() {
        let state = crate::state::AppState::new();
        let mut events = state.event_bus.subscribe();
        let started = || ImagingEvent::ExposureStarted {
            duration_secs: 1.0,
            frame_type: crate::device::FrameType::Light,
        };

        let mut main = AnnouncedExposure::start(&state, "main-camera", started());
        let guide = AnnouncedExposure::start(&state, "guide-camera", started());
        main.complete();
        drop(guide);

        let mut seen = Vec::new();
        while let Ok(event) = events.try_recv() {
            seen.push(event.device_id.clone());
        }
        assert_eq!(
            seen,
            ["main-camera", "guide-camera", "main-camera", "guide-camera"]
                .map(|id| Some(id.to_string()))
        );
    }

    #[tokio::test]
    async fn a_hung_guide_camera_abort_releases_the_loop_within_its_bound() {
        let bound = Duration::from_millis(50);
        let released = tokio::time::timeout(
            Duration::from_secs(5),
            abort_late_guide_exposure(
                "guide-camera",
                std::future::pending::<Result<(), DeviceOpError>>(),
                bound,
            ),
        )
        .await;
        assert!(released.is_ok(), "the guide loop waited on the hung abort");
    }
}
