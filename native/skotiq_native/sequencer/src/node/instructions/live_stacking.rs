//! LiveStacking instruction node.
//!
//! Arms the broadcast service for the EAA / outreach feature. The
//! instruction itself is **side-effect-only and non-blocking**: it
//! returns `Success` as soon as the broadcast session is registered, so
//! sibling exposure nodes inside the same `Loop` / `TargetHeader`
//! subtree continue to run normally. The actual frame ingestion happens
//! on the Dart side, which subscribes to `FrameAccepted` events,
//! re-reads the saved FITS, and feeds it into the existing
//! `live_stacking_service`.
//!
//! Why arm-only (vs. driving the capture loop itself):
//!
//!   * The stacker lives in `skotiq_imaging`, which the bridge
//!     already exposes via `apiStackingStart` / `apiStackingAddFrame`.
//!     Driving it from inside the sequencer would duplicate that
//!     plumbing and split the source of truth.
//!   * Broadcast piggy-backs on whatever
//!     exposures the parent subtree already produces; an active
//!     `BroadcastSession` plus a `FrameAccepted` event is enough for
//!     Dart to do the rest.
//!   * Returning `Success` immediately means a user who drops a
//!     `LiveStacking` node above an `Exposure` burst doesn't accidentally
//!     block the executor for the duration of the burst.
//!
//! The session lives in the executor's broadcast slot; the bridge clears it
//! when the user stops the sequence or turns the broadcast off.

pub(crate) mod wire;

use crate::broadcast::BroadcastSession;
use crate::instructions::InstructionResult;
use crate::node::context::ExecutionContext;
use crate::node::progress::ProgressUpdate;
use crate::{LiveStackingConfig, NodeStatus};

// The node carries no OSC / color descriptor: the unattended broadcast path
// does not debayer (the Dart `FrameAccepted` handler does not feed accepted
// frames into `LiveStackingBroadcastService.publishFrame`), so the broadcast
// renders mono. Color stacking lives in the bridge stacker (`stacking_api.rs`).

pub(crate) async fn execute(
    node_id: &str,
    config: &LiveStackingConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let session = BroadcastSession::from_config(node_id, config);

    // Two LiveStacking nodes in one plan is a warning, not an error: the
    // second one wins.
    let previous = context.run.broadcast.replace(session);
    if let Some(prev) = previous {
        tracing::warn!(
            "LiveStacking '{}' replaced active broadcast session from node '{}'",
            node_id,
            prev.node_id,
        );
    } else {
        tracing::info!(
            "LiveStacking '{}' armed: mode={}, stack={}",
            node_id,
            config.mode.as_str(),
            config.stack_method.as_str(),
        );
    }

    let message = match config.mode {
        crate::LiveStackingMode::BroadcastOnly => "Live stack broadcast armed",
        crate::LiveStackingMode::RecordAndBroadcast => {
            "Live stack broadcast armed · stack snapshots saved with the session"
        }
    }
    .to_string();
    context.send_progress(ProgressUpdate::lifecycle(
        node_id.to_string(),
        NodeStatus::Success,
        message,
    ));

    InstructionResult::success()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::NodeType;
    use crate::{LiveStackingConfig, LiveStackingMode, StackMethod};

    #[tokio::test]
    async fn live_stacking_arms_broadcast_session_and_returns_success() {
        let mut ctx = ExecutionContext::new_for_test("ls-1".to_string());
        let cfg = LiveStackingConfig {
            mode: LiveStackingMode::BroadcastOnly,
            stack_method: StackMethod::Sigma,
            broadcast_enabled: true,
            ..LiveStackingConfig::default()
        };
        let node_type = NodeType::LiveStacking(cfg.clone());

        let status = crate::node::runtime::run_instruction("ls-1", &node_type, &mut ctx).await;
        assert_eq!(status, NodeStatus::Success);

        let active = ctx.run.broadcast.get().expect("expected active session");
        assert_eq!(active.node_id, "ls-1");
        assert_eq!(active.config.stack_method, StackMethod::Sigma);
    }

    #[tokio::test]
    async fn live_stacking_replaces_previous_active_session() {
        let mut ctx = ExecutionContext::new_for_test("ls-1".to_string());

        let cfg1 = LiveStackingConfig {
            max_frames_to_stack: 10,
            ..LiveStackingConfig::default()
        };
        let _ =
            crate::node::runtime::run_instruction("ls-1", &NodeType::LiveStacking(cfg1), &mut ctx)
                .await;

        let cfg2 = LiveStackingConfig {
            max_frames_to_stack: 20,
            ..LiveStackingConfig::default()
        };
        let _ =
            crate::node::runtime::run_instruction("ls-2", &NodeType::LiveStacking(cfg2), &mut ctx)
                .await;

        let active = ctx.run.broadcast.get().expect("expected active session");
        assert_eq!(active.node_id, "ls-2");
        assert_eq!(active.config.max_frames_to_stack, 20);
    }
}
