//! The pre-exposure meridian gate: hold a frame the flip would interrupt until
//! the trigger-driven flip has run, beside the pre-meridian hold it starts.

use super::*;
use crate::triggers::{FlipBlocked, FlipProgress};

/// N.I.N.A.-style pre-exposure meridian-flip gate.
///
/// When a flip trigger with a due hour angle is armed and the next frame would
/// still be exposing at the moment the trigger fires, hold here (polling the
/// shared trigger state) until the trigger-driven flip completes, instead of
/// starting a frame the flip slew would ruin mid-exposure.
///
/// Returns `None` to proceed with the exposure, `Some(canceled)` when the
/// sequence was canceled while holding. Bounded: gives up with a loud
/// warning after [`MERIDIAN_GATE_MAX_WAIT`] so a failed or disabled flip can
/// never deadlock the night; the post-crossing trigger remains the backstop.
///
/// With a pre-meridian hold configured, a frame that would still be exposing
/// when tracking is due to stop holds instead, with tracking off, until the
/// target reaches the flip threshold; see [`hold_before_meridian`].
pub(crate) async fn wait_for_meridian_flip_window(
    ctx: &InstructionContext,
    exposure_secs: f64,
    control: &BurstControl<'_>,
) -> Option<InstructionResult> {
    let hour_angle = || current_target_hour_angle(ctx);
    wait_for_meridian_flip_window_at(ctx, exposure_secs, control, &hour_angle).await
}

/// [`wait_for_meridian_flip_window`] with the target's hour angle supplied by
/// `hour_angle`, so tests can run the pre-meridian hold on a paused clock.
pub(crate) async fn wait_for_meridian_flip_window_at(
    ctx: &InstructionContext,
    exposure_secs: f64,
    control: &BurstControl<'_>,
    hour_angle: &(dyn Fn() -> Option<f64> + Send + Sync),
) -> Option<InstructionResult> {
    let hold = match hold_before_meridian(ctx, exposure_secs, control, hour_angle).await {
        Ok(hold) => hold,
        Err(result) => return Some(result),
    };
    let result = wait_for_flip(ctx, exposure_secs, control, hour_angle).await;
    if let Some(motion) = hold {
        motion.end().await;
        if result.is_none() {
            if let Some(failure) = pick_up_guiding_after_hold(ctx).await {
                return Some(failure);
            }
        }
    }
    result
}

async fn wait_for_flip(
    ctx: &InstructionContext,
    exposure_secs: f64,
    control: &BurstControl<'_>,
    hour_angle: &(dyn Fn() -> Option<f64> + Send + Sync),
) -> Option<InstructionResult> {
    /// Margin between predicted frame end and predicted trigger fire.
    const SAFETY_MARGIN_SECS: f64 = 30.0;
    const POLL_INTERVAL: Duration = Duration::from_secs(5);
    const MERIDIAN_GATE_MAX_WAIT: Duration = Duration::from_secs(30 * 60);
    /// How far past its predicted fire time a flip may be and still count as
    /// about to happen: longer than a flip with its recenter and retry ladder
    /// (`retry_delays_secs`) takes, so a flip in progress is waited for.
    const OVERDUE_GRACE_SECS: f64 = 15.0 * 60.0;

    let lock = ctx.run.trigger_state.as_ref()?;
    let started = tokio::time::Instant::now();
    let mut announced = false;
    // Kept apart from `announced`, which scopes the escape hatches below to
    // gate entry; a hold for a request must not switch them off.
    let mut announced_request = false;
    loop {
        if let Some(result) = ctx.check_canceled() {
            return Some(result);
        }
        let (threshold_min, polled_ha, pier, blocked, flip_requested, refusal) = {
            let state = lock.read().await;
            (
                state.trigger_config.meridian_flip_minutes_past,
                state.target.current_hour_angle,
                state.telemetry.pier_side,
                // The trigger's own preconditions, read through the same
                // predicate the trigger uses.
                state.flip_blocked(crate::MeridianTriggerMethod::MinutesPastMeridian),
                state.flip_request_pending(),
                state
                    .meridian
                    .refusal()
                    .filter(|_| state.flip_progress() == FlipProgress::Refused)
                    .map(str::to_string),
            )
        };
        // An operator's flip request fires the trigger on its next tick, and
        // the flip then takes the imaging train. Hold here until the request
        // has been taken up, so this frame does not take the train first and
        // put the flip back by a whole exposure. Any trigger method, so this
        // is checked before the due-hour-angle prediction below.
        if flip_requested {
            if started.elapsed() > MERIDIAN_GATE_MAX_WAIT {
                let message = format!(
                    "Held the next exposure {}s for the requested meridian flip without it \
                     starting; proceeding with the exposure.",
                    started.elapsed().as_secs()
                );
                tracing::warn!("{}", message);
                control.report(&message);
                return None;
            }
            if !announced_request {
                let message = format!(
                    "Holding the next {exposure_secs:.0}s exposure for the requested meridian flip."
                );
                tracing::info!("{}", message);
                control.report(&message);
                announced_request = true;
            }
            tokio::select! {
                _ = sleep(Duration::from_millis(500)) => {}
                _ = wait_for_cancellation(ctx.cancellation_token.clone()) => {
                    return Some(InstructionResult::canceled("Exposure canceled"));
                }
            }
            continue;
        }
        // A flip that ran and refused to move the mount is not coming until
        // the trigger's cooldown ends, so holding the frame for it only throws
        // the night away. A retry that fires mid-frame waits for the frame.
        if let Some(reason) = refusal {
            let message = format!(
                "Not holding the next {exposure_secs:.0}s exposure for the meridian flip: the \
                 flip did not move the mount ({}). Imaging goes on with the mount on this \
                 side of the pier, and the flip trigger tries again later.",
                reason.trim_end().trim_end_matches('.')
            );
            tracing::warn!("{}", message);
            control.report(&message);
            return None;
        }
        // No flip trigger with a due hour angle: nothing predictable to gate on.
        let threshold_min = threshold_min?;
        match blocked {
            // Already flipped, or no target to flip for: no flip to wait for.
            Some(FlipBlocked::AlreadyFlipped | FlipBlocked::NoTarget) => return None,
            Some(state @ (FlipBlocked::MountParked | FlipBlocked::MountNotTracking))
                if !announced =>
            {
                let message = format!(
                    "Not holding the next {exposure_secs:.0}s exposure for a meridian flip: the \
                     mount is {}, and the flip trigger does not flip a mount in that state.",
                    if state == FlipBlocked::MountParked {
                        "parked"
                    } else {
                        "not tracking"
                    }
                );
                tracing::warn!("{}", message);
                control.report(&message);
                return None;
            }
            _ => {}
        }
        let ha = hour_angle().or(polled_ha)?;
        // The trigger's own pre-flip-side test: a target east of the meridian
        // has no flip to be interrupted by, and pier East is the post-flip
        // side where the trigger can no longer fire.
        if !crate::triggers::on_pre_flip_side(ha, pier) {
            return None;
        }

        let fire_in_secs = crate::meridian::solar_secs_for_hour_angle(threshold_min / 60.0 - ha);
        if fire_in_secs > exposure_secs + SAFETY_MARGIN_SECS {
            return None; // frame finishes comfortably before the flip fires
        }
        // A flip long overdue is not imminent: a target hours west of the
        // meridian is routine (a run started on a setting target), and a
        // trigger that has not fired by then will not. Checked at gate entry
        // only (`announced` is set once this call holds), so a hold that began
        // legitimately runs to MERIDIAN_GATE_MAX_WAIT. A trigger that did not
        // fire only because the run was held gets its first running
        // evaluation before the frame goes.
        if !announced && fire_in_secs < -OVERDUE_GRACE_SECS {
            let trigger_can_fire = polled_ha.is_some_and(|published_ha| published_ha > 0.0);
            if trigger_can_fire {
                match wait_for_overdue_flip_to_start(ctx, lock).await {
                    OverdueFlip::Flipped => return None,
                    OverdueFlip::Canceled(result) => return Some(result),
                    OverdueFlip::Starting => {
                        let message = format!(
                            "Holding the next {exposure_secs:.0}s exposure for the meridian \
                             flip, which is {:.0} min overdue and starting now.",
                            -fire_in_secs / 60.0
                        );
                        tracing::info!("{}", message);
                        control.report(&message);
                        announced = true;
                        continue;
                    }
                    OverdueFlip::NotComing => {}
                }
            }
            let message = format!(
                "Meridian flip is overdue by {:.0} min and has not fired (hour angle \
                 {:+.2}h, threshold {:.0} min past meridian) — proceeding with the next \
                 {:.0}s exposure instead of waiting for it. Check that the flip trigger \
                 is enabled and that the mount reports its position.",
                -fire_in_secs / 60.0,
                ha,
                threshold_min,
                exposure_secs
            );
            tracing::warn!("{}", message);
            control.report(&message);
            return None;
        }
        // The gate waits for the trigger, which can fire only once the monitor
        // has published the target's hour angle (a target and a site are
        // known). Checked at gate entry only, like the overdue hatch.
        let trigger_can_fire = polled_ha.is_some_and(|published_ha| published_ha > 0.0);
        if !announced && !trigger_can_fire {
            let observed = match polled_ha {
                Some(published_ha) => format!("evaluating hour angle {published_ha:+.2}h"),
                None => "has no hour angle for the target yet".to_string(),
            };
            let message = format!(
                "Not holding the next {exposure_secs:.0}s exposure for a meridian flip: the \
                 target is {ha:+.2}h past the meridian but the flip trigger is {observed}, so \
                 it cannot fire. Exposing instead of waiting for a flip that will not happen — \
                 check that the observing site is set and a target is active."
            );
            tracing::warn!("{}", message);
            control.report(&message);
            return None;
        }
        if started.elapsed() > MERIDIAN_GATE_MAX_WAIT {
            let message = format!(
                "Meridian gate held the next exposure for {}s without observing a \
                 completed flip — proceeding anyway (the flip trigger remains the backstop)",
                started.elapsed().as_secs()
            );
            tracing::warn!("{}", message);
            control.report(&message);
            return None;
        }
        if !announced {
            let hold = crate::ProgressDetail::FlipHold {
                exposure_secs,
                fires_in_secs: fire_in_secs,
                hour_angle_hours: ha,
                threshold_min,
                tracking_stop_message: None,
            };
            tracing::info!("{}", hold.detail_text());
            control.report_detail(hold);
            announced = true;
        }
        tokio::select! {
            _ = sleep(POLL_INTERVAL) => {}
            _ = wait_for_cancellation(ctx.cancellation_token.clone()) => {
                return Some(InstructionResult::canceled("Exposure canceled"));
            }
        }
    }
}

/// What an overdue flip trigger did with its first running evaluation.
enum OverdueFlip {
    /// The flip has already completed for this target.
    Flipped,
    /// The trigger fired (or the operator asked) and the flip is on its way.
    Starting,
    /// The trigger had a running evaluation and did not fire, or no trigger
    /// monitor is running at all.
    NotComing,
    Canceled(InstructionResult),
}

/// Wait for an overdue flip trigger's first running evaluation since the run
/// was last held, and report what it did.
///
/// The trigger monitor publishes, under one lock, whether its last tick was a
/// running one and whether that tick fired the flip. A running tick that did
/// not fire the flip means the trigger cannot fire now (it is cooling down
/// after an earlier flip attempt, say), which is the case the overdue hatch is
/// for. Bounded so a stalled monitor costs one frame a quarter of a minute,
/// not the night.
async fn wait_for_overdue_flip_to_start(
    ctx: &InstructionContext,
    lock: &tokio::sync::RwLock<crate::triggers::TriggerState>,
) -> OverdueFlip {
    const FIRST_EVALUATION_GRACE: Duration = Duration::from_secs(15);
    const POLL_INTERVAL: Duration = Duration::from_millis(250);
    let deadline = tokio::time::Instant::now() + FIRST_EVALUATION_GRACE;
    loop {
        if let Some(result) = ctx.check_canceled() {
            return OverdueFlip::Canceled(result);
        }
        let verdict = match lock.read().await.flip_progress() {
            FlipProgress::Flipped => Some(OverdueFlip::Flipped),
            FlipProgress::Starting => Some(OverdueFlip::Starting),
            FlipProgress::NotComing | FlipProgress::Refused => Some(OverdueFlip::NotComing),
            FlipProgress::AwaitingEvaluation => None,
        };
        if let Some(verdict) = verdict {
            return verdict;
        }
        if tokio::time::Instant::now() >= deadline {
            tracing::warn!(
                "The trigger monitor did not evaluate the meridian flip within {} s of the \
                 run being held",
                FIRST_EVALUATION_GRACE.as_secs()
            );
            return OverdueFlip::NotComing;
        }
        tokio::select! {
            _ = sleep(POLL_INTERVAL) => {}
            _ = wait_for_cancellation(ctx.cancellation_token.clone()) => {
                return OverdueFlip::Canceled(InstructionResult::canceled("Exposure canceled"));
            }
        }
    }
}

/// Hour angle of this instruction's target now, in hours; `None` without a
/// target or a site. Taken from the target rather than read off
/// `TriggerState::current_hour_angle`, which the monitor writes only while a
/// run executes and does not clear between runs.
pub(crate) fn current_target_hour_angle(ctx: &InstructionContext) -> Option<f64> {
    Some(crate::meridian::target_hour_angle(
        ctx.target_ra?,
        ctx.target_dec?,
        ctx.run.rig.longitude?,
        ctx.run.clock.now_utc(),
    ))
}
