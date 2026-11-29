use crate::error::SkotiqError;
use crate::state::get_state;
use crate::unified_device_ops::create_unified_device_ops;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};

/// Global cancellation token for autofocus
pub(crate) static AUTOFOCUS_CANCEL_TOKEN: OnceLock<Arc<AtomicBool>> = OnceLock::new();

pub(crate) fn get_autofocus_cancel_token() -> &'static Arc<AtomicBool> {
    // OnceLock is immutable after initialization, so reuse one persistent token
    // and reset its flag between autofocus runs.
    AUTOFOCUS_CANCEL_TOKEN.get_or_init(|| Arc::new(AtomicBool::new(false)))
}

/// The [`InstructionContext`] a one-shot focus operation driven from the API
/// needs: standalone autofocus and focuser backlash calibration drive the
/// camera and focuser for an operator, outside any sequence run, and report
/// through the executor-event bridge.
pub(super) fn one_shot_focus_context(
    camera_id: String,
    focuser_id: String,
    cancellation_token: Arc<AtomicBool>,
    event_tx: tokio::sync::broadcast::Sender<skotiq_sequencer::ExecutorEvent>,
    device_ops: skotiq_sequencer::SharedDeviceOps,
) -> skotiq_sequencer::instructions::InstructionContext {
    let mut run = skotiq_sequencer::instructions::RunShared::new(device_ops);
    run.rig.camera_id = Some(camera_id);
    run.rig.focuser_id = Some(focuser_id);
    run.event_tx = Some(event_tx);
    skotiq_sequencer::instructions::InstructionContext::new(run, cancellation_token)
}

/// Autofocus configuration for API
#[derive(Debug, Clone)]
pub struct AutofocusConfigApi {
    pub exposure_time: f64,
    pub step_size: i32,
    pub steps_out: i32,
    pub method: String, // "VCurve", "Hyperbolic", "Parabolic"
    pub binning: i32,
    pub gain: Option<i32>,
    pub offset: Option<i32>,
    pub number_of_attempts: u32,
    pub exposures_per_point: u32,
    pub r_squared_threshold: f64,
    pub outer_crop_ratio: f64,
    pub inner_crop_ratio: f64,
    pub use_brightest_n_stars: u32,
    pub focuser_settle_time_ms: u64,
    pub backlash_comp_method: String,
    pub backlash_in: i32,
    pub backlash_out: i32,
    /// Backlash this app measured on THIS focuser, from its stored
    /// calibration. `None` when it has never been calibrated.
    ///
    /// Never gated on `backlash_comp_method`, unlike `backlash_in`. That
    /// selector governs the overshoot moves during the sweep; this figure only
    /// sizes the final run-up, which happens either way because best focus has
    /// to be reached from the same side it was measured from. All this does is
    /// make that unavoidable move shorter and aimed at a known clearance
    /// instead of running all the way back to the sweep's start.
    pub measured_backlash_in: Option<i32>,
    /// The operator's `afFailureHfrToleranceRatio`: how far above the
    /// reference HFR a failed autofocus may leave the frames and still be
    /// called usable, and the sweep's landing tolerance.
    pub failure_hfr_tolerance_ratio: f64,
}

/// A single focus data point (position and HFR)
#[derive(Debug, Clone)]
pub struct FocusDataPoint {
    pub position: i32,
    pub hfr: f64,
    pub fwhm: Option<f64>,
    pub star_count: u32,
}

/// Autofocus result containing all data for display and analysis
#[derive(Debug, Clone)]
pub struct AutofocusResultApi {
    pub best_position: i32,
    pub best_hfr: f64,
    pub focus_data: Vec<FocusDataPoint>,
    pub method: String,
    pub temperature: Option<f64>,
    pub timestamp: i64,
    pub curve_fit_quality: f64,
    pub backlash_applied: bool,
}

/// The sequencer's config for an operator-run autofocus, or why the
/// request is refused. An unknown curve method is refused rather than run as
/// V-curve.
fn sequencer_autofocus_config(
    config: &AutofocusConfigApi,
) -> Result<skotiq_sequencer::AutofocusConfig, SkotiqError> {
    use skotiq_sequencer::{AutofocusConfig, AutofocusMethod, Binning};

    if !config.exposure_time.is_finite() || config.exposure_time <= 0.0 {
        return Err(SkotiqError::InvalidParameter(
            "autofocus exposure time must be finite and positive".to_string(),
        ));
    }
    if config.step_size <= 0 || !(1..=50).contains(&config.steps_out) {
        return Err(SkotiqError::InvalidParameter(
            "autofocus step size must be positive and steps out must be 1..50".to_string(),
        ));
    }
    if !(1..=4).contains(&config.binning)
        || !(1..=10).contains(&config.number_of_attempts)
        || !(1..=20).contains(&config.exposures_per_point)
    {
        return Err(SkotiqError::InvalidParameter(
            "autofocus binning, attempts, or exposures-per-point is out of range".to_string(),
        ));
    }
    if !config.r_squared_threshold.is_finite()
        || !(0.0..=1.0).contains(&config.r_squared_threshold)
        || !config.outer_crop_ratio.is_finite()
        || !config.inner_crop_ratio.is_finite()
        || config.outer_crop_ratio <= 0.0
        || config.outer_crop_ratio > 1.0
        || config.inner_crop_ratio < 0.0
        || config.inner_crop_ratio >= config.outer_crop_ratio
    {
        return Err(SkotiqError::InvalidParameter(
            "autofocus R²/crop settings are invalid".to_string(),
        ));
    }
    if config.focuser_settle_time_ms > 10_000 || config.backlash_in < 0 || config.backlash_out < 0 {
        return Err(SkotiqError::InvalidParameter(
            "autofocus settle/backlash settings are out of range".to_string(),
        ));
    }
    if !config.failure_hfr_tolerance_ratio.is_finite() || config.failure_hfr_tolerance_ratio < 0.0 {
        return Err(SkotiqError::InvalidParameter(
            "autofocus failure HFR tolerance must be finite and not negative".to_string(),
        ));
    }
    if config.gain.is_some_and(|gain| gain < 0) || config.offset.is_some_and(|offset| offset < 0) {
        return Err(SkotiqError::InvalidParameter(
            "autofocus gain and offset cannot be negative".to_string(),
        ));
    }

    let method = match config.method.trim().to_ascii_lowercase().as_str() {
        "" | "vcurve" | "v-curve" | "v_curve" => AutofocusMethod::VCurve,
        "hyperbolic" => AutofocusMethod::Hyperbolic,
        "parabolic" | "quadratic" => AutofocusMethod::Quadratic,
        other => {
            return Err(SkotiqError::InvalidParameter(format!(
                "Unknown autofocus method '{}' (expected VCurve, Hyperbolic, or Parabolic)",
                other
            )));
        }
    };

    let binning = match config.binning {
        2 => Binning::Two,
        3 => Binning::Three,
        4 => Binning::Four,
        _ => Binning::One,
    };

    let backlash_enabled = !config
        .backlash_comp_method
        .trim()
        .eq_ignore_ascii_case("none");
    Ok(AutofocusConfig {
        exposure_duration: config.exposure_time,
        step_size: config.step_size,
        steps_out: config.steps_out as u32,
        method,
        binning,
        filter: None, // Optional: add filter support
        gain: config.gain,
        offset: config.offset,
        max_duration_secs: 600.0,
        number_of_attempts: config.number_of_attempts,
        exposures_per_point: config.exposures_per_point,
        r_squared_threshold: config.r_squared_threshold,
        outer_crop_ratio: config.outer_crop_ratio,
        inner_crop_ratio: config.inner_crop_ratio,
        use_brightest_n_stars: config.use_brightest_n_stars,
        focuser_settle_time_ms: config.focuser_settle_time_ms,
        backlash_compensation: if backlash_enabled {
            config.backlash_in
        } else {
            0
        },
        backlash_out_compensation: if backlash_enabled {
            config.backlash_out
        } else {
            0
        },
        measured_backlash_in: config.measured_backlash_in,
        failure_hfr_tolerance_ratio: config.failure_hfr_tolerance_ratio,
        ..AutofocusConfig::default()
    })
}

/// Run autofocus
pub async fn api_run_autofocus(
    device_id: String, // Focuser ID
    camera_id: String,
    config: AutofocusConfigApi,
) -> Result<AutofocusResultApi, SkotiqError> {
    tracing::info!(
        "Starting autofocus with camera {} and focuser {}",
        camera_id,
        device_id
    );

    use skotiq_sequencer::instructions::{
        execute_autofocus_admitted, try_admit_autofocus_run, AutofocusProgress,
    };
    use skotiq_sequencer::NodeStatus;
    use std::time::{SystemTime, UNIX_EPOCH};

    let af_config = sequencer_autofocus_config(&config)?;

    let autofocus_guard = try_admit_autofocus_run().ok_or_else(|| SkotiqError::DeviceBusy {
        device_id: device_id.clone(),
        current_operation: "autofocus".to_string(),
    })?;

    // Reset cancellation token only after admission. A rejected second Start
    // must never clear the active run's pending cancellation request.
    let cancel_token = get_autofocus_cancel_token();
    cancel_token.store(false, Ordering::Relaxed);

    let method_str = config.method.clone();

    // Create context - use UnifiedDeviceOps which routes through DeviceManager
    let device_ops = create_unified_device_ops();

    // Try to get focuser temperature before autofocus
    let temperature = device_ops
        .focuser_get_temperature(&device_id)
        .await
        .ok()
        .flatten();

    // spawn an executor-event bridge so instruction-level
    // emergencies (FITS-save failures from the autofocus V-curve frames, etc.)
    // reach the same SkotiqEvent stream Dart subscribes to. Without this
    // the user only sees a generic "autofocus failed" return code with no
    // hint that the underlying problem was a write error or drive disconnect.
    // The original sender lives on the stack for the duration of the call;
    // the cloned handle is moved into `RunShared::event_tx`. When the
    // function returns and the binding is dropped, the background bridge task
    // exits naturally.
    let event_tx =
        crate::util::executor_event_bridge::spawn_executor_event_bridge(get_state().clone());
    let progress_focuser_id = device_id.clone();

    let ctx = one_shot_focus_context(
        camera_id,
        device_id,
        cancel_token.clone(),
        event_tx.clone(),
        device_ops,
    );

    let progress_fn = |_: f64, progress: &AutofocusProgress| {
        let Some(sweep) = progress.sweep() else {
            return;
        };
        crate::util::executor_event_bridge::publish_autofocus_progress(
            get_state(),
            &progress_focuser_id,
            sweep.to_json(),
        );
    };

    let result =
        execute_autofocus_admitted(&af_config, &ctx, Some(&progress_fn), autofocus_guard).await;

    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);

    match result.status {
        NodeStatus::Success => {
            let data = result.data.ok_or_else(|| {
                SkotiqError::OperationFailed(
                    "Autofocus completed without a result payload".to_string(),
                )
            })?;

            let af_result = serde_json::from_value::<skotiq_sequencer::AutofocusResult>(data)
                .map_err(|_| {
                    SkotiqError::OperationFailed(
                        "Autofocus completed but returned an unrecognized payload format"
                            .to_string(),
                    )
                })?;
            let focus_data: Vec<FocusDataPoint> = af_result
                .data_points
                .iter()
                .map(|dp| FocusDataPoint {
                    position: dp.position,
                    hfr: dp.hfr,
                    fwhm: dp.fwhm,
                    star_count: dp.star_count,
                })
                .collect();

            Ok(AutofocusResultApi {
                best_position: af_result.best_position,
                best_hfr: af_result.best_hfr,
                focus_data,
                method: method_str,
                temperature: af_result.temperature_celsius.or(temperature),
                timestamp,
                curve_fit_quality: af_result.curve_fit_quality,
                backlash_applied: af_result.backlash_applied,
            })
        }
        NodeStatus::Failure => Err(SkotiqError::OperationFailed(
            result.message.unwrap_or("Autofocus failed".to_string()),
        )),
        NodeStatus::Cancelled => Err(SkotiqError::Cancelled),
        _ => Err(SkotiqError::OperationFailed("Unknown error".to_string())),
    }
}

/// Cancel autofocus
pub async fn api_cancel_autofocus() -> Result<(), SkotiqError> {
    tracing::info!("Cancelling autofocus...");
    let cancel_token = get_autofocus_cancel_token();
    cancel_token.store(true, Ordering::Relaxed);
    Ok(())
}

#[cfg(test)]
mod autofocus_config_tests;

#[cfg(test)]
mod autofocus_validation_tests {
    use super::*;

    #[tokio::test]
    async fn api_run_autofocus_rejects_unknown_method_instead_of_falling_back() {
        let config = AutofocusConfigApi {
            exposure_time: 2.0,
            step_size: 50,
            steps_out: 4,
            method: "TypoMethod".to_string(),
            binning: 1,
            gain: None,
            offset: None,
            number_of_attempts: 1,
            exposures_per_point: 1,
            r_squared_threshold: 0.7,
            outer_crop_ratio: 1.0,
            inner_crop_ratio: 0.0,
            use_brightest_n_stars: 0,
            focuser_settle_time_ms: 0,
            backlash_comp_method: "Absolute".to_string(),
            backlash_in: 0,
            backlash_out: 0,
            measured_backlash_in: None,
            failure_hfr_tolerance_ratio: 1.6,
        };
        let err = api_run_autofocus("foc-1".to_string(), "cam-1".to_string(), config)
            .await
            .expect_err("unknown autofocus method must be rejected");
        assert!(
            matches!(err, SkotiqError::InvalidParameter(ref msg) if msg.contains("typomethod")),
            "expected InvalidParameter mentioning 'typomethod', got {err:?}"
        );
    }
}
