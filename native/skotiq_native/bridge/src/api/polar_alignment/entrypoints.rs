use crate::api::polar_alignment::events::{emit_polar_error, emit_polar_status};
use crate::api::polar_alignment::run_control::{try_admit_polar_run, POLAR_RUN};
use crate::device_manager::get_device_manager;
use crate::error::SkotiqError;
use crate::event::bus::{EventPayload, SkotiqEvent};
use crate::event::equipment::{EventCategory, EventSeverity};
use crate::event::imaging::PolarAlignmentImageEvent;
use crate::roles::RigRole;
use crate::state::get_state;
use crate::util::one_shot::StopEnd;
use skotiq_sequencer::PolarAlignStep;

/// Stop the polar alignment process, three-point or all-sky.
///
/// Returns only once the run has ended: it is asked to stop, then aborted
/// if it has not ended within the grace. When the end cannot be confirmed the
/// stop fails, idle is not published, and a new start stays refused until the
/// run has ended.
pub async fn api_stop_polar_alignment() -> Result<(), SkotiqError> {
    if POLAR_RUN.stop("Polar alignment").await? == StopEnd::Stopped {
        emit_polar_status(PolarAlignStep::Stopped, "Stopped", 0);
    }
    Ok(())
}

/// The operator has turned the mount by hand for a three-point run with
/// manual rotation: the run goes on to the next point without waiting out
/// the rest of the rotation's time.
pub async fn api_polar_alignment_rotation_done() -> Result<(), SkotiqError> {
    skotiq_sequencer::manual_rotation_done();
    Ok(())
}

// All-sky polar alignment (SharpCap-style)

/// Start all-sky polar alignment.
///
/// Unlike TPPA this routine does not require the celestial pole region to
/// be visible. It takes a single exposure anywhere in the sky, plate-solves
/// it to anchor a baseline, then re-solves every `iteration_cadence_secs`
/// to measure drift relative to that baseline. From the drift signature
/// and the observer's geographic location it recovers the polar-axis
/// azimuth and altitude error.
///
/// Alignment auto-completes once the total error stays under
/// `acceptance_threshold_arcsec` for 3 seconds; 30″ is the default and is good
/// for ~3-minute unguided subs. `iteration_cadence_secs` defaults to 3 s.
///
/// Fails with `SkotiqError::operation_failed` when no plate solver is
/// installed, no camera or mount is connected, or the observer location is not
/// configured.
pub async fn api_start_all_sky_polar_alignment(
    exposure_time: f64,
    solve_timeout: f64,
    binning: i32,
    is_north: bool,
    acceptance_threshold_arcsec: f64,
    iteration_cadence_secs: f64,
    gain: Option<i32>,
    offset: Option<i32>,
) -> Result<(), SkotiqError> {
    use skotiq_sequencer::all_sky_polar::{
        perform_all_sky_polar_alignment, AllSkyPolarAlignConfig, PolarAlignError,
    };

    let _control = POLAR_RUN.control().await;

    // Fail loudly if the plate solver isn't installed — the all-sky
    // algorithm is plate-solve-only by design.
    if !skotiq_platesolve::is_solver_available() {
        return Err(SkotiqError::operation_failed(
            "Plate solver required — install ASTAP and re-run all-sky polar alignment".to_string(),
        ));
    }

    let run = try_admit_polar_run().await?;

    tracing::info!(
        "Starting all-sky polar alignment: exposure={}s, threshold={}\", cadence={}s, north={}",
        exposure_time,
        acceptance_threshold_arcsec,
        iteration_cadence_secs,
        is_north
    );

    let camera_id = get_device_manager()
        .rig_device(RigRole::PolarCamera, None)
        .await
        .ok_or_else(|| SkotiqError::device_not_found("No camera connected".to_string()))?;
    let mount_id = get_device_manager()
        .rig_device(RigRole::PolarMount, None)
        .await
        .ok_or_else(|| SkotiqError::device_not_found("No mount connected".to_string()))?;

    // Observer location is mandatory for the horizontal-frame projection.
    let location = get_state()
        .get_observer_location()
        .map_err(|e| {
            SkotiqError::operation_failed(format!("Failed to read observer location: {}", e))
        })?
        .ok_or_else(|| {
            SkotiqError::operation_failed(
                "Observer latitude/longitude is required for all-sky polar alignment".to_string(),
            )
        })?;

    let config = AllSkyPolarAlignConfig {
        exposure_time,
        solve_timeout,
        gain,
        offset,
        binning: Some(binning),
        is_north,
        acceptance_threshold_arcsec,
        iteration_cadence_secs,
    };

    let ctx = run.context(|rig| {
        rig.camera_id = Some(camera_id);
        rig.mount_id = Some(mount_id);
        rig.latitude = Some(location.latitude);
        rig.longitude = Some(location.longitude);
    });

    let align_handle = tokio::spawn(async move {
        let status_cb = |status: String, _progress: Option<f64>| {
            emit_polar_status(PolarAlignStep::Adjust, &status, 0);
        };
        let image_cb = |image_data: skotiq_sequencer::PolarAlignmentImageData| {
            get_state().publish_event(SkotiqEvent::new(
                EventSeverity::Info,
                EventCategory::PolarAlignment,
                EventPayload::PolarAlignmentImage(PolarAlignmentImageEvent {
                    image_data: image_data.image_data,
                    width: image_data.width,
                    height: image_data.height,
                    solved_ra: image_data.solved_ra,
                    solved_dec: image_data.solved_dec,
                    point: image_data.point,
                    phase: image_data.phase,
                }),
            ));
        };
        let error_cb = |result: &skotiq_sequencer::PolarAlignResult| {
            emit_polar_error(
                result.azimuth_error,
                result.altitude_error,
                result.total_error,
                result.current_ra,
                result.current_dec,
                result.target_ra,
                result.target_dec,
            );
        };

        let result =
            perform_all_sky_polar_alignment(&config, &ctx, status_cb, image_cb, error_cb).await;

        match result {
            Ok(()) => {
                emit_polar_status(
                    PolarAlignStep::Complete,
                    "All-sky polar alignment complete",
                    0,
                );
            }
            Err(PolarAlignError::Cancelled) => {
                emit_polar_status(PolarAlignStep::Stopped, "Stopped", 0);
            }
            Err(PolarAlignError::SolverUnavailable) => {
                emit_polar_status(
                    PolarAlignStep::Failed,
                    "Plate solver required — install ASTAP and re-run all-sky polar alignment",
                    0,
                );
                tracing::error!("All-sky polar alignment aborted: plate solver not available");
            }
            Err(e) => {
                emit_polar_status(PolarAlignStep::Failed, &format!("Error: {}", e), 0);
                tracing::error!("All-sky polar alignment failed: {}", e);
            }
        }

        drop(run);
    });

    POLAR_RUN.store(align_handle).await;

    Ok(())
}
