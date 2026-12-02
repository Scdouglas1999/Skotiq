//! PolarAlignment instruction node.

use crate::instructions::{execute_polar_alignment, InstructionResult};
use crate::node::context::ExecutionContext;
use crate::node::progress::{ProgressDetail, ProgressUpdate};
use crate::polar_align::PolarAlignStatus;
use crate::PolarAlignConfig;

pub(crate) async fn execute(
    node_id: &str,
    config: &PolarAlignConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let ctx = context.to_instruction_context(node_id).await;
    let progress_cb = context.progress_callback.as_ref();
    let image_cb = context.polar_align_image_callback.as_ref();

    execute_polar_alignment(
        config,
        &ctx,
        |status| {
            if let Some(cb) = progress_cb {
                cb(polar_alignment_status(node_id, status));
            }
        },
        |image_data| {
            if let Some(cb) = image_cb {
                cb(image_data);
            }
        },
    )
    .await
}

/// A polar alignment status, as the step's report.
fn polar_alignment_status(node_id: &str, status: &PolarAlignStatus) -> ProgressUpdate {
    let detail = ProgressDetail::PolarAlignment {
        text: status.text.clone(),
        activity: status.activity,
        since_unix_ms: status.since.timestamp_millis(),
        duration_secs: status.duration_secs,
        point: status.point,
        iteration: status.iteration,
    };
    ProgressUpdate::status(node_id.to_string(), "Polar Alignment", detail).with_bare_status_line()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::NodeStatus;

    #[test]
    fn a_polar_alignment_status_is_the_steps_report() {
        let status = PolarAlignStatus::new(
            crate::polar_align::PolarAlignStep::Rotate,
            2,
            "Rotating mount for point 2...",
        );
        let update = polar_alignment_status("pa", &status);
        assert_eq!(update.instruction.as_deref(), Some("Polar Alignment"));
        assert_eq!(update.status, NodeStatus::Running);
        assert_eq!(
            update.legacy_message().as_deref(),
            Some("Rotating mount for point 2...")
        );
    }

    #[test]
    fn a_polar_alignment_report_carries_what_its_timers_tick_from() {
        let since = chrono::Utc::now() - chrono::Duration::seconds(4);
        let status = PolarAlignStatus {
            activity: Some(crate::polar_align::PolarAlignActivity::Exposing),
            since,
            duration_secs: Some(5.0),
            ..PolarAlignStatus::new(
                crate::polar_align::PolarAlignStep::Capture,
                1,
                "Exposing point 1",
            )
        };
        let update = polar_alignment_status("pa", &status);
        match update.detail {
            Some(ProgressDetail::PolarAlignment {
                activity,
                since_unix_ms,
                duration_secs,
                point,
                ..
            }) => {
                assert_eq!(
                    activity,
                    Some(crate::polar_align::PolarAlignActivity::Exposing)
                );
                assert_eq!(since_unix_ms, since.timestamp_millis());
                assert_eq!(duration_secs, Some(5.0));
                assert_eq!(point, 1);
            }
            other => panic!("expected a polar alignment report, got {other:?}"),
        }
    }
}
