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

/// An absolute-mode step measures from the focus the last autofocus found,
/// not from a position before it: the move after an autofocus does not undo
/// it.
#[tokio::test]
async fn an_absolute_step_after_an_autofocus_measures_from_the_focus_it_found() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let mut ctx = ctx_with_ops(ops.clone()).await;
    let mut state = crate::triggers::TriggerState::new();
    state.update_temperature(6.25);
    state.focus.baseline_focuser_position = Some(25_000);
    // The autofocus moved the focuser to 31 705.
    state.mark_autofocus_performed();
    ctx.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));

    let result = execute_temperature_compensation(
        &TemperatureCompensationConfig {
            mode: crate::temperature_compensation::CompensationMode::Absolute,
            ..TemperatureCompensationConfig::default()
        },
        &ctx,
        None,
    )
    .await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    // 2 °C cooler at -20 steps/°C owes 40 steps outward.
    assert_eq!(*ops.focuser_moves.lock().unwrap(), vec![31_745]);
}

/// A sweep that found no focus returns the focuser to where it started, the
/// focus the last good autofocus set. The step keeps measuring from that
/// autofocus's temperature; the Temperature Shift trigger still re-measures,
/// so it does not re-fire the failed sweep.
#[tokio::test]
async fn a_failed_autofocus_leaves_the_step_measuring_from_the_last_good_focus() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let mut ctx = ctx_with_ops(ops.clone()).await;
    let mut state = crate::triggers::TriggerState::new();
    state.update_temperature(6.25);
    state.mark_autofocus_performed();
    state.update_temperature(5.25);
    state.mark_autofocus_attempted();
    ctx.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));

    let result =
        execute_temperature_compensation(&TemperatureCompensationConfig::default(), &ctx, None)
            .await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    // 2 °C cooler than the good focus at -20 steps/°C owes 40 steps outward.
    assert_eq!(*ops.focuser_moves.lock().unwrap(), vec![31_745]);
    let state = ctx.run.trigger_state.as_ref().unwrap().read().await;
    assert_eq!(state.latches.baseline_temperature, Some(5.25));
}
