use super::autofocus::one_shot_focus_context;
use crate::error::SkotiqError;
use crate::event::equipment::{EquipmentEvent, EventSeverity};
use crate::state::get_state;
use crate::unified_device_ops::create_unified_device_ops;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};

/// Cancellation for a backlash calibration run.
///
/// Separate from the autofocus token even though the two share the hardware
/// admission gate and can never run at once: cancelling the calibration from
/// its own wizard must not read as cancelling an autofocus, in the UI or in
/// the log.
static BACKLASH_CALIBRATION_CANCEL_TOKEN: OnceLock<Arc<AtomicBool>> = OnceLock::new();

fn get_backlash_calibration_cancel_token() -> &'static Arc<AtomicBool> {
    BACKLASH_CALIBRATION_CANCEL_TOKEN.get_or_init(|| Arc::new(AtomicBool::new(false)))
}

/// Measure this focuser's mechanical backlash by scanning focus twice, once
/// approaching every point from below and once from above.
///
/// `config_json` is a [`skotiq_sequencer::instructions::BacklashCalibrationConfig`]
/// and the returned string is a
/// [`skotiq_sequencer::instructions::BacklashCalibrationOutcome`]. JSON on
/// both sides deliberately: the outcome carries both scans' full point sets,
/// both vertices, a confidence with its grounds and — when the scans cannot
/// support a figure — a tagged refusal with a remedy. That is not a shape a
/// flat FFI struct can carry, and keeping it as serde means the evidence the
/// operator sees can grow without another round of bridge codegen.
///
/// A refusal comes back as `Ok`: the run happened and reached a conclusion,
/// which is that no figure is warranted. `Err` is reserved for the run not
/// happening — no camera, no focuser, a move that failed, a cancellation.
/// Live progress arrives on the event stream as a focuser `PropertyChanged`
/// with property `FocuserBacklashCalibrationProgress`.
pub async fn api_run_focuser_backlash_calibration(
    device_id: String, // Focuser ID
    camera_id: String,
    config_json: String,
) -> Result<String, SkotiqError> {
    use skotiq_sequencer::instructions::{
        execute_backlash_calibration_admitted, validate_backlash_calibration_config,
        BacklashCalibrationConfig, BACKLASH_CALIBRATION_CANCELLED,
    };

    let config: BacklashCalibrationConfig =
        serde_json::from_str(&config_json).map_err(|error| {
            SkotiqError::invalid_parameter(format!(
                "backlash calibration config is not valid: {}",
                error
            ))
        })?;
    validate_backlash_calibration_config(&config).map_err(SkotiqError::invalid_parameter)?;

    // The calibration drives the same camera and focuser as a sweep, so it
    // takes the autofocus admission gate rather than a gate of its own.
    let (guard, _hold) = skotiq_sequencer::executor_handle()
        .admit_manual(skotiq_sequencer::ManualAction::BacklashCalibration)
        .map_err(|_| SkotiqError::device_busy(device_id.clone(), "autofocus"))?
        .split();

    // Only after admission, so a rejected second start cannot clear a pending
    // cancellation belonging to the run that is already going.
    let cancel_token = get_backlash_calibration_cancel_token();
    cancel_token.store(false, Ordering::Relaxed);

    tracing::info!(
        "Starting focuser backlash calibration with camera {} and focuser {}",
        camera_id,
        device_id
    );

    let event_tx =
        crate::util::executor_event_bridge::spawn_executor_event_bridge(get_state().clone());
    let progress_focuser_id = device_id.clone();
    let ctx = one_shot_focus_context(
        camera_id,
        device_id.clone(),
        cancel_token.clone(),
        event_tx.clone(),
        create_unified_device_ops(),
    );

    let progress_fn = move |_: f64, detail: String| {
        get_state().publish_equipment_event(
            EquipmentEvent::PropertyChanged {
                device_type: "focuser".to_string(),
                device_id: progress_focuser_id.clone(),
                property: "FocuserBacklashCalibrationProgress".to_string(),
                value: detail,
            },
            EventSeverity::Info,
        );
    };

    let outcome = execute_backlash_calibration_admitted(&config, &ctx, Some(&progress_fn), guard)
        .await
        .map_err(|error| {
            // An operator who pressed Cancel did not suffer a failure, and the
            // wizard must not tell them they did. The focuser has been returned
            // to where they left it either way.
            if error.starts_with(BACKLASH_CALIBRATION_CANCELLED) {
                SkotiqError::cancelled()
            } else {
                SkotiqError::operation_failed(error)
            }
        })?;

    serde_json::to_string(&outcome).map_err(|error| {
        SkotiqError::operation_failed(format!(
            "backlash calibration finished but its result could not be encoded: {}",
            error
        ))
    })
}

/// What a backlash calibration would cost, without running it: points per
/// scan, total exposures, the range it scans, the total travel including the
/// run-up either side, and an estimated duration.
///
/// The UI needs this to tell the operator what they are agreeing to — it needs
/// stars, rough focus and a few minutes — so the estimate is worked out by the
/// same code that will do the run rather than guessed again in Dart. Returns a
/// [`skotiq_sequencer::instructions::BacklashCalibrationPlan`] as JSON.
pub async fn api_plan_focuser_backlash_calibration(
    config_json: String,
    center_position: i32,
) -> Result<String, SkotiqError> {
    use skotiq_sequencer::instructions::{
        plan_backlash_calibration, validate_backlash_calibration_config, BacklashCalibrationConfig,
    };

    let config: BacklashCalibrationConfig =
        serde_json::from_str(&config_json).map_err(|error| {
            SkotiqError::invalid_parameter(format!(
                "backlash calibration config is not valid: {}",
                error
            ))
        })?;
    validate_backlash_calibration_config(&config).map_err(SkotiqError::invalid_parameter)?;

    let plan = plan_backlash_calibration(&config, center_position);
    serde_json::to_string(&plan).map_err(|error| {
        SkotiqError::operation_failed(format!(
            "backlash calibration plan could not be encoded: {}",
            error
        ))
    })
}

/// Ask a running backlash calibration to stop. The routine returns the focuser
/// to where the operator left it before reporting the cancellation.
pub async fn api_cancel_focuser_backlash_calibration() -> Result<(), SkotiqError> {
    tracing::info!("Cancelling focuser backlash calibration...");
    get_backlash_calibration_cancel_token().store(true, Ordering::Relaxed);
    Ok(())
}
