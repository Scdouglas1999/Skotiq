//! A Science Photometry node judges and dates each frame from the frame it
//! took.

use super::*;
use crate::node::progress::{ProgressDetail, ProgressUpdate};
use crate::{PhotometryQualityGates, SciencePhotometryConfig};

fn photometry(count: u32) -> SciencePhotometryConfig {
    SciencePhotometryConfig {
        target_designation: "V0376 Per".to_string(),
        reference_stars: Vec::new(),
        max_cadence_gap_secs: 0.0,
        filter: "Clear".to_string(),
        exposure_secs: 0.2,
        count,
        reduce_live: true,
        apply_differential: false,
        quality: PhotometryQualityGates {
            min_snr: 50.0,
            max_fwhm_arcsec: 5.0,
            require_all_refs_visible: false,
            max_airmass: 0.0,
        },
        gain: None,
        offset: None,
        binning: Binning::One,
    }
}

struct PhotometryFrame {
    number: u32,
    fwhm_arcsec: Option<f64>,
    snr: Option<f64>,
    mjd_obs: f64,
    accepted: bool,
    reject_reason: Option<String>,
}

/// Run a photometry node on a rig whose frames measure `hfr` px and `snr`,
/// with grading off and the wheel already on its filter; the frames it
/// reports.
async fn run_photometry(
    hfr: f64,
    snr: f64,
    config: SciencePhotometryConfig,
    before: impl FnOnce(&mut crate::node::context::ExecutionContext),
) -> (NodeStatus, Vec<PhotometryFrame>) {
    run_photometry_on(
        ScriptedDomeRotatorOps::new()
            .with_scripted_frame_metrics(hfr, 40, 0.1)
            .with_scripted_frame_snr(snr),
        config,
        before,
    )
    .await
}

async fn run_photometry_on(
    ops: ScriptedDomeRotatorOps,
    config: SciencePhotometryConfig,
    before: impl FnOnce(&mut crate::node::context::ExecutionContext),
) -> (NodeStatus, Vec<PhotometryFrame>) {
    let scratch = scratch_dir("photometry");
    let ops = Arc::new(ops);
    let mut ec = expose_node_execution_ctx(ops, scratch.0.clone()).await;
    ec.current_filter = Some(config.filter.clone());
    let mut ts = crate::triggers::TriggerState::new();
    ts.set_max_sun_altitude_degrees(live_sun_alt() + 5.0);
    ec.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(ts)));
    *ec.run.last_plate_solve.write().await = Some(crate::device_ops::PlateSolveResult {
        ra_degrees: 10.0,
        dec_degrees: 40.0,
        pixel_scale: 1.2,
        rotation: 0.0,
        up_position_angle_deg: 0.0,
        success: true,
        wcs: None,
    });
    let updates: Arc<std::sync::Mutex<Vec<ProgressUpdate>>> = Arc::default();
    let sink = updates.clone();
    ec.progress_callback = Some(Arc::new(move |u| sink.lock().unwrap().push(u)));
    before(&mut ec);

    let status = crate::node::runtime::run_instruction(
        "photometry",
        &NodeType::SciencePhotometry(config),
        &mut ec,
    )
    .await;
    let frames = updates
        .lock()
        .unwrap()
        .iter()
        .filter_map(|u| match &u.detail {
            Some(ProgressDetail::PhotometryFrame {
                frame,
                fwhm_arcsec,
                snr,
                mjd_obs,
                accepted,
                reject_reason,
                ..
            }) => Some(PhotometryFrame {
                number: *frame,
                fwhm_arcsec: *fwhm_arcsec,
                snr: *snr,
                mjd_obs: *mjd_obs,
                accepted: *accepted,
                reject_reason: reject_reason.clone(),
            }),
            _ => None,
        })
        .collect();
    (status, frames)
}

/// With grading off (the default) each frame is judged on its own FWHM and
/// SNR: a sharp, bright frame passes the gates.
#[tokio::test]
async fn each_frame_is_judged_on_its_own_fwhm_and_snr() {
    let (status, frames) = run_photometry(1.5, 80.0, photometry(2), |_| {}).await;

    assert_eq!(status, NodeStatus::Success);
    assert_eq!(frames.len(), 2);
    for frame in &frames {
        assert_eq!(frame.snr, Some(80.0));
        let fwhm = frame.fwhm_arcsec.expect("the frame's FWHM");
        assert!((fwhm - 2.0 * 1.5 * 1.2).abs() < 1e-9, "{fwhm}");
        assert!(frame.accepted, "{:?}", frame.reject_reason);
    }
}

/// A frame whose own SNR is low is rejected for it, whatever its FWHM.
#[tokio::test]
async fn a_faint_frame_is_rejected_for_its_snr() {
    let (_, frames) = run_photometry(1.5, 20.0, photometry(1), |_| {}).await;

    assert_eq!(frames.len(), 1);
    assert!(!frames[0].accepted);
    assert_eq!(
        frames[0].reject_reason.as_deref(),
        Some("SNR 20.0 below threshold 50.0")
    );
}

/// A frame held before it starts (here by the operator's Pause) is dated
/// from when its exposure began, not from when the node asked for it.
#[tokio::test]
async fn a_frame_held_before_it_starts_is_dated_from_its_exposure() {
    let asked_at = chrono::Utc::now();
    let (status, frames) = run_photometry(1.5, 80.0, photometry(1), |ec| {
        ec.is_paused.store(true, Ordering::Relaxed);
        let paused = ec.is_paused.clone();
        let resume = ec.resume_notify.clone();
        tokio::spawn(async move {
            tokio::time::sleep(std::time::Duration::from_secs(2)).await;
            paused.store(false, Ordering::Relaxed);
            resume.notify_waiters();
        });
    })
    .await;

    assert_eq!(status, NodeStatus::Success);
    let asked_mjd = crate::node::instructions::science_photometry::unix_to_mjd(
        asked_at.timestamp_millis() as f64 / 1000.0,
    );
    let late_secs = (frames[0].mjd_obs - asked_mjd) * 86_400.0;
    assert!(
        late_secs >= 2.0,
        "mid-exposure stamped {late_secs:.2} s after the node asked for the frame"
    );
}

/// A burst a stop cut short, restored from the run's checkpoint, continues
/// with its next frame.
#[tokio::test]
async fn a_resumed_burst_continues_with_its_next_frame() {
    let (status, frames) = run_photometry(1.5, 80.0, photometry(5), |ec| {
        ec.science_photometry_states.try_write().unwrap().insert(
            "photometry".to_string(),
            crate::PhotometryCheckpoint {
                last_frame_start_unix_secs: None,
                frames_captured: 3,
                cadence_breaks: 0,
            },
        );
    })
    .await;

    assert_eq!(status, NodeStatus::Success);
    let numbers: Vec<u32> = frames.iter().map(|f| f.number).collect();
    assert_eq!(numbers, vec![4, 5]);
}

/// A burst that ended, here by finishing, leaves nothing for the next run of
/// the node to continue.
#[tokio::test]
async fn a_finished_burst_leaves_nothing_to_continue() {
    let states = Arc::new(std::sync::Mutex::new(None));
    let seen = states.clone();
    let (status, _) = run_photometry(1.5, 80.0, photometry(2), move |ec| {
        *seen.lock().unwrap() = Some(ec.science_photometry_states.clone());
    })
    .await;

    assert_eq!(status, NodeStatus::Success);
    let states = states.lock().unwrap().clone().unwrap();
    assert!(states.try_read().unwrap().is_empty());
}

/// With no plate solve and no optics the frame's FWHM in arcseconds is
/// unknown: the FWHM gate does not judge it, and its SNR still does.
#[tokio::test]
async fn a_frame_whose_scale_is_unknown_is_not_rejected_for_its_fwhm() {
    let (status, frames) = run_photometry(1.5, 80.0, photometry(2), |ec| {
        *ec.run.last_plate_solve.try_write().unwrap() = None;
    })
    .await;

    assert_eq!(status, NodeStatus::Success);
    assert_eq!(frames.len(), 2);
    for frame in &frames {
        assert_eq!(frame.fwhm_arcsec, None);
        assert!(frame.accepted, "{:?}", frame.reject_reason);
    }
}

/// With no plate solve the frame's scale comes from the optics: the camera's
/// pixel size and the telescope's focal length, at the burst's binning.
#[tokio::test]
async fn without_a_solve_the_fwhm_is_scaled_by_the_optics() {
    let ops = ScriptedDomeRotatorOps::new()
        .with_scripted_frame_metrics(1.5, 40, 0.1)
        .with_scripted_frame_snr(80.0)
        .with_pixel_size_um(3.76);
    let (_, frames) = run_photometry_on(ops, photometry(1), |ec| {
        *ec.run.last_plate_solve.try_write().unwrap() = None;
        ec.run.identity.telescope_focal_length_mm = Some(400.0);
    })
    .await;

    let fwhm = frames[0].fwhm_arcsec.expect("the optics give a scale");
    let scale = 206.264_806 * 3.76 / 400.0;
    assert!((fwhm - 2.0 * 1.5 * scale).abs() < 1e-3, "{fwhm}");
}
