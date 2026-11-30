//! CoolCamera instruction node.

pub(crate) mod wire;

use crate::instructions::{execute_cool_camera, InstructionResult, ThermalReading};
use crate::node::context::ExecutionContext;
use crate::node::progress::step_progress;
use crate::{CoolConfig, NodeStatus};

pub(crate) async fn execute(
    node_id: &str,
    config: &CoolConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let ctx = context.to_instruction_context(node_id).await;
    let progress_fn =
        step_progress::<ThermalReading>(context.progress_callback.as_ref(), node_id, "Cool Camera");

    let asked_at = tokio::time::Instant::now();
    let result = execute_cool_camera(config, &ctx, Some(&progress_fn)).await;

    // The set-point sticks until another CoolCamera / WarmCamera changes
    // it: every later frame's SET-TEMP, and the set-point darks and bias
    // hold to, with the time the cooler was given to reach it. Only a
    // cool step that succeeded knows the set-point.
    if result.status == NodeStatus::Success {
        context.set_temp_c = Some(config.target_temp);
        context.set_point_settle_by = Some(asked_at + config.settle_budget());
    }
    result
}
