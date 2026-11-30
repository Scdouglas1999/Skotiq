//! Tests of the Temperature Compensation step; the shared fixtures are in the
//! parent module.

use super::*;
use crate::temperature_compensation::{
    execute_temperature_compensation, TemperatureCompensationConfig,
};

/// The capture-telemetry focuser reads 4.25 °C at 31 705. The step and the
/// Temperature Shift trigger both measured from 6.25 °C, the reading at the
/// last autofocus.
async fn ctx_measuring_from_the_last_autofocus() -> InstructionContext {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let mut ctx = ctx_with_ops(ops).await;
    let mut state = crate::triggers::TriggerState::new();
    state.update_temperature(6.25);
    state.mark_autofocus_performed();
    ctx.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));
    ctx
}

/// A compensation move is not an autofocus: the Temperature Shift trigger
/// keeps measuring from the focus the last autofocus found, so the step's own
/// moves do not keep pushing the next autofocus away.
#[tokio::test]
async fn a_compensation_move_leaves_the_autofocus_temperature_baseline_alone() {
    let ctx = ctx_measuring_from_the_last_autofocus().await;

    let result =
        execute_temperature_compensation(&TemperatureCompensationConfig::default(), &ctx, None)
            .await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    let state = ctx.run.trigger_state.as_ref().unwrap().read().await;
    assert_eq!(state.latches.baseline_temperature, Some(6.25));
    assert_eq!(state.latches.current_temperature, Some(4.25));
    assert_eq!(state.focus.compensation_baseline_temperature, Some(4.25));
    assert_eq!(state.focus.baseline_focuser_position, Some(31_705));
}
