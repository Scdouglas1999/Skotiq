use crate::api::polar_alignment::events::{emit_polar_status, ScreenReport};
use crate::api::polar_alignment::run_control::{try_admit_polar_run, POLAR_RUN};
use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use crate::roles::RigRole;
use crate::state::get_state;
use skotiq_sequencer::{NodeStatus, PolarAlignConfig, PolarAlignStep};

/// Start three-point polar alignment on the polar camera and mount.
///
/// The run (`skotiq_sequencer::perform_polar_alignment`) captures and solves
/// three points at different mount rotations, fits the rotation axis, then
/// reports the live error while the operator adjusts. Its status lines and
/// measurements arrive as polar alignment events.
#[allow(clippy::too_many_arguments)]
pub async fn api_start_polar_alignment(
    exposure_time: f64,
    step_size: f64,
    binning: i32,
    is_north: bool,
    manual_rotation: bool,
    rotate_east: bool,
    gain: Option<i32>,
    offset: Option<i32>,
    solve_timeout: Option<f64>,
    start_from_current: Option<bool>,
    auto_complete_threshold: Option<f64>,
) -> Result<(), SkotiqError> {
    // Held through task-handle publication so Stop cannot clear ownership in
    // the admission→spawn gap and leave an untracked task running.
    let _control = POLAR_RUN.control().await;

    let run = try_admit_polar_run().await?;

    tracing::info!(
        "Starting polar alignment: exposure={}s, step={}°, binning={}, north={}, manual={}, east={}",
        exposure_time, step_size, binning, is_north, manual_rotation, rotate_east
    );

    let camera_id = get_device_manager()
        .rig_device(RigRole::PolarCamera, None)
        .await
        .ok_or_else(|| SkotiqError::device_not_found("No camera connected".to_string()))?;
    let mount_id = get_device_manager()
        .rig_device(RigRole::PolarMount, None)
        .await
        .ok_or_else(|| SkotiqError::device_not_found("No mount connected".to_string()))?;

    // The physical altitude/azimuth correction directions need the observer's
    // horizontal frame, even when measuring from the current pointing.
    let location = get_state()
        .get_observer_location()
        .map_err(|e| {
            SkotiqError::operation_failed(format!("Failed to read observer location: {}", e))
        })?
        .ok_or_else(|| {
            SkotiqError::operation_failed(
                "Observer latitude/longitude is required for polar alignment correction directions. \
                 Set your site location before starting."
                    .to_string(),
            )
        })?;

    // `None` gain/offset take the camera's stated values, never 0.
    let config = PolarAlignConfig {
        step_size,
        exposure_time,
        solve_timeout: solve_timeout.unwrap_or(skotiq_sequencer::DEFAULT_POLAR_SOLVE_TIMEOUT_SECS),
        manual_rotation,
        rotate_east,
        gain,
        offset,
        binning: Some(binning),
        start_from_current: start_from_current.unwrap_or(true),
        is_north,
        auto_complete_threshold: auto_complete_threshold.unwrap_or(1.0),
    };
    let ctx = run.context(|rig| {
        rig.camera_id = Some(camera_id);
        rig.mount_id = Some(mount_id);
        rig.latitude = Some(location.latitude);
        rig.longitude = Some(location.longitude);
    });

    let handle = crate::util::supervisor::spawn_supervised_oneshot(
        "polar_align_monitor",
        async move {
            let result =
                skotiq_sequencer::perform_polar_alignment(&config, &ctx, &ScreenReport).await;
            if result.status == NodeStatus::Failure {
                let message = result
                    .message
                    .as_deref()
                    .unwrap_or("Polar alignment failed");
                tracing::error!("Polar alignment failed: {}", message);
                emit_polar_status(PolarAlignStep::Failed, &format!("Error: {}", message), 0);
            }
            drop(run);
        },
        // A panic drops the run, and its admission with it.
        Some(move |panic_msg: &str| {
            emit_polar_status(
                PolarAlignStep::Failed,
                &format!("Polar alignment crashed: {panic_msg}"),
                0,
            );
        }),
    );

    POLAR_RUN.store(handle).await;

    Ok(())
}
