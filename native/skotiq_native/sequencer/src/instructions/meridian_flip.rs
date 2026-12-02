//! The Meridian Flip step: flip when the flip-due rule says so, through the
//! run's [`crate::meridian_flip_executor::MeridianFlipExecutor`].

use super::*;

pub async fn execute_meridian_flip(
    config: &MeridianFlipConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    // The step reports a 0%/100% bracket through its own progress callback;
    // the flip's per-step detail goes to the log and its verdict and retries
    // to the run's event feed.
    if let Some(cb) = progress_callback {
        cb(0.0, "Starting meridian flip".to_string());
    }

    let mount_id = match ctx.mount_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };

    let target_ra = match ctx.target_ra {
        Some(ra) => ra,
        None => return InstructionResult::failure("No target RA available for meridian flip"),
    };

    let target_dec = match ctx.target_dec {
        Some(dec) => dec,
        None => {
            return InstructionResult::failure("No target declination available for meridian flip")
        }
    };

    // The executor's preflight assumes a flip is due; a step that runs before
    // then ends here.
    let lon = match ctx.run.rig.longitude {
        Some(lon) => lon,
        None => {
            return InstructionResult::failure(
                "Observer location not configured. Meridian flip requires location for calculations."
            );
        }
    };

    let hour_angle =
        crate::meridian::target_hour_angle(target_ra, target_dec, lon, ctx.run.clock.now_utc());
    let limit_hour_angle = match &ctx.run.trigger_state {
        Some(state) => crate::triggers::known_limit_hour_angle(&*state.read().await),
        None => None,
    };
    let due = crate::triggers::flip_due(config, limit_hour_angle);
    // The limit-based methods have no hour angle of their own; a step set to
    // one flips at its minutes past the meridian.
    let due_hour_angle = due.map_or(config.minutes_past_meridian / 60.0, |due| {
        due.hour_angle_hours
    });
    if !crate::triggers::flip_window_open(hour_angle, None, due_hour_angle) {
        tracing::info!(
            "Meridian flip not yet required (HA={:.4}h, due at {:.4}h)",
            hour_angle,
            due_hour_angle
        );
        if let Some(cb) = progress_callback {
            cb(100.0, "Flip not yet required".to_string());
        }
        return InstructionResult::success_with_message("Meridian flip not yet required");
    }

    if let Some(reason) = flip_not_for_this_mount(ctx, &mount_id, hour_angle).await {
        tracing::info!("[MERIDIAN] Meridian flip step not run: {reason}");
        if let Some(cb) = progress_callback {
            cb(100.0, format!("Flip not needed: {reason}"));
        }
        return InstructionResult::success_with_message(format!(
            "Meridian flip not needed: {reason}"
        ));
    }

    if let Some(note) = due.and_then(|due| due.limit_note()) {
        tracing::warn!("[MERIDIAN] {note}");
        if let Some(cb) = progress_callback {
            cb(0.0, note);
        }
    }

    let Some(flip) = crate::meridian_flip_executor::Flip::of(ctx) else {
        return InstructionResult::failure("No target coordinates available for meridian flip");
    };
    match step_flip_executor(config, ctx).execute(&flip).await {
        crate::meridian_flip_executor::FlipResult::Success {
            new_pier_side,
            duration_secs,
        } => {
            tracing::info!(
                "Meridian flip complete (pier side: {:?}, took {:.1}s)",
                new_pier_side,
                duration_secs
            );
            if let Some(cb) = progress_callback {
                cb(100.0, "Flip complete".to_string());
            }
            InstructionResult::success_with_message(format!(
                "Meridian flip completed successfully (pier side: {:?})",
                new_pier_side
            ))
        }
        crate::meridian_flip_executor::FlipResult::Failed {
            error,
            action_taken,
        } => InstructionResult::failure_because(
            format!(
                "Meridian flip failed: {} (action taken: {:?})",
                error, action_taken
            ),
            Setback::FlipFailed,
        ),
        crate::meridian_flip_executor::FlipResult::Aborted { reason } => {
            InstructionResult::cancelled(reason)
        }
    }
}

/// Why a flip step must leave the mount where it is, or `None` when it may
/// flip. A flip step can run long after imaging stopped (after the plan parked
/// the mount, or after the run's own trigger already flipped), and flipping
/// then would unpark the mount or slew it back across the meridian. A parked
/// mount, a stopped mount, a flip already made for this target, and a mount
/// already on the post-flip side for a target west of the meridian all mean no
/// flip.
async fn flip_not_for_this_mount(
    ctx: &InstructionContext,
    mount_id: &str,
    hour_angle: f64,
) -> Option<String> {
    if matches!(ctx.run.device_ops.mount_is_parked(mount_id).await, Ok(true)) {
        return Some("the mount is parked".to_string());
    }
    if matches!(
        ctx.run.device_ops.mount_is_tracking(mount_id).await,
        Ok(false)
    ) {
        return Some("the mount is not tracking".to_string());
    }
    if let Some(state) = &ctx.run.trigger_state {
        if state.read().await.meridian.has_flipped() {
            return Some("the mount already flipped for this target".to_string());
        }
    }
    let pier_side = match ctx.run.device_ops.mount_side_of_pier(mount_id).await {
        Ok(side) => Some(side),
        Err(error) => {
            tracing::warn!("[MERIDIAN] Pier side unreadable for the flip step: {error}");
            None
        }
    };
    if !crate::triggers::on_pre_flip_side(hour_angle, pier_side) {
        return Some("the mount is already on the post-flip side (pier East)".to_string());
    }
    None
}

/// The flip a Meridian Flip step runs: its post-flip refocus sweeps with the
/// run's autofocus tuning, the one a trigger-fired flip refocuses with.
fn step_flip_executor(
    config: &MeridianFlipConfig,
    ctx: &InstructionContext,
) -> crate::meridian_flip_executor::MeridianFlipExecutor {
    let flip_executor = crate::meridian_flip_executor::MeridianFlipExecutor::new(config.clone());
    match ctx
        .run
        .settings
        .as_ref()
        .and_then(crate::executor::RunConfigStore::trigger_autofocus)
    {
        Some(autofocus) => flip_executor.with_refocus(autofocus),
        None => flip_executor,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A Meridian Flip step refocuses with the run's autofocus tuning, not
    /// the default sweep with no filter wheel.
    #[tokio::test]
    async fn a_flip_step_refocuses_with_the_runs_autofocus_tuning() {
        let mut ec = crate::node::context::ExecutionContext::new_for_test("flip".to_string());
        ec.run.settings = Some(crate::executor::RunConfigStore::new(
            crate::executor::RunConfig {
                autofocus: Some(AutofocusConfig {
                    step_size: 55,
                    ..AutofocusConfig::default()
                }),
                ..crate::executor::RunConfig::default()
            },
        ));
        let ctx = ec.to_instruction_context("flip").await;

        let flip = step_flip_executor(&MeridianFlipConfig::default(), &ctx);

        assert_eq!(flip.refocus().map(|af| af.step_size), Some(55));
    }
}
