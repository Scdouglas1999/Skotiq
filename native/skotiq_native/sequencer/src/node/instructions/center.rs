//! CenterTarget instruction node.

pub(crate) mod wire;

use crate::instructions::{
    execute_center_in_run, CenterPause, CenterProgress, CenterRun, ImagingTrainClaimGuard,
    InstructionResult,
};
use crate::node::context::ExecutionContext;
use crate::node::progress::{ProgressDetail, ProgressUpdate};
use crate::CenterConfig;

/// Time a centering attempt takes beyond its exposure: download, plate solve,
/// sync and the correction slew. Sizes the imaging-train claim's expected
/// duration; the claim's own grace covers a slow solve.
const CENTER_ATTEMPT_OVERHEAD_SECS: f64 = 45.0;

pub(crate) async fn execute(
    node_id: &str,
    config: &CenterConfig,
    context: &mut ExecutionContext,
) -> InstructionResult {
    let ctx = context.to_instruction_context(node_id).await;
    let progress_cb = context.progress_callback.as_ref();
    let max_attempts = config.max_attempts;
    // The attempt's solve stays the distance to report while its
    // correction slew runs; the next attempt's frame has none yet.
    let separation = parking_lot::Mutex::new(None);

    let progress_fn = |percent: f64, progress: &CenterProgress| {
        match progress {
            CenterProgress::Capturing { .. } => *separation.lock() = None,
            _ => {
                if let Some(measured) = progress.separation_arcsec() {
                    *separation.lock() = Some(measured);
                }
            }
        }
        if let Some(cb) = progress_cb {
            cb(ProgressUpdate::instruction_progress(
                node_id.to_string(),
                "Center",
                percent,
                ProgressDetail::Center {
                    // Zero tells the app the step is starting or
                    // finishing rather than taking an attempt's frame.
                    attempt: progress.attempt().unwrap_or(0),
                    max_attempts,
                    last_separation_arcsec: *separation.lock(),
                    solved_ra_hours: match progress {
                        CenterProgress::Solved { ra_hours, .. } => Some(*ra_hours),
                        _ => None,
                    },
                    solved_dec_degrees: match progress {
                        CenterProgress::Solved { dec_degrees, .. } => Some(*dec_degrees),
                        _ => None,
                    },
                },
            ));
        }
    };

    // The Center node owns the imaging train for its whole loop, as an
    // exposure does for its frame: capture, solve, sync and correction
    // slew are one operation, and a trigger action that exposes or moves
    // the mount in the middle of it either takes the node's frame ("No
    // exposure is available to download") or invalidates the solve it is
    // about to sync on. Taken here rather than in `execute_center`, which
    // the DriftLimit recenter also runs while already holding the claim.
    let expected_secs = f64::from(config.max_attempts.max(1))
        * (config.exposure_duration.max(0.0) + CENTER_ATTEMPT_OVERHEAD_SECS);
    let claim = match ImagingTrainClaimGuard::acquire(&ctx, "centering", expected_secs).await {
        Ok(claim) => claim,
        Err(canceled) => {
            return canceled;
        }
    };
    // A pause holds the loop before its next frame or correction; it goes on
    // where it was once the run resumes.
    let pause = context.pause_gate();
    let result = execute_center_in_run(
        config,
        &ctx,
        Some(&progress_fn),
        CenterRun {
            pause: CenterPause::Hold(&pause),
            ..CenterRun::default()
        },
    )
    .await;
    claim.release(&ctx).await;
    result
}
