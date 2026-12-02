//! ChangeFilter instruction node.

pub(crate) mod wire;

use crate::instructions::{execute_filter_change, CursorMove, InstructionResult};
use crate::node::context::ExecutionContext;
use crate::node::progress::{step_progress, ProgressDetail, ProgressUpdate};
use crate::FilterConfig;

pub(crate) async fn execute(
    node_id: &str,
    config: &FilterConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let ctx = context.to_instruction_context(node_id).await;
    let progress_fn =
        step_progress::<String>(context.progress_callback.as_ref(), node_id, "Filter");
    let result = execute_filter_change(config, &ctx, Some(&progress_fn)).await;
    if let Some(CursorMove::FilterChanged { name, index }) = result.cursor.as_deref() {
        context.send_progress(ProgressUpdate::instruction_progress(
            node_id.to_string(),
            "Filter",
            100.0,
            ProgressDetail::Filter {
                name: name.clone(),
                position: *index,
            },
        ));
    }
    result
}
