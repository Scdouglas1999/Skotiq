//! WarmCamera instruction node.

pub(crate) mod wire;

use crate::instructions::{execute_warm_camera, InstructionResult, ThermalReading};
use crate::node::context::ExecutionContext;
use crate::node::progress::step_progress;
use crate::{NodeStatus, WarmConfig};

pub(crate) async fn execute(
    node_id: &str,
    config: &WarmConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let ctx = context.to_instruction_context(node_id).await;
    let progress_fn =
        step_progress::<ThermalReading>(context.progress_callback.as_ref(), node_id, "Warm Camera");
    let result = execute_warm_camera(config, &ctx, Some(&progress_fn)).await;
    // A warm step with a target temperature leaves that set-point; one
    // without turns the cooler off, and later frames carry no SET-TEMP.
    if result.status == NodeStatus::Success {
        context.set_temp_c = config.target_temp;
        context.set_point_settle_by = None;
    }
    result
}
