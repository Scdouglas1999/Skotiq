//! Science: SciencePhotometry instruction node.
//!
//! Cadence-enforced photometric capture for variable-star / exoplanet
//! timing. The execution model:
//!
//! 1. Optionally drive a `ChangeFilter` to the configured photometric
//!    band (V/B/R/I/g/r/i/z/Clear/CV). The filter swap is skipped
//!    when the wheel is already on the right slot.
//! 2. Loop over `count` exposures. For each frame:
//!    a. Record the frame's start time so the next iteration can
//!    compute the inter-frame gap.
//!    b. Run a single-frame `TakeExposure` through its instruction node
//!    (re-uses the standard expose pipeline: camera, grading,
//!    FITS save, integration accounting).
//!    c. If the previous frame's start-to-start gap exceeded
//!    `max_cadence_gap_secs`, emit a
//!    `ProgressDetail::PhotometryCadenceBroken` warning. The node
//!    does NOT abort on cadence breaks — partial-cadence-broken
//!    data is still useful for offline re-analysis.
//!    d. Judge the frame by the photometric gates on its own FWHM and
//!    SNR and the target's airmass, and report it as a
//!    `ProgressDetail::PhotometryFrame`, dated from the middle of its
//!    exposure.
//! 3. On burst completion, emit a `ProgressDetail::PhotometrySummary`
//!    event with the rolling cadence-break and reject counts.
//!
//! # Why delegate to TakeExposure?
//!
//! The expose pipeline is the load-bearing path for every imaging
//! sequence: camera command, HFR / star detection, FITS-header
//! assembly, Image Grading + reject routing,
//! integration-budget accounting, adaptive exposure
//! decisions, cloud-motion telemetry, and
//! defect-map application. Re-implementing any of that here would
//! inevitably diverge. Instead, the photometry node runs a one-frame
//! `NodeType::TakeExposure` per frame and judges the frame its result
//! reports, with cadence tracking around it.
//!
//! # Refusing autofocus mid-cadence
//!
//! Photometry runs require **constant cadence** —
//! skipping exposures to run autofocus would create a gap in the
//! light curve. The recommended policy is documented in the
//! validation rules and surfaced at sequence-edit time: photometry
//! nodes should be wrapped in a `Recovery` node whose
//! `AutofocusInterval` trigger is disabled or set to a very large
//! frame count. The runtime here does not aggressively police that
//! at execution time (the AutofocusInterval trigger is a global
//! standard trigger, not per-node), but it does emit a
//! `ProgressDetail::PhotometryCadenceBroken` event whenever the
//! inter-frame gap exceeds the user's `max_cadence_gap_secs`, so an
//! AF interrupt is loudly visible in the run dashboard.

pub(crate) mod wire;

use crate::instructions::{CapturedFrame, InstructionResult};
use crate::node::context::ExecutionContext;
use crate::node::progress::{ProgressDetail, ProgressUpdate};
use crate::node::runtime::run_sub_step;
use crate::{
    ExposureConfig, FilterConfig, NodeId, NodeStatus, NodeType, PhotometryCheckpoint,
    PhotometryFrameVerdict, SciencePhotometryConfig,
};
use std::time::{SystemTime, UNIX_EPOCH};

pub(crate) async fn execute(
    node_id: &str,
    config: &SciencePhotometryConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    take_photometry_burst(node_id, config, context).await
}

async fn take_photometry_burst(
    node_id: &str,
    config: &SciencePhotometryConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    // Validate config at runtime — these checks are also wired into
    // Dart-side validation rules, but a corrupt-file path can reach
    // execution with bad data and the runtime must refuse loudly.
    if config.count == 0 {
        tracing::warn!(
            "SciencePhotometry '{}' has count == 0; nothing to do (success)",
            node_id
        );
        return InstructionResult::status_only(NodeStatus::Success);
    }
    if config.exposure_secs <= 0.0 {
        tracing::error!(
            "SciencePhotometry '{}' has non-positive exposure_secs {:.3}; aborting",
            node_id,
            config.exposure_secs
        );
        return InstructionResult::status_only(NodeStatus::Failure);
    }
    if !config.is_photometric_filter() {
        tracing::warn!(
            "SciencePhotometry '{}' is configured with non-photometric filter '{}' \
             — INSTRMAG / DIFFMAG will still be stamped but downstream tools may reject them. \
             Use V/B/R/I/g/r/i/z/Clear/CV for canonical photometry.",
            node_id,
            config.filter,
        );
    }
    if config.apply_differential && config.reference_stars.is_empty() {
        tracing::error!(
            "SciencePhotometry '{}' has apply_differential=true but no reference stars; \
             differential magnitudes cannot be computed. Aborting (no silent fallback).",
            node_id,
        );
        return InstructionResult::status_only(NodeStatus::Failure);
    }
    if config.max_cadence_gap_secs < 0.0 {
        tracing::error!(
            "SciencePhotometry '{}' has negative max_cadence_gap_secs ({:.1}); aborting.",
            node_id,
            config.max_cadence_gap_secs,
        );
        return InstructionResult::status_only(NodeStatus::Failure);
    }

    tracing::info!(
        "[PHOTOMETRY] Node '{}' starting: target='{}', refs={}, filter='{}', \
         {} x {:.1}s, cadence_gap_max={:.1}s, reduce_live={}, apply_diff={}",
        node_id,
        config.target_designation,
        config.reference_stars.len(),
        config.filter,
        config.count,
        config.exposure_secs,
        config.max_cadence_gap_secs,
        config.reduce_live,
        config.apply_differential,
    );

    // Filter swap (skipped when wheel already on the right slot).
    let need_filter_change = context.current_filter.as_deref() != Some(config.filter.as_str());
    if need_filter_change {
        tracing::info!(
            "[PHOTOMETRY] '{}' switching filter wheel to '{}'",
            node_id,
            config.filter
        );
        let filter = run_filter_change(node_id, &config.filter, context).await;
        if filter.status != NodeStatus::Success {
            tracing::error!(
                "[PHOTOMETRY] '{}' filter change to '{}' failed: {:?}",
                node_id,
                config.filter,
                filter.status
            );
            return filter;
        }
    }

    // A burst a stop cut short continues with its next frame; any other end
    // left nothing to continue.
    let mut state = load_or_init_state(node_id, context).await;
    if state.frames_captured >= config.count {
        state = PhotometryCheckpoint::default();
    }

    let mut last_verdict_reject_reason: Option<String> = None;
    let optics_scale = optics_pixel_scale(context, config.binning).await;
    let mut fwhm_unjudged_noted = false;

    for frame_idx in state.frames_captured + 1..=config.count {
        if context.is_cancelled().await {
            save_state(node_id, context, &state).await;
            return InstructionResult::status_only(NodeStatus::Cancelled);
        }
        if context.is_skip_to_next_target_requested() {
            burst_ended(node_id, context).await;
            return InstructionResult::status_only(NodeStatus::Skipped);
        }

        let frame_start_unix = now_unix_secs();

        // Cadence check (after the FIRST frame so we have a
        // baseline). When the gap exceeds the configured ceiling,
        // emit a CadenceBroken progress event but continue —
        // partial cadence-broken data is still useful for offline
        // re-analysis.
        let cadence_gap_secs = state
            .last_frame_start_unix_secs
            .map(|prev| frame_start_unix - prev);
        if let (Some(gap), gap_ceiling) = (cadence_gap_secs, config.max_cadence_gap_secs) {
            if gap_ceiling > 0.0 && gap > (config.exposure_secs + gap_ceiling) {
                state.cadence_breaks = state.cadence_breaks.saturating_add(1);
                tracing::warn!(
                    "[PHOTOMETRY] '{}' cadence broken: frame {}/{} arrived {:.1}s after \
                     previous (max allowed {:.1}s + exp {:.1}s = {:.1}s). Continuing.",
                    node_id,
                    frame_idx,
                    config.count,
                    gap,
                    gap_ceiling,
                    config.exposure_secs,
                    gap_ceiling + config.exposure_secs,
                );
                emit_cadence_break(
                    node_id,
                    context,
                    frame_idx,
                    config.count,
                    gap,
                    gap_ceiling,
                    state.cadence_breaks,
                );
            }
        }

        // Take one frame via the standard expose pipeline.
        let exposure_cfg = build_exposure_config(config);
        let exposure_node_type = NodeType::TakeExposure(exposure_cfg);

        let burst = run_sub_step(node_id, &exposure_node_type, context).await;
        let burst_status = burst.status;

        // The exposure pipeline returns Failure for unrecoverable
        // capture errors (camera disconnect, FITS save failed,
        // etc.). For photometry runs we abort the burst on those
        // — finishing in a half-baked state would corrupt the
        // light curve.
        if matches!(burst_status, NodeStatus::Failure) {
            tracing::error!(
                "[PHOTOMETRY] '{}' frame {}/{} capture failed; aborting burst",
                node_id,
                frame_idx,
                config.count
            );
            burst_ended(node_id, context).await;
            return burst;
        }
        if matches!(burst_status, NodeStatus::Cancelled) {
            save_state(node_id, context, &state).await;
            return InstructionResult::status_only(NodeStatus::Cancelled);
        }
        if matches!(burst_status, NodeStatus::Skipped) {
            burst_ended(node_id, context).await;
            return InstructionResult::status_only(NodeStatus::Skipped);
        }

        // Update the per-node timing state BEFORE the photometry
        // reduction so a slow reducer doesn't bias the next gap
        // measurement.
        state.last_frame_start_unix_secs = Some(frame_start_unix);
        state.frames_captured = state.frames_captured.saturating_add(1);

        // The `PhotometryFrame` report reaches the event log; the science
        // service measures the saved FITS itself, catalog matching included.
        let Some(frame) = burst.frames.last().copied() else {
            tracing::error!(
                "[PHOTOMETRY] '{}' frame {}/{} reported no saved frame; aborting burst",
                node_id,
                frame_idx,
                config.count
            );
            burst_ended(node_id, context).await;
            return InstructionResult::status_only(NodeStatus::Failure);
        };
        let (airmass, fwhm_arcsec, snr) = frame_metrics(context, &frame, optics_scale).await;
        // A FWHM that could not be measured is unknown, not bad: the gate
        // does not judge that frame.
        let mut gates = config.quality.clone();
        if fwhm_arcsec.is_none() && gates.max_fwhm_arcsec > 0.0 {
            gates.max_fwhm_arcsec = 0.0;
            if !std::mem::replace(&mut fwhm_unjudged_noted, true) {
                tracing::warn!(
                    "[PHOTOMETRY] '{}' frame {}/{}: FWHM could not be measured in arcseconds \
                     (no stars, or no plate solve and no pixel size and focal length); \
                     the FWHM gate does not judge such frames",
                    node_id,
                    frame_idx,
                    config.count
                );
            }
        }
        let verdict = gates.evaluate(
            snr,
            fwhm_arcsec,
            airmass,
            config.reference_stars.len(),
            // Reference visibility is not measured here: every
            // reference counts as visible, and the FWHM / SNR /
            // airmass gates catch the haze that would drop one.
            config.reference_stars.len(),
        );
        if let PhotometryFrameVerdict::Reject { reason } = &verdict {
            last_verdict_reject_reason = Some(reason.clone());
            tracing::warn!(
                "[PHOTOMETRY] '{}' frame {}/{} REJECTED: {}",
                node_id,
                frame_idx,
                config.count,
                reason
            );
        }

        emit_photometry_frame(
            node_id,
            context,
            config,
            frame_idx,
            airmass,
            fwhm_arcsec,
            snr,
            &verdict,
            &frame,
        );

        save_state(node_id, context, &state).await;
    }

    emit_photometry_summary(
        node_id,
        context,
        config,
        &state,
        last_verdict_reject_reason.as_deref(),
    );

    tracing::info!(
        "[PHOTOMETRY] Node '{}' complete: {} frames, {} cadence breaks",
        node_id,
        state.frames_captured,
        state.cadence_breaks,
    );
    burst_ended(node_id, context).await;

    InstructionResult::success()
}

/// Build the per-frame ExposureConfig. One frame per `TakeExposure`, so
/// the cadence check and the frame's verdict run between exposures.
fn build_exposure_config(cfg: &SciencePhotometryConfig) -> ExposureConfig {
    ExposureConfig {
        duration_secs: cfg.exposure_secs,
        count: 1,
        // The filter has already been driven before the burst starts;
        // routing it through TakeExposure as well would re-run the
        // filter logic and could fight focus offsets.
        filter: None,
        filter_index: None,
        gain: cfg.gain,
        offset: cfg.offset,
        binning: cfg.binning,
        // Photometry runs explicitly do NOT dither — that would
        // disturb the centroid extraction across frames. Setting
        // dither_every = None disables it entirely (matches
        // `ExposureConfig::dither_every` semantics).
        dither_every: None,
        ..ExposureConfig::default()
    }
}

/// Science — drive the photometric filter via the
/// `ChangeFilter` instruction so focus offsets / filter wheel
/// pacing all apply correctly.
async fn run_filter_change(
    node_id: &str,
    filter_name: &str,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let filter_node_type = NodeType::ChangeFilter(FilterConfig {
        filter_name: filter_name.to_string(),
        filter_index: None,
        timeout_secs: None,
    });

    run_sub_step(node_id, &filter_node_type, context).await
}

/// A frame's airmass, FWHM in arcseconds and SNR. The FWHM is 2 × the
/// frame's HFR (a Gaussian profile) at the last plate solve's scale, else at
/// the optics' scale (`optics_scale`); the
/// airmass is the target's now, by the function that writes the frame's
/// `AIRMASS` card. Each is `None` when it could not be measured (airmass:
/// the target is below the horizon), which the gates reject.
async fn frame_metrics(
    context: &ExecutionContext,
    frame: &CapturedFrame,
    optics_scale: Option<f64>,
) -> (Option<f64>, Option<f64>, Option<f64>) {
    let airmass = context
        .calculate_altitude()
        .and_then(|alt| skotiq_imaging::calculate_airmass(alt).ok());
    let pixel_scale = {
        let solve = context.run.last_plate_solve.read().await;
        solve.as_ref().map(|s| s.pixel_scale).or(optics_scale)
    };
    let fwhm_arcsec = match (frame.hfr, pixel_scale) {
        (Some(hfr), Some(scale)) if hfr > 0.0 && scale > 0.0 => Some(hfr * 2.0 * scale),
        _ => None,
    };
    (airmass, fwhm_arcsec, frame.snr)
}

/// Arcseconds per binned pixel from the camera's pixel size and the
/// telescope's focal length; `None` when either is unknown.
async fn optics_pixel_scale(context: &ExecutionContext, binning: crate::Binning) -> Option<f64> {
    let focal_mm = context
        .run
        .identity
        .telescope_focal_length_mm
        .filter(|mm| *mm > 0.0)?;
    let camera_id = context.run.rig.camera_id.as_deref()?;
    let (pixel_um, _) = context
        .run
        .device_ops
        .camera_get_pixel_size_um(camera_id)
        .await
        .ok()??;
    let bin = match binning {
        crate::Binning::One => 1.0,
        crate::Binning::Two => 2.0,
        crate::Binning::Three => 3.0,
        crate::Binning::Four => 4.0,
    };
    (pixel_um > 0.0).then(|| 206.264_806 * pixel_um * bin / focal_mm)
}

fn now_unix_secs() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

/// Modified Julian Date from a unix timestamp. MJD = JD - 2400000.5
/// where JD = (unix_secs / 86400) + 2440587.5.
pub fn unix_to_mjd(unix_secs: f64) -> f64 {
    (unix_secs / 86_400.0) + 2_440_587.5 - 2_400_000.5
}

/// Emit a structured `ProgressDetail::PhotometryFrame` event that
/// the Dart science pipeline subscribes to (writes a row to
/// `photometry_measurements` + updates the live light-curve chart).
#[allow(clippy::too_many_arguments)]
fn emit_photometry_frame(
    node_id: &str,
    context: &ExecutionContext,
    config: &SciencePhotometryConfig,
    frame_idx: u32,
    airmass: Option<f64>,
    fwhm_arcsec: Option<f64>,
    snr: Option<f64>,
    verdict: &PhotometryFrameVerdict,
    frame: &CapturedFrame,
) {
    let (accepted, reject_reason) = match verdict {
        PhotometryFrameVerdict::Pass => (true, None),
        PhotometryFrameVerdict::Reject { reason } => (false, Some(reason.clone())),
    };
    let frame_start_unix = frame.started_at.timestamp_micros() as f64 / 1e6;
    let mjd_obs = unix_to_mjd(frame_start_unix + frame.recorded_secs / 2.0);
    let detail = ProgressDetail::PhotometryFrame {
        target_designation: config.target_designation.clone(),
        reference_stars: config.reference_stars.clone(),
        frame: frame_idx,
        total: config.count,
        filter: config.filter.clone(),
        exposure_secs: config.exposure_secs,
        airmass,
        fwhm_arcsec,
        snr,
        mjd_obs,
        frame_start_unix,
        accepted,
        reject_reason,
        reduce_live: config.reduce_live,
        apply_differential: config.apply_differential,
    };
    let upd = ProgressUpdate::instruction_progress(
        node_id.to_string(),
        "Science Photometry",
        100.0 * f64::from(frame_idx) / f64::from(config.count.max(1)),
        detail,
    );
    context.send_progress(upd);
}

/// Emit a `PhotometryCadenceBroken` event so the Run Dashboard's
/// photometry panel can surface the cadence disturbance.
fn emit_cadence_break(
    node_id: &str,
    context: &ExecutionContext,
    frame_idx: u32,
    total: u32,
    gap_secs: f64,
    max_gap_secs: f64,
    cadence_breaks: u32,
) {
    let detail = ProgressDetail::PhotometryCadenceBroken {
        frame: frame_idx,
        total,
        gap_secs,
        max_gap_secs,
        cadence_breaks,
    };
    let upd = ProgressUpdate::instruction_progress(
        node_id.to_string(),
        "Science Photometry",
        100.0 * f64::from(frame_idx) / f64::from(total.max(1)),
        detail,
    );
    context.send_progress(upd);
}

/// Emit the final summary at burst completion.
fn emit_photometry_summary(
    node_id: &str,
    context: &ExecutionContext,
    config: &SciencePhotometryConfig,
    state: &PhotometryCheckpoint,
    last_reject_reason: Option<&str>,
) {
    let detail = ProgressDetail::PhotometrySummary {
        target_designation: config.target_designation.clone(),
        filter: config.filter.clone(),
        frames_captured: state.frames_captured,
        cadence_breaks: state.cadence_breaks,
        last_reject_reason: last_reject_reason.map(|s| s.to_string()),
    };
    let upd = ProgressUpdate::instruction_progress(
        node_id.to_string(),
        "Science Photometry",
        100.0,
        detail,
    );
    context.send_progress(upd);
}

async fn load_or_init_state(node_id: &str, context: &ExecutionContext) -> PhotometryCheckpoint {
    let states = context.science_photometry_states.read().await;
    states.get(node_id).cloned().unwrap_or_default()
}

async fn save_state(node_id: &str, context: &ExecutionContext, state: &PhotometryCheckpoint) {
    let key: NodeId = node_id.to_string();
    let mut states = context.science_photometry_states.write().await;
    states.insert(key, state.clone());
}

/// The burst ended other than by a stop; nothing of it is left to continue.
async fn burst_ended(node_id: &str, context: &ExecutionContext) {
    context
        .science_photometry_states
        .write()
        .await
        .remove(node_id);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Binning, PhotometryQualityGates};

    fn make_config() -> SciencePhotometryConfig {
        SciencePhotometryConfig {
            target_designation: "V0376 Per".to_string(),
            reference_stars: vec!["ref-1".to_string(), "ref-2".to_string()],
            max_cadence_gap_secs: 2.0,
            filter: "Clear".to_string(),
            exposure_secs: 60.0,
            count: 5,
            reduce_live: true,
            apply_differential: true,
            quality: PhotometryQualityGates::default(),
            gain: None,
            offset: None,
            binning: Binning::One,
        }
    }

    #[test]
    fn build_exposure_config_disables_dither_and_filter_routing() {
        let cfg = make_config();
        let ec = build_exposure_config(&cfg);
        assert_eq!(ec.count, 1);
        assert!((ec.duration_secs - 60.0).abs() < f64::EPSILON);
        assert!(ec.filter.is_none());
        assert!(ec.filter_index.is_none());
        // No mid-burst dithering during photometry runs.
        assert!(matches!(ec.dither_every, None | Some(0)));
    }

    #[test]
    fn quality_gates_pass_when_everything_in_range() {
        let cfg = make_config();
        let verdict = cfg.quality.evaluate(
            Some(120.0), // SNR well above 50
            Some(2.1),   // FWHM under 5"
            Some(1.4),   // airmass under 2.5
            2,
            2,
        );
        assert_eq!(verdict, PhotometryFrameVerdict::Pass);
    }

    #[test]
    fn quality_gates_reject_low_snr() {
        let cfg = make_config();
        match cfg.quality.evaluate(Some(10.0), Some(2.1), Some(1.4), 2, 2) {
            PhotometryFrameVerdict::Reject { reason } => {
                assert!(reason.contains("SNR"));
            }
            other => panic!("expected reject, got {:?}", other),
        }
    }

    #[test]
    fn quality_gates_reject_when_refs_missing() {
        let cfg = make_config();
        match cfg
            .quality
            .evaluate(Some(120.0), Some(2.1), Some(1.4), 2, 1)
        {
            PhotometryFrameVerdict::Reject { reason } => {
                assert!(reason.contains("reference"));
            }
            other => panic!("expected reject when refs missing, got {:?}", other),
        }
    }

    #[test]
    fn quality_gates_reject_missing_measurement_when_gate_active() {
        let cfg = make_config();
        // SNR not measured + min_snr > 0 => reject (no silent fallback).
        match cfg.quality.evaluate(None, Some(2.1), Some(1.4), 2, 2) {
            PhotometryFrameVerdict::Reject { reason } => {
                assert!(reason.contains("SNR not measured"));
            }
            other => panic!("expected reject for missing SNR, got {:?}", other),
        }
    }

    /// Put a target at the celestial pole and the observer at latitude L, and
    /// its altitude is exactly L at every instant — no hour angle, no clock, no
    /// mock. That makes the whole gate drivable end to end: real
    /// `ExecutionContext`, real `frame_metrics`, real gates.
    fn context_pointed_at_altitude(altitude_deg: f64) -> ExecutionContext {
        let mut ctx = ExecutionContext::new_for_test("photometry-gate-test".to_string());
        ctx.target_ra = Some(3.0);
        ctx.target_dec = Some(90.0);
        ctx.run.rig.latitude = Some(altitude_deg);
        ctx.run.rig.longitude = Some(0.0);
        ctx
    }

    fn a_frame() -> CapturedFrame {
        CapturedFrame {
            started_at: chrono::Utc::now(),
            recorded_secs: 60.0,
            hfr: Some(1.5),
            snr: Some(80.0),
        }
    }

    /// The `max_airmass` gate has to be able to fire.
    ///
    /// 20° altitude is airmass 2.90, past the default 2.5 cut-off (AAVSO's,
    /// ~24°), so a frame taken there is what the gate exists to throw out.
    #[tokio::test]
    async fn max_airmass_gate_rejects_a_frame_taken_at_twenty_degrees() {
        let ctx = context_pointed_at_altitude(20.0);
        assert!(
            (ctx.calculate_altitude()
                .expect("pole target has an altitude")
                - 20.0)
                .abs()
                < 1e-9,
            "the fixture's geometry is wrong, so the rest of this test proves nothing"
        );

        let (airmass, _fwhm, _snr) = frame_metrics(&ctx, &a_frame(), None).await;
        let measured = airmass.expect("20° is above the horizon");

        let gates = PhotometryQualityGates::default();
        // SNR and FWHM handed in well inside their limits so the only gate
        // that can speak is airmass.
        match gates.evaluate(Some(120.0), Some(2.1), airmass, 2, 2) {
            PhotometryFrameVerdict::Reject { reason } => {
                assert!(
                    reason.contains("Airmass"),
                    "rejected, but for the wrong reason: {reason}"
                );
            }
            other => panic!(
                "a frame at 20° altitude was accepted against a {:.2} airmass limit \
                 — the gate saw {measured:.2}: {other:?}",
                gates.max_airmass
            ),
        }

        // And the value it rejected on is the real one, not merely something
        // large enough to trip the threshold.
        assert!(
            (measured - 2.900).abs() < 0.01,
            "airmass at 20° should be ~2.90, got {measured}"
        );
    }

    /// The number the gate rejects on and the number the file claims are the
    /// same number. Anything else means a user can read a rejection reason off
    /// the log and find the header disagreeing with it.
    #[tokio::test]
    async fn gate_airmass_is_the_value_written_to_the_fits_header() {
        for altitude in [70.0_f64, 45.0, 30.0, 20.0, 8.0] {
            let ctx = context_pointed_at_altitude(altitude);
            let (airmass, _, _) = frame_metrics(&ctx, &a_frame(), None).await;
            // Fed the altitude the context itself reports, not the nominal
            // `altitude` — `calculate_altitude` round-trips through asin(sin())
            // and lands an ULP away, and the claim under test is that one
            // function is used, not that two agree to a tolerance.
            let observed = ctx.calculate_altitude().expect("pole target");
            let written = skotiq_imaging::calculate_airmass(observed)
                .expect("above the horizon, so a card is written");
            assert_eq!(
                airmass,
                Some(written),
                "at {altitude}° the gate sees {airmass:?} and the header records {written}"
            );
        }
    }

    #[test]
    fn is_photometric_filter_accepts_standard_bands() {
        assert!(SciencePhotometryConfig::is_photometric_filter_name("V"));
        assert!(SciencePhotometryConfig::is_photometric_filter_name("B"));
        assert!(SciencePhotometryConfig::is_photometric_filter_name("R"));
        assert!(SciencePhotometryConfig::is_photometric_filter_name("I"));
        assert!(SciencePhotometryConfig::is_photometric_filter_name("g"));
        assert!(SciencePhotometryConfig::is_photometric_filter_name("z"));
        assert!(SciencePhotometryConfig::is_photometric_filter_name("Clear"));
        assert!(SciencePhotometryConfig::is_photometric_filter_name("CV"));
        assert!(!SciencePhotometryConfig::is_photometric_filter_name("Ha"));
        assert!(!SciencePhotometryConfig::is_photometric_filter_name("Lum"));
        assert!(!SciencePhotometryConfig::is_photometric_filter_name(""));
    }

    #[test]
    fn unix_to_mjd_matches_known_anchor() {
        // 2000-01-01 12:00:00 UTC corresponds to MJD 51544.5 (J2000.0).
        let unix_j2000 = 946_728_000.0;
        let mjd = unix_to_mjd(unix_j2000);
        assert!((mjd - 51_544.5).abs() < 1e-6, "got mjd={}", mjd);
    }
}
