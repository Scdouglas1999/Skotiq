//! ChangeFilter instruction node.

pub(crate) mod wire;

use crate::instructions::{execute_filter_change, InstructionResult};
use crate::node::context::ExecutionContext;
use crate::node::progress::{step_progress, ProgressDetail, ProgressUpdate};
use crate::{FilterConfig, NodeStatus};

pub(crate) async fn execute(
    node_id: &str,
    config: &FilterConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let ctx = context.to_instruction_context(node_id).await;
    let progress_fn =
        step_progress::<String>(context.progress_callback.as_ref(), node_id, "Filter");
    let result = execute_filter_change(config, &ctx, Some(&progress_fn)).await;
    if result.status == NodeStatus::Success {
        context.send_progress(ProgressUpdate::instruction_progress(
            node_id.to_string(),
            "Filter",
            100.0,
            ProgressDetail::Filter {
                name: config.filter_name.clone(),
                position: config.filter_index,
            },
        ));
        context.current_filter = Some(config.filter_name.clone());
        // The slot as well as the name: a frame's FILTPOS is read from it.
        if let Some(index) = config.filter_index {
            context.current_filter_index = Some(index);
        }
        if let Some(trigger_state_lock) = &context.run.trigger_state {
            let mut trigger_state = trigger_state_lock.write().await;
            trigger_state.set_filter(config.filter_name.clone());
        }
    }
    result
}
