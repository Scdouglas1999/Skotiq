//! `Recenter`: the Drift Limit recovery, a Center run on the current target.

use super::*;
use crate::meridian::PierSide;

/// Solved reference and the planned target it belongs to. The target is
/// checked after acquiring the camera so a late frame cannot slew back to
/// a target the sequence has already left.
pub(in super::super) struct FrameReference {
    pub target_ra_deg: f64,
    pub target_dec_deg: f64,
    pub ra_deg: f64,
    pub dec_deg: f64,
}

/// What a trigger-fired recenter needs.
pub(in super::super) struct RecenterRequest<'a> {
    pub trigger_id: &'a str,
    pub trigger_name: &'a str,
    pub rig: &'a Rig,
    pub run: &'a RunControl,
    pub decisions: &'a DecisionLog,
    /// Whether the operator has been told about the current run of recenters
    /// that could not solve; a successful recenter ends that run.
    pub failure_told: &'a mut bool,
    pub camera_claim: &'a mut TriggerCameraClaim,
    pub reference: Option<FrameReference>,
    /// The run's meridian flip settings. A recenter that turns the mount to
    /// its other pier side is handled as a flip with them, and the guiding
    /// it restarts is judged against their post-settle RMS limit.
    pub flip_config: crate::MeridianFlipConfig,
}

pub(in super::super) async fn run(request: RecenterRequest<'_>) -> ActionFlow {
    let RecenterRequest {
        trigger_id,
        trigger_name,
        rig,
        run,
        decisions,
        failure_told,
        camera_claim,
        reference,
        flip_config,
    } = request;
    tracing::info!(
        "[DRIFT] Trigger '{}' fired - executing recenter",
        trigger_name
    );
    let mut target = rig.target().await;
    if let Some(reference) = reference {
        if target.ra_hours != Some(reference.target_ra_deg / 15.0)
            || target.dec_degrees != Some(reference.target_dec_deg)
        {
            return ActionFlow::NotRun;
        }
        target.ra_hours = Some(reference.ra_deg / 15.0);
        target.dec_degrees = Some(reference.dec_deg);
    }
    if target.ra_hours.is_none() || target.dec_degrees.is_none() {
        tracing::error!(
            "[DRIFT] Recenter requested but no target RA/Dec set; pausing for operator intervention"
        );
        run.pause(None);
        camera_claim.release().await;
        return ActionFlow::Finished;
    }
    let recenter_ctx = rig.instruction_context(target, run);
    let center_config = recenter_ctx.run.recenter_config();
    let guiding_before = crate::instructions::guiding_wanted(&recenter_ctx).await;
    let side_before = known_pier_side(rig).await;
    let result = crate::instructions::execute_center_in_run(
        &center_config,
        &recenter_ctx,
        None,
        crate::instructions::CenterRun {
            pause: crate::instructions::CenterPause::Stop(&run.is_paused),
            pier_side: crate::instructions::PierSideGuard::Keep,
        },
    )
    .await;
    if run.is_canceled() {
        camera_claim.release().await;
        return ActionFlow::Finished;
    }

    // A correction slew near the meridian can turn the mount over. The run
    // learns where it points and carries on as after a flip, holding the
    // camera until it has.
    if let (Some(before), Some(after)) = (side_before, known_pier_side(rig).await) {
        if before != after {
            recover_from_side_change(SideChange {
                ctx: &recenter_ctx,
                rig,
                run,
                trigger_name,
                before,
                after,
                flip_config,
                guiding_before,
            })
            .await;
            camera_claim.release().await;
            return ActionFlow::Finished;
        }
    }

    // Guiding the recenter stopped comes back before the capture loop gets
    // the camera, or its next frames are taken unguided.
    if guiding_before {
        if run.is_paused.load(Ordering::Relaxed) {
            // Started again before the first light frame after the resume.
            rig.trigger_state
                .write()
                .await
                .guiding
                .set_resume_pending(true);
        } else {
            restart_guiding_after_recenter(&recenter_ctx, run, &flip_config).await;
        }
    }
    // The solve exposures are done; the capture loop may go on.
    camera_claim.release().await;
    if result.status == NodeStatus::Canceled {
        tracing::info!(
            "[DRIFT] {}; the trigger asks again once the run resumes",
            result.message.as_deref().unwrap_or("Recenter stopped")
        );
        return ActionFlow::Finished;
    }
    let stop_on_quality_problems =
        crate::triggers::stops_on_quality_problems(Some(&rig.trigger_state)).await;
    if result.status == NodeStatus::Success {
        *failure_told = false;
    } else if result.setback() == Some(crate::instructions::Setback::CenterNotConverged)
        && !stop_on_quality_problems
    {
        // Not solving or converging (cloud, a sparse field) is a judgment, not
        // a fault: the frames carry on where the mount points and the operator
        // is told once per run of failures.
        let problem = format!(
            "{}. The mount stays where the last correction put it.",
            result
                .message
                .as_deref()
                .unwrap_or("Recenter did not converge")
        );
        if *failure_told {
            tracing::warn!("[DRIFT] Recenter failed again: {}", problem);
        } else {
            *failure_told = true;
            let continuation = crate::executor::quality_problem_continuation(
                &format!("{trigger_name} recenter"),
                &problem,
                serde_json::json!({ "trigger_id": trigger_id }),
            );
            tracing::warn!("[DRIFT] {}", continuation.operator_message);
            let (decision, line) = continuation.split();
            decisions.send(decision);
            run.send(line.into_event());
        }
    } else {
        tracing::warn!(
            "[DRIFT] Recenter failed: {:?} - pausing sequence",
            result.message
        );
        run.pause(None);
        run.held(format!(
            "DriftLimit recenter failed: {}",
            result.message.unwrap_or_default()
        ));
    }
    ActionFlow::Finished
}

/// The mount's pier side when it reports one.
async fn known_pier_side(rig: &Rig) -> Option<PierSide> {
    let mount_id = rig.devices().mount_id.as_deref()?;
    match rig.device_ops().mount_side_of_pier(mount_id).await {
        Ok(side @ (PierSide::East | PierSide::West)) => Some(side),
        Ok(PierSide::Unknown) => None,
        Err(error) => {
            tracing::debug!("[DRIFT] Pier side could not be read: {error}");
            None
        }
    }
}

/// Start guiding again on a fresh star and check it locks, as after a flip.
/// A guider that does not come back is a notice: the run images unguided and
/// tries again before later frames.
async fn restart_guiding_after_recenter(
    ctx: &crate::instructions::InstructionContext,
    run: &RunControl,
    flip_config: &crate::MeridianFlipConfig,
) {
    let crate::instructions::GuidingAfterRecenter::Unguided { problem } =
        crate::instructions::restart_guiding_after_recenter(
            ctx,
            "the recenter",
            flip_config.max_post_settle_rms_pixels,
        )
        .await
    else {
        return;
    };
    if ctx.stops_on_quality_problems().await {
        run.pause(Some(
            "Paused: guiding did not restart after a recenter".to_string(),
        ));
        run.held(problem);
        return;
    }
    ctx.notify_quality_problem_continuing("Resume guiding", &problem);
}

/// A pier side change a recenter's correction made.
struct SideChange<'a> {
    ctx: &'a crate::instructions::InstructionContext,
    rig: &'a Rig,
    run: &'a RunControl,
    trigger_name: &'a str,
    before: PierSide,
    after: PierSide,
    flip_config: crate::MeridianFlipConfig,
    guiding_before: bool,
}

/// The mount is on its other pier side: count it as a meridian flip, solve
/// where it really points, recenter and restart guiding, as after a planned
/// flip, and tell the operator. Whatever that comes to, the run carries on.
async fn recover_from_side_change(change: SideChange<'_>) {
    let SideChange {
        ctx,
        rig,
        run,
        trigger_name,
        before,
        after,
        mut flip_config,
        guiding_before,
    } = change;
    let paused = run.is_paused.load(Ordering::Relaxed);
    let notice = format!(
        "The mount turned from {} to {} of the pier during the {trigger_name} recenter. It is \
         counted as a meridian flip{}",
        side_words(before),
        side_words(after),
        match (paused, guiding_before) {
            (true, _) => ". The run is paused; once it resumes the drift check recenters.",
            (false, true) => {
                ": the run solves where the mount points, recenters, restarts guiding and \
                 carries on."
            }
            (false, false) => ": the run solves where the mount points, recenters and carries on.",
        }
    );
    tracing::warn!("[DRIFT] {notice}");
    run.warning(notice);
    let Some(flip) = crate::meridian_flip_executor::Flip::of(ctx) else {
        tracing::warn!("[DRIFT] No mount or target to recover the pointing on");
        return;
    };
    flip_config.resume_guiding = guiding_before;
    let mut recovery = crate::meridian_flip_executor::MeridianFlipExecutor::new(flip_config);
    if paused {
        recovery.record_side_change(&flip, after).await;
        if guiding_before {
            rig.trigger_state
                .write()
                .await
                .guiding
                .set_resume_pending(true);
        }
        return;
    }
    match recovery.recover_after_side_change(&flip, after).await {
        Ok(()) => {
            if guiding_before {
                let mut state = rig.trigger_state.write().await;
                state.guiding.set_resume_pending(false);
                state.guiding.set_unguided(false);
                state.set_guiding_enabled(true);
            }
            tracing::info!("[DRIFT] Recovered on the new pier side");
        }
        Err(problem) => {
            if guiding_before {
                // Tried again before the next light frame.
                rig.trigger_state
                    .write()
                    .await
                    .guiding
                    .set_resume_pending(true);
            }
            ctx.notify_quality_problem_continuing(
                "Recenter",
                &format!(
                    "After the pier side changed, the run could not recenter: {problem}. \
                     Imaging continues and the drift check recenters again."
                ),
            );
        }
    }
}

fn side_words(side: PierSide) -> &'static str {
    match side {
        PierSide::East => "the east side",
        PierSide::West => "the west side",
        PierSide::Unknown => "an unknown side",
    }
}
