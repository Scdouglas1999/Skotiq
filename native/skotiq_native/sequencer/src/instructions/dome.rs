//! Opening, closing and parking the dome, each waited on until the shutter
//! reports the new state.

use super::*;

use crate::device_ops::{watch_shutter, ShutterWatch, DOME_SHUTTER_TIMEOUT};

/// Result of waiting on a dome shutter to reach a commanded state. The `Ok`
/// arm distinguishes a *confirmed* arrival from a *degraded* one so callers
/// that need a genuine guarantee can treat the unconfirmed case as unsafe
/// while the per-instruction path keeps its roll-off-roof tolerance.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DomeShutterWaitOutcome {
    /// The dome reported it reached the commanded state.
    Confirmed,
    /// The dome never reported a definite shutter state (e.g. an INDI
    /// roll-off without a `DOME_SHUTTER` switch). The command was issued but
    /// arrival could NOT be confirmed. Surfaced, never silently treated as a
    /// clean success.
    Unconfirmed,
}

/// Poll the dome shutter status until it reaches `target` ("Open" or
/// "Closed"), or fail closed on timeout / a reported Error.
///
/// A fire-and-forget open/close lets the sequence slew and expose while the
/// shutter is still moving, or never moved at all.
///
/// A dome that never reports a real state degrades LOUDLY (warn + event) and
/// returns [`DomeShutterWaitOutcome::Unconfirmed`] rather than blocking a
/// working roll-off roof or claiming a clean success. A dome that reports a
/// real state but never reaches `target` within the timeout fails closed.
pub(crate) async fn wait_for_dome_shutter_state(
    ctx: &InstructionContext,
    dome_id: &str,
    target: &str,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> Result<DomeShutterWaitOutcome, InstructionResult> {
    let stopped = || ctx.check_cancelled().is_some();
    let mut on_status = |status: &str, elapsed: f64| {
        if let Some(cb) = progress_callback {
            // Held in the 50-95% band while moving.
            let pct = (50.0 + (elapsed / DOME_SHUTTER_TIMEOUT.as_secs_f64()) * 45.0).min(95.0);
            cb(pct, format!("Waiting for shutter ({status})"));
        }
    };
    match watch_shutter(
        &*ctx.run.device_ops,
        dome_id,
        target,
        &stopped,
        &mut on_status,
    )
    .await
    {
        ShutterWatch::Reached => Ok(DomeShutterWaitOutcome::Confirmed),
        ShutterWatch::Stopped => Err(InstructionResult::cancelled("Operation cancelled")),
        // A read error (driver fault, disconnect) cannot verify the shutter,
        // which is exactly the unsafe case for a close.
        ShutterWatch::ReadFailed(e) => Err(InstructionResult::failure(format!(
            "Failed to read dome shutter status while waiting for {target}: {e}"
        ))
        .caused_by(&e)),
        ShutterWatch::Overran => Err(InstructionResult::failure(format!(
            "Dome shutter did not reach {target} within {:.0}s",
            DOME_SHUTTER_TIMEOUT.as_secs_f64()
        ))),
        ShutterWatch::NeverReported => {
            let msg = format!(
                "Dome shutter status unavailable; cannot confirm {target} \
                 (proceeding after issuing the command)"
            );
            tracing::warn!("{msg}");
            if let Some(event_tx) = &ctx.run.event_tx {
                let _ = event_tx.send(crate::executor::ExecutorEvent::StepProblem { message: msg });
            }
            Ok(DomeShutterWaitOutcome::Unconfirmed)
        }
    }
}

/// Tell the run whether the shutter should be open from here on, which is
/// what the Dome Shutter Not Open trigger watches. An instruction run outside
/// a sequence has no run to tell.
async fn expect_shutter_open(ctx: &InstructionContext, open: bool) {
    if let Some(state) = &ctx.run.trigger_state {
        let mut state = state.write().await;
        if open {
            // The shutter was just read open. A reading left from before (the
            // last run's close) must not fire the trigger ahead of the next
            // poll.
            state.update_dome_status("Open".to_string());
        }
        state.set_dome_shutter_expected(open);
    }
}

pub async fn execute_open_dome(
    config: &DomeConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    let dome_id = match ctx.dome_id().await {
        Ok(id) => id,
        Err(e) => return e,
    };

    if let Some(cb) = progress_callback {
        cb(0.0, "Opening dome shutter".to_string());
    }

    tracing::info!("Opening dome shutter...");

    if let Some(result) = ctx.check_cancelled() {
        return result;
    }

    // Report waiting progress BEFORE the async call
    if let Some(cb) = progress_callback {
        cb(50.0, "Waiting for shutter to open".to_string());
    }

    if let Err(e) = ctx.run.device_ops.dome_open(&dome_id).await {
        return InstructionResult::failure(format!("Failed to open dome: {}", e)).caused_by(&e);
    }

    if !config.shutter_only {
        // DeviceOps does not currently expose dome_unpark.
        // Operators must ensure dome park state is compatible with opening.
    }

    // Wait for the shutter to actually reach Open before declaring success,
    // or the next instruction slews and exposes against a closed roof.
    let open_outcome =
        match wait_for_dome_shutter_state(ctx, &dome_id, "Open", progress_callback).await {
            Ok(outcome) => outcome,
            Err(failure) => return failure,
        };

    if let Some(cb) = progress_callback {
        cb(100.0, "Dome shutter open".to_string());
    }

    match open_outcome {
        DomeShutterWaitOutcome::Confirmed => {
            expect_shutter_open(ctx, true).await;
            InstructionResult::success_with_message("Dome shutter opened")
        }
        // A dome that never reports its shutter would read as not open on
        // every poll, so the run does not watch it.
        DomeShutterWaitOutcome::Unconfirmed => InstructionResult::success_with_message(
            "Dome open command issued; shutter position could not be confirmed, so the run \
             cannot watch it",
        ),
    }
}

pub async fn execute_close_dome(
    _config: &DomeConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    let dome_id = match ctx.dome_id().await {
        Ok(id) => id,
        Err(e) => return e,
    };

    if let Some(cb) = progress_callback {
        cb(0.0, "Closing dome shutter".to_string());
    }

    tracing::info!("Closing dome shutter...");

    if let Some(result) = ctx.check_cancelled() {
        return result;
    }

    // Report waiting progress BEFORE the async call
    if let Some(cb) = progress_callback {
        cb(50.0, "Waiting for shutter to close".to_string());
    }

    expect_shutter_open(ctx, false).await;
    if let Err(e) = ctx.run.device_ops.dome_close(&dome_id).await {
        return InstructionResult::failure(format!("Failed to close dome: {}", e)).caused_by(&e);
    }

    // Confirm the shutter actually reached Closed — a roof that reports
    // "command accepted" but jams half-open would otherwise leave the scope
    // exposed for the rest of the night.
    let close_outcome =
        match wait_for_dome_shutter_state(ctx, &dome_id, "Closed", progress_callback).await {
            Ok(outcome) => outcome,
            Err(failure) => return failure,
        };

    if let Some(cb) = progress_callback {
        cb(100.0, "Dome shutter closed".to_string());
    }

    match close_outcome {
        DomeShutterWaitOutcome::Confirmed => {
            InstructionResult::success_with_message("Dome shutter closed")
        }
        DomeShutterWaitOutcome::Unconfirmed => InstructionResult::success_with_message(
            "Dome close command issued; shutter position could not be confirmed",
        ),
    }
}

pub async fn execute_park_dome(
    config: &DomeConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    let dome_id = match ctx.dome_id().await {
        Ok(id) => id,
        Err(e) => return e,
    };

    if let Some(cb) = progress_callback {
        cb(0.0, "Parking dome".to_string());
    }

    if let Some(result) = ctx.check_cancelled() {
        return result;
    }

    expect_shutter_open(ctx, false).await;
    if !config.shutter_only {
        // Report waiting progress BEFORE the async call
        if let Some(cb) = progress_callback {
            cb(50.0, "Waiting for dome to reach park position".to_string());
        }

        tracing::info!("Parking dome...");
        if let Err(e) = ctx.run.device_ops.dome_park(&dome_id).await {
            return InstructionResult::failure(format!("Failed to park dome: {}", e)).caused_by(&e);
        }
    }

    if let Some(result) = ctx.check_cancelled() {
        return result;
    }

    // Usually parking involves closing shutter too. This is safety-critical:
    // a swallowed close-error here would report "parked" while the scope sits
    // exposed under an open shutter all night. Propagate it (mirrors
    // `execute_close_dome`) rather than discarding the Result.
    tracing::info!("Closing shutter (park sequence)...");
    if let Err(e) = ctx.run.device_ops.dome_close(&dome_id).await {
        return InstructionResult::failure(format!(
            "Dome parked but failed to close shutter: {}",
            e
        ))
        .caused_by(&e);
    }

    // Confirm the shutter reached Closed before claiming the park succeeded.
    if let Err(failure) =
        wait_for_dome_shutter_state(ctx, &dome_id, "Closed", progress_callback).await
    {
        return failure;
    }

    if let Some(cb) = progress_callback {
        cb(100.0, "Dome parked".to_string());
    }

    InstructionResult::success_with_message("Dome parked")
}
