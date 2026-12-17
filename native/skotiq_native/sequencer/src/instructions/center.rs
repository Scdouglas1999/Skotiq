//! Centering the target: plate-solve, correct and repeat until the pointing
//! is within tolerance, and the rotation it needs.

use super::*;

// Center instruction (Plate Solve + Sync + Slew Loop)

/// Where the operator sets how close counts as centered, as a failure names
/// it.
pub const CENTERING_TOLERANCE_SETTING: &str =
    "tolerance: Settings > Plate solving > Centering tolerance";

/// Receives a centering run's progress: the percent done and the step.
pub type CenterProgressSink<'a> = Option<&'a (dyn Fn(f64, &CenterProgress) + Send + Sync)>;

/// One step of a centering run.
#[derive(Debug, Clone, PartialEq)]
pub enum CenterProgress {
    Starting {
        accuracy_arcsec: f64,
    },
    Capturing {
        attempt: u32,
    },
    /// The attempt's frame solved: where the mount points, and how far that
    /// is from the target.
    Solved {
        attempt: u32,
        ra_hours: f64,
        dec_degrees: f64,
        separation_arcsec: f64,
    },
    /// The mount was synced to the solve; the correction slew is under way.
    Correcting {
        attempt: u32,
    },
    Centered {
        separation_arcsec: f64,
    },
    /// Turning the camera to the target's framing angle.
    Rotating {
        target_degrees: f64,
    },
}

impl CenterProgress {
    /// The attempt whose frame this step takes or works on; `None` before the
    /// first attempt and once the target is centered.
    pub fn attempt(&self) -> Option<u32> {
        match self {
            Self::Capturing { attempt }
            | Self::Solved { attempt, .. }
            | Self::Correcting { attempt } => Some(*attempt),
            Self::Starting { .. } | Self::Centered { .. } | Self::Rotating { .. } => None,
        }
    }

    /// How far from the target this step measured the mount pointing.
    pub fn separation_arcsec(&self) -> Option<f64> {
        match self {
            Self::Solved {
                separation_arcsec, ..
            }
            | Self::Centered { separation_arcsec } => Some(*separation_arcsec),
            _ => None,
        }
    }
}

/// How long a centering frame's solve may take: a hung solver (stalled IO, a
/// bad catalog, a zombie child) would otherwise hold the step until someone
/// presses cancel, which an unattended night never does.
pub(crate) const CENTER_SOLVE_TIMEOUT: Duration = Duration::from_secs(180);

/// A Center's correction slew: the mount must report moving within 5 s and
/// stop within 300 s; a failed state read is polled again.
pub(crate) const CENTER_CORRECTION_SLEW: SlewWaitBounds = SlewWaitBounds {
    start: Some(SlewStartBound {
        within: Duration::from_secs(5),
        poll: Duration::from_millis(500),
        proceed_if_never: false,
    }),
    ..CENTER_SLEW_IN_PROGRESS
};

/// A slew already under way when a Center starts.
pub(crate) const CENTER_SLEW_IN_PROGRESS: SlewWaitBounds =
    SlewWaitBounds::in_progress("Centering", Duration::from_secs(300));

/// A Center's correction-slew wait as [`center_on`] runs it and `center`
/// reads it: first report motion, then idle. The startup phase is essential
/// for ASCOM/Alpaca/INDI drivers that acknowledge the command before their
/// `Slewing` property changes.
#[cfg(test)]
pub(crate) async fn wait_for_centering_correction_slew(
    mount_id: &str,
    ctx: &InstructionContext,
) -> Result<(), InstructionResult> {
    centering_slew_wait(mount_id, ctx, CENTER_CORRECTION_SLEW).await
}

/// Wait for the mount to report it is no longer slewing, aborting the slew
/// when centering is canceled or the slew overruns its completion timeout.
pub(crate) async fn wait_until_mount_stops(
    mount_id: &str,
    ctx: &InstructionContext,
) -> Result<(), InstructionResult> {
    centering_slew_wait(mount_id, ctx, CENTER_SLEW_IN_PROGRESS).await
}

async fn centering_slew_wait(
    mount_id: &str,
    ctx: &InstructionContext,
    bounds: SlewWaitBounds,
) -> Result<(), InstructionResult> {
    let outcome = wait_for_slew(&ctx.run.device_ops, mount_id, bounds, &|| {
        ctx.check_canceled()
    })
    .await;
    slew_wait_result(outcome, bounds)
}

/// A Center's answer to how its slew wait under `bounds` went.
fn slew_wait_result(
    outcome: SlewWait<InstructionResult>,
    bounds: SlewWaitBounds,
) -> Result<(), InstructionResult> {
    match outcome {
        SlewWait::Done => Ok(()),
        SlewWait::Stopped {
            reason,
            phase,
            abort,
        } => {
            if let Err(error) = abort {
                match phase {
                    SlewPhase::Starting => tracing::warn!(
                        "Centering: abort-slew failed while canceling before the correction \
                         slew started ({}); the mount may still be moving",
                        error
                    ),
                    SlewPhase::Moving => tracing::warn!(
                        "Centering: abort-slew failed while canceling the in-progress \
                         slew ({}); the mount may still be moving",
                        error
                    ),
                }
            }
            Err(reason)
        }
        SlewWait::NeverStarted { abort } => {
            if let Err(error) = abort {
                tracing::warn!(
                    "Centering: abort-slew failed after the correction slew never reported \
                     startup ({}); the mount may still be moving",
                    error
                );
            }
            Err(InstructionResult::failure(format!(
                "Centering correction slew did not report startup within {}s",
                bounds.start.map_or(0, |start| start.within.as_secs())
            )))
        }
        SlewWait::Overran { abort } => {
            if let Err(error) = abort {
                tracing::warn!(
                    "Centering: abort-slew failed after the correction slew overran its \
                     completion timeout ({}); the mount may still be moving",
                    error
                );
            }
            Err(InstructionResult::failure(format!(
                "The mount was still slewing after {}s; centering stopped instead of \
                 taking a frame while it moved",
                bounds.complete.as_secs()
            )))
        }
        SlewWait::ReadFailed(error) => Err(InstructionResult::failure(format!(
            "The mount's slewing state could not be read: {error}"
        ))
        .caused_by(&error)),
    }
}

/// How a centering run judges and corrects the pointing. A Center step and a
/// run's own recenters take theirs from the step's [`CenterConfig`] and the
/// operator's tolerance ([`CenterPolicy::for_step`]); the post-flip centering
/// takes the run's recenter policy.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct CenterPolicy {
    /// How close to the target counts as centered, in arcseconds.
    pub tolerance_arcsec: f64,
    pub max_attempts: u32,
    /// Each correction syncs the mount to the solve and slews to the target;
    /// off, it slews by the measured error and leaves the pointing model.
    pub sync_mount: bool,
}

/// How far a solve landed from the target.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct PointingError {
    pub ra_arcsec: f64,
    pub dec_arcsec: f64,
    /// The angle between the two on the sky.
    pub total_arcsec: f64,
}

/// From `target` (RA hours, Dec degrees) to `solved` (RA degrees, Dec
/// degrees), as a plate solve answers.
pub(crate) fn pointing_error(target: (f64, f64), solved: (f64, f64)) -> PointingError {
    let (target_ra_hours, target_dec) = target;
    let (solved_ra_deg, solved_dec) = solved;
    let ra_offset_hours = crate::meridian::wrap_hours((solved_ra_deg / 15.0) - target_ra_hours);
    PointingError {
        ra_arcsec: ra_offset_hours * 15.0 * 3600.0 * target_dec.to_radians().cos(),
        dec_arcsec: (solved_dec - target_dec) * 3600.0,
        total_arcsec: skotiq_astro_math::angular_separation(
            target_ra_hours * 15.0,
            target_dec,
            solved_ra_deg,
            solved_dec,
        ) * 3600.0,
    }
}

impl CenterPolicy {
    /// A Center step's policy: its attempts and sync choice, at its own
    /// accuracy or else the operator's centering tolerance.
    pub(crate) fn for_step(config: &CenterConfig, tolerance_setting_arcsec: f64) -> Self {
        Self {
            tolerance_arcsec: config.accuracy_arcsec.unwrap_or(tolerance_setting_arcsec),
            max_attempts: config.max_attempts,
            sync_mount: config.sync_mount,
        }
    }

    pub(crate) fn is_centered(&self, separation_arcsec: f64) -> bool {
        separation_arcsec <= self.tolerance_arcsec
    }
}

/// The correction a centering attempt makes: sync the mount to the solve and
/// send it to the target, or, without sync, offset where it was last sent by
/// the measured error. Returns where to slew; `Err` is a failed sync.
pub(crate) async fn correct_pointing(
    device_ops: &SharedDeviceOps,
    mount_id: &str,
    sync_mount: bool,
    commanded: (f64, f64),
    target: (f64, f64),
    solved_ra_hours_dec: (f64, f64),
) -> Result<(f64, f64), crate::device_ops::DeviceError> {
    if sync_mount {
        device_ops
            .mount_sync(mount_id, solved_ra_hours_dec.0, solved_ra_hours_dec.1)
            .await?;
        Ok(target)
    } else {
        Ok(offset_by_pointing_error(
            commanded,
            target,
            solved_ra_hours_dec,
        ))
    }
}

/// Execute a center instruction (plate solve + sync + slew loop)
pub async fn execute_center(
    config: &CenterConfig,
    ctx: &InstructionContext,
    progress_callback: CenterProgressSink<'_>,
) -> InstructionResult {
    execute_center_in_run(config, ctx, progress_callback, CenterRun::default()).await
}

/// What a run asks of a centering loop beyond its step's settings.
#[derive(Clone, Copy, Default)]
pub(crate) struct CenterRun<'a> {
    pub pause: CenterPause<'a>,
    pub pier_side: PierSideGuard,
}

/// What a run's pause does to a centering loop in progress. Checked before
/// each attempt's frame and before each correction.
#[derive(Clone, Copy, Default)]
pub(crate) enum CenterPause<'a> {
    /// Nothing: a centering outside a run, or one the caller pauses itself.
    #[default]
    Ignored,
    /// Hold until the run resumes, then carry on (a Center step).
    Hold(&'a crate::node::context::PauseGate),
    /// End the centering, reported canceled: the run's own recenter, whose
    /// trigger asks again once the run resumes. The flag is the run's pause.
    Stop(&'a AtomicBool),
}

/// Whether a centering correction may move the mount to its other pier side.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum PierSideGuard {
    /// Correct by a slew wherever the mount takes it.
    #[default]
    Off,
    /// Ask the mount where a correction slew would end up first; when it
    /// would change sides and the error is small, correct by guide pulses,
    /// which never change sides.
    Keep,
}

/// [`execute_center`] for a run that pauses or guards the pier side.
pub(crate) async fn execute_center_in_run(
    config: &CenterConfig,
    ctx: &InstructionContext,
    progress_callback: CenterProgressSink<'_>,
    run: CenterRun<'_>,
) -> InstructionResult {
    // Capture, solve, sync and correction slews are one move of the mount.
    let motion = MountMotion::begin(ctx, "center").await;
    let result = center(config, ctx, progress_callback, run).await;
    motion.end().await;
    result
}

async fn center(
    config: &CenterConfig,
    ctx: &InstructionContext,
    progress_callback: CenterProgressSink<'_>,
    run: CenterRun<'_>,
) -> InstructionResult {
    let policy = CenterPolicy::for_step(config, ctx.run.centering_tolerance_arcsec());
    let accuracy_arcsec = policy.tolerance_arcsec;
    let mount_id = match ctx.mount_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };
    let camera_id = match ctx.camera_id() {
        Ok(id) => id.to_string(),
        Err(e) => return e,
    };

    let (target_ra_hours, target_dec) = if config.use_target_coords {
        match (ctx.target_ra, ctx.target_dec) {
            (Some(ra), Some(dec)) => (ra, dec),
            _ => return InstructionResult::failure("No target coordinates available"),
        }
    } else if let (Some(ra), Some(dec)) = (config.custom_ra, config.custom_dec) {
        (ra, dec)
    } else {
        // The read-back is in the mount's frame (of date); the centering
        // target, like the plate solves it is compared with and the slew it
        // is sent to, is J2000. Used raw, "center where the mount points"
        // centered about 20' away.
        match ctx.run.device_ops.mount_get_coordinates(&mount_id).await {
            Ok((ra, dec)) => match ctx
                .run.device_ops
                .mount_readback_to_j2000(&mount_id, ra, dec)
                .await
            {
                Ok(j2000) => j2000,
                Err(e) => {
                    return InstructionResult::failure(format!(
                        "The mount's current position could not be expressed in J2000: {}",
                        e
                    )).caused_by(&e)
                }
            },
            Err(e) => {
                return InstructionResult::failure(format!(
                    "Custom center coordinates were not provided and current mount coordinates could not be read: {}",
                    e
                )).caused_by(&e)
            }
        }
    };

    // Same placeholder gate as `execute_slew`: Center slews too, and it is the
    // node an automated sequence usually uses instead of a bare Slew, so
    // leaving it ungated would leave the defect reachable by the more common
    // authoring pattern. Custom / mount-current coordinates are the operator's
    // own numbers and are never gated.
    if config.use_target_coords {
        if let Some(reason) = unset_target_pointing_reason(
            ctx.target_name.as_deref(),
            target_ra_hours,
            target_dec,
            "center on target",
        ) {
            tracing::warn!("{reason}");
            return InstructionResult::failure_because(reason, Setback::TargetUnset);
        }
    }

    // Every attempt captures through whatever the wheel holds: the node's own
    // filter when it names one, and never the dark slot a stopped calibration
    // run can leave loaded.
    if let Err(result) = select_step_filter(ctx, "Center", config.filter.as_deref()).await {
        return result;
    }

    // A Go to that hands over to centering may still be moving: a frame taken
    // then trails.
    match ctx.run.device_ops.mount_is_slewing(&mount_id).await {
        Ok(false) => {}
        Ok(true) => {
            if let Err(result) = wait_until_mount_stops(&mount_id, ctx).await {
                return result;
            }
        }
        Err(error) => tracing::warn!(
            "Centering: could not read whether the mount is slewing ({}); starting anyway",
            error
        ),
    }

    tracing::info!(
        "Centering on RA: {:.4}°, Dec: {:.4}° (accuracy: {:.1}\")",
        target_ra_hours * 15.0,
        target_dec,
        accuracy_arcsec
    );

    if let Some(cb) = progress_callback {
        cb(0.0, &CenterProgress::Starting { accuracy_arcsec });
    }

    let frame_what = |attempt: u32| format!("on the centering frame (attempt {})", attempt);
    let end = center_on(
        ctx,
        CenterOn {
            mount_id: &mount_id,
            camera_id: &camera_id,
            target: (target_ra_hours, target_dec),
            policy,
            exposure_secs: config.exposure_duration,
            site: CaptureSite::CenterFrame,
            frame_what: &frame_what,
            settle: CenterSettle::AfterCorrection {
                min: CENTER_SETTLE_MIN,
            },
            correction_slew: CENTER_CORRECTION_SLEW,
            correction_stop: ("centering correction", crate::GuidingStopReason::MountMove),
            no_solver_ends: true,
            pause: run.pause,
            pier_side: run.pier_side,
        },
        progress_callback,
    )
    .await
    .end;
    match end {
        CenterEnd::Centered {
            attempt,
            separation_arcsec,
            solve,
            close_enough,
        } => {
            if let Some(note) = &close_enough {
                tracing::warn!("Center: {note}");
                if let Some(event_tx) = &ctx.run.event_tx {
                    let _ = event_tx.send(crate::executor::ExecutorEvent::Warning {
                        message: note.clone(),
                    });
                }
            }
            // Only the solve centering ends on is drift for the DriftLimit
            // trigger: an attempt about to be corrected is routinely far off.
            if let Some(trigger_state_lock) = &ctx.run.trigger_state {
                trigger_state_lock.write().await.update_plate_solve(
                    solve.ra_degrees,
                    solve.dec_degrees,
                    solve.pixel_scale,
                );
            }
            if let Some(cb) = progress_callback {
                cb(95.0, &CenterProgress::Centered { separation_arcsec });
            }
            // The target's framing rotation is part of centering; with none
            // set, or no rotator, it is a clean skip.
            if let Err(rotate_err) = apply_center_rotation(ctx, attempt, progress_callback).await {
                return rotate_err;
            }
            if let Some(cb) = progress_callback {
                cb(100.0, &CenterProgress::Centered { separation_arcsec });
            }
            InstructionResult::success_with_message(match close_enough {
                Some(note) => note,
                None => format!(
                    "Centered within {:.1}\" after {} attempt{}",
                    separation_arcsec,
                    attempt,
                    if attempt == 1 { "" } else { "s" }
                ),
            })
        }
        CenterEnd::NotConverged { solved, .. } => InstructionResult::failure_because(
            format!(
                "Failed to center within {:.1}\" after {} attempts, {} of which solved \
                 ({CENTERING_TOLERANCE_SETTING})",
                accuracy_arcsec, policy.max_attempts, solved
            ),
            Setback::CenterNotConverged,
        ),
        CenterEnd::Stopped(CenterStop::Frame(FrameEnd::Stopped { abort })) => {
            if let Err(error) = abort {
                tracing::warn!(
                    "Center: abort-exposure failed on cancel ({}); the camera may still be \
                     integrating and the next instruction can find it busy",
                    error
                );
            }
            InstructionResult::canceled("Center canceled")
        }
        CenterEnd::Stopped(CenterStop::CorrectionSlewCommand { abort }) => {
            if let Err(error) = abort {
                tracing::warn!(
                    "Center: abort-slew failed while canceling the correction slew ({}); \
                     the mount may still be moving",
                    error
                );
            }
            InstructionResult::canceled("Center canceled")
        }
        CenterEnd::Stopped(CenterStop::Attempt) => ctx
            .check_canceled()
            .unwrap_or_else(|| InstructionResult::canceled("Center canceled")),
        CenterEnd::Stopped(CenterStop::Paused) => {
            InstructionResult::canceled("Centering stopped: the run was paused")
        }
        CenterEnd::Stopped(_) => InstructionResult::canceled("Center canceled"),
        CenterEnd::FrameFailed(failure) => {
            InstructionResult::failure(format!("Failed to capture image: {failure}"))
                .caused_by(&failure.error)
        }
        CenterEnd::NoSolver(e) => InstructionResult::failure(e.to_string()).caused_by(&e),
        CenterEnd::SyncFailed { attempt, error } => InstructionResult::failure(format!(
            "Mount sync failed during centering on attempt {}: {}",
            attempt, error
        ))
        .caused_by(&error),
        CenterEnd::SlewCommandFailed { attempt, error } => InstructionResult::failure(format!(
            "Correction slew command failed during centering on attempt {}: {}",
            attempt, error
        ))
        .caused_by(&error),
        CenterEnd::CorrectionSlew(outcome) => {
            match slew_wait_result(outcome, CENTER_CORRECTION_SLEW) {
                Ok(()) => {
                    unreachable!("center_on ends on a correction slew only when it did not finish")
                }
                Err(result) => result,
            }
        }
    }
}

/// When a centering loop lets the mount settle before a frame.
#[derive(Debug, Clone, Copy)]
pub(crate) enum CenterSettle {
    /// After each correction slew, at least `min`.
    AfterCorrection { min: Duration },
    /// Before every frame, the first one too, at least `min`.
    BeforeEveryFrame { min: Duration },
}

/// One centering loop's target, devices and policy. A Center step and the
/// post-flip centering each pass their own.
pub(crate) struct CenterOn<'a> {
    pub mount_id: &'a str,
    pub camera_id: &'a str,
    /// RA hours, Dec degrees (J2000).
    pub target: (f64, f64),
    pub policy: CenterPolicy,
    pub exposure_secs: f64,
    pub site: CaptureSite,
    /// Names attempt `n`'s frame in a camera retry's warning.
    pub frame_what: &'a (dyn Fn(u32) -> String + Sync),
    pub settle: CenterSettle,
    pub correction_slew: SlewWaitBounds,
    /// What a guider stopped before a correction is told, and why.
    pub correction_stop: (&'static str, crate::GuidingStopReason),
    /// A machine with no plate solver ends the centering (`true`), or each
    /// attempt counts it as a frame that did not solve.
    pub no_solver_ends: bool,
    pub pause: CenterPause<'a>,
    pub pier_side: PierSideGuard,
}

/// Why a frame did not solve.
#[derive(Debug, Clone)]
pub(crate) enum SolveMiss {
    NoSolution,
    TimedOut(Duration),
    Error(crate::device_ops::DeviceError),
}

/// Where a centering loop saw the run stop.
#[derive(Debug)]
pub(crate) enum CenterStop {
    /// Before an attempt began.
    Attempt,
    Settle,
    Frame(FrameEnd),
    Solve,
    /// While the correction slew was commanded; `abort` is how its abort went.
    CorrectionSlewCommand {
        abort: Result<(), crate::device_ops::DeviceError>,
    },
    /// The run was paused under [`CenterPause::Stop`].
    Paused,
}

/// How a centering loop ended.
#[derive(Debug)]
pub(crate) enum CenterEnd {
    Centered {
        attempt: u32,
        separation_arcsec: f64,
        solve: crate::device_ops::PlateSolveResult,
        /// Accepted outside the tolerance because the solves stopped closing
        /// in; says so in words.
        close_enough: Option<String>,
    },
    /// Every attempt ran. `last_miss` is the last frame that did not solve;
    /// `solved` is how many frames did.
    NotConverged {
        last_miss: Option<SolveMiss>,
        solved: u32,
    },
    Stopped(CenterStop),
    FrameFailed(crate::DeviceFailure),
    NoSolver(crate::device_ops::DeviceError),
    SyncFailed {
        attempt: u32,
        error: crate::device_ops::DeviceError,
    },
    SlewCommandFailed {
        attempt: u32,
        error: crate::device_ops::DeviceError,
    },
    /// The correction slew did not finish (never started, overran, a read
    /// failed, or the run stopped while it moved).
    CorrectionSlew(SlewWait<InstructionResult>),
}

/// How a centering loop ended, and whether any of its frames solved: with
/// none, where the mount points is unknown.
#[derive(Debug)]
pub(crate) struct Centering {
    pub end: CenterEnd,
    pub solved: bool,
}

/// Center `plan.target`: take a frame, solve it, and correct the pointing
/// until a solve lands within the policy's tolerance or the attempts run out.
/// The run's Stop ends it wherever it is.
pub(crate) async fn center_on(
    ctx: &InstructionContext,
    plan: CenterOn<'_>,
    progress_callback: CenterProgressSink<'_>,
) -> Centering {
    let mut solved = false;
    let end = center_attempts(ctx, plan, progress_callback, &mut solved).await;
    Centering { end, solved }
}

async fn center_attempts(
    ctx: &InstructionContext,
    plan: CenterOn<'_>,
    progress_callback: CenterProgressSink<'_>,
    solved_any: &mut bool,
) -> CenterEnd {
    let CenterOn {
        mount_id,
        camera_id,
        target,
        policy,
        exposure_secs,
        site,
        frame_what,
        settle,
        correction_slew,
        correction_stop,
        no_solver_ends,
        pause,
        pier_side,
    } = plan;
    let (target_ra_hours, target_dec) = target;
    // Where the mount was last sent. Without sync each correction offsets
    // this by the measured error; re-deriving it from the target would throw
    // the earlier corrections away.
    let mut commanded = target;
    let mut last_miss = None;
    let mut solves = 0_u32;
    // The separation of the previous solve, to see whether the corrections
    // still close in.
    let mut previous_separation: Option<f64> = None;
    // Guide pulses are timed at an assumed rate and sign; a nudge the next
    // solve finds no closer stops them, and the corrections slew.
    let mut nudged_last = false;
    let mut nudge_ok = true;
    let close_enough_arcsec = policy.tolerance_arcsec * ctx.run.centering_close_enough_multiple();

    for attempt in 1..=policy.max_attempts {
        if let Err(stop) = honor_pause(ctx, pause).await {
            return CenterEnd::Stopped(stop);
        }
        if ctx.check_canceled().is_some() {
            return CenterEnd::Stopped(CenterStop::Attempt);
        }
        if let CenterSettle::BeforeEveryFrame { min } = settle {
            if settle_before_frame(mount_id, ctx, min).await.is_err() {
                return CenterEnd::Stopped(CenterStop::Settle);
            }
        }

        // Why: attempt is a u32 loop counter bounded by max_attempts (also u32);
        // both lossless to f64.
        let attempt_progress = (f64::from(attempt - 1) / f64::from(policy.max_attempts)) * 100.0;
        tracing::info!("Center attempt {}/{}", attempt, policy.max_attempts);
        if let Some(cb) = progress_callback {
            cb(attempt_progress, &CenterProgress::Capturing { attempt });
        }

        // A transient camera fault retries the capture under the run's camera
        // retry budget; it is not a centering attempt. Full resolution and
        // 1x1 binning give the solver the most stars.
        let image_data = match take_frame(
            ctx,
            site,
            crate::device_ops::ExposureRequest::new(camera_id, exposure_secs),
            &frame_what(attempt),
        )
        .await
        {
            Ok(data) => {
                tracing::info!(
                    "[SEQ] Exposure completed: {}x{} image ({} pixels)",
                    data.width,
                    data.height,
                    data.data.len()
                );
                data
            }
            Err(FrameEnd::Failed(failure)) => return CenterEnd::FrameFailed(failure),
            Err(stopped) => return CenterEnd::Stopped(CenterStop::Frame(stopped)),
        };

        // The target hint lets a local solver search near it instead of the
        // whole sky. A solve that runs out of time counts as a failed one.
        let solve_result = tokio::select! {
            result = tokio::time::timeout(
                CENTER_SOLVE_TIMEOUT,
                ctx.run.device_ops.plate_solve(
                    &image_data,
                    Some(target_ra_hours * 15.0),
                    Some(target_dec),
                    None,
                ),
            ) => {
                let miss = match result {
                    Ok(Ok(result)) if result.success => Ok(result),
                    Ok(Ok(_)) => Err(SolveMiss::NoSolution),
                    Ok(Err(e @ crate::device_ops::DeviceError::NO_PLATE_SOLVER)) if no_solver_ends => {
                        return CenterEnd::NoSolver(e);
                    }
                    Ok(Err(e)) => Err(SolveMiss::Error(e)),
                    Err(_) => Err(SolveMiss::TimedOut(CENTER_SOLVE_TIMEOUT)),
                };
                match miss {
                    Ok(result) => result,
                    Err(miss) => {
                        tracing::warn!("Plate solve on attempt {} did not solve: {:?}", attempt, miss);
                        last_miss = Some(miss);
                        continue;
                    }
                }
            }
            _ = wait_for_cancellation(ctx.cancellation_token.clone()) => {
                tracing::info!("Centering stopped during plate solve");
                return CenterEnd::Stopped(CenterStop::Solve);
            }
        };
        *solved_any = true;
        solves += 1;

        let separation_arcsec =
            pointing_error(target, (solve_result.ra_degrees, solve_result.dec_degrees))
                .total_arcsec;
        tracing::info!("Current separation: {:.1}\" from target", separation_arcsec);

        if let Some(cb) = progress_callback {
            cb(
                attempt_progress + 50.0 / f64::from(policy.max_attempts),
                &CenterProgress::Solved {
                    attempt,
                    ra_hours: solve_result.ra_degrees / 15.0,
                    dec_degrees: solve_result.dec_degrees,
                    separation_arcsec,
                },
            );
        }

        // A correction is verified by the next frame, not assumed.
        if policy.is_centered(separation_arcsec) {
            return CenterEnd::Centered {
                attempt,
                separation_arcsec,
                solve: solve_result,
                close_enough: None,
            };
        }
        let last_attempt = attempt == policy.max_attempts;
        let stalled = stopped_closing_in(previous_separation, separation_arcsec);
        if (last_attempt || stalled) && separation_arcsec <= close_enough_arcsec {
            let why = if stalled {
                "the corrections stopped closing in"
            } else {
                "the attempts ran out"
            };
            let note = format!(
                "Centered {separation_arcsec:.1}\" from the target after {attempt} attempt{}: \
                 outside the {:.1}\" tolerance, but {why}, so the pointing is accepted as \
                 close enough (within {close_enough_arcsec:.0}\")",
                if attempt == 1 { "" } else { "s" },
                policy.tolerance_arcsec,
            );
            return CenterEnd::Centered {
                attempt,
                separation_arcsec,
                solve: solve_result,
                close_enough: Some(note),
            };
        }
        if nudged_last && previous_separation.is_some_and(|previous| separation_arcsec >= previous)
        {
            tracing::warn!(
                "Centering: the guide pulses did not bring the mount closer ({separation_arcsec:.1}\"); \
                 correcting by slews from here"
            );
            nudge_ok = false;
        }
        nudged_last = false;
        previous_separation = Some(separation_arcsec);

        if let Err(stop) = honor_pause(ctx, pause).await {
            return CenterEnd::Stopped(stop);
        }
        // A guider started since the centering began is stopped before each
        // correction: one left guiding pulls the mount back toward its lock
        // point after it.
        crate::guiding_stop::stop_guider_for_move(
            &ctx.run.device_ops,
            correction_stop.0,
            correction_stop.1,
        )
        .await;
        if pier_side == PierSideGuard::Keep && nudge_ok {
            let to = if policy.sync_mount {
                target
            } else {
                offset_by_pointing_error(
                    commanded,
                    target,
                    (solve_result.ra_degrees / 15.0, solve_result.dec_degrees),
                )
            };
            let solved = (solve_result.ra_degrees, solve_result.dec_degrees);
            if nudge_instead_of_slew(ctx, mount_id, to, pointing_error(target, solved), pause).await
            {
                nudged_last = true;
                if let CenterSettle::AfterCorrection { min } = settle {
                    if settle_before_frame(mount_id, ctx, min).await.is_err() {
                        return CenterEnd::Stopped(CenterStop::Settle);
                    }
                }
                continue;
            }
        }
        // Synced, the mount is told where it really points, so the slew to
        // the target moves by the true pointing error.
        commanded = match correct_pointing(
            &ctx.run.device_ops,
            mount_id,
            policy.sync_mount,
            commanded,
            target,
            (solve_result.ra_degrees / 15.0, solve_result.dec_degrees),
        )
        .await
        {
            Ok(commanded) => commanded,
            Err(error) => return CenterEnd::SyncFailed { attempt, error },
        };

        tracing::info!("Slewing to correct position...");
        if let Some(cb) = progress_callback {
            cb(
                attempt_progress + 75.0 / f64::from(policy.max_attempts),
                &CenterProgress::Correcting { attempt },
            );
        }

        tokio::select! {
            result = ctx.run.device_ops.mount_slew_to_coordinates(mount_id, commanded.0, commanded.1) => {
                if let Err(error) = result {
                    return CenterEnd::SlewCommandFailed { attempt, error };
                }
            }
            _ = wait_for_cancellation(ctx.cancellation_token.clone()) => {
                tracing::info!("Centering stopped during the correction slew, aborting it");
                let abort = ctx.run.device_ops.mount_abort_slew(mount_id).await;
                return CenterEnd::Stopped(CenterStop::CorrectionSlewCommand { abort });
            }
        }

        // The slew command returns once issued (ASCOM/Alpaca async slews, INDI
        // set-coords), not when the mount stops; a frame taken before it stops
        // trails, the solve mis-corrects and the attempts burn out.
        match wait_for_slew(&ctx.run.device_ops, mount_id, correction_slew, &|| {
            ctx.check_canceled()
        })
        .await
        {
            SlewWait::Done => {}
            unfinished => return CenterEnd::CorrectionSlew(unfinished),
        }

        if let CenterSettle::AfterCorrection { min } = settle {
            if settle_before_frame(mount_id, ctx, min).await.is_err() {
                return CenterEnd::Stopped(CenterStop::Settle);
            }
        }
    }

    CenterEnd::NotConverged {
        last_miss,
        solved: solves,
    }
}

/// A correction that removed less than a fifth of the previous error has
/// stopped closing in: on a drifting mount the drift between a solve and its
/// correction is the floor the attempts cannot get under.
fn stopped_closing_in(previous_arcsec: Option<f64>, now_arcsec: f64) -> bool {
    previous_arcsec.is_some_and(|previous| now_arcsec > previous * 0.8)
}

/// The largest pointing error corrected by guide pulses when a slew would
/// turn the mount over. At an assumed half-sidereal guide rate this is about
/// two minutes of pulses; past it the slew goes ahead and the caller handles
/// the side change.
pub(crate) const NUDGE_MAX_ARCSEC: f64 = 900.0;

/// The guide rate pulses are timed at when the mount does not report its
/// own: half sidereal, the usual ASCOM default, in arcseconds of axis motion
/// per second.
const NUDGE_ASSUMED_GUIDE_RATE_ARCSEC_PER_SEC: f64 =
    PulseGuideSupport::HALF_SIDEREAL_DEG_PER_SEC * 3600.0;

/// The share of the measured error one round of pulses aims to remove. A
/// mount's real rate can differ from the one it reports or the one assumed;
/// aiming short keeps the next solve on the same side of the target for any
/// rate up to about 1.4 times that, so the attempts close in instead of
/// overshooting.
const NUDGE_SHARE: f64 = 0.7;

/// The longest single pulse: drivers refuse or cap long ones.
const NUDGE_MAX_PULSE_MS: u32 = 5_000;

/// Before a correction slew to `to` (J2000 RA hours, Dec degrees): when the
/// mount says the slew would end on its other pier side and the error is
/// small, correct by guide pulses instead. True when it pulsed, even in part,
/// so the next frame measures where the mount now is; false when the slew
/// should go ahead (same side, a mount that cannot say, an error too large,
/// or a mount that takes no pulses).
async fn nudge_instead_of_slew(
    ctx: &InstructionContext,
    mount_id: &str,
    to: (f64, f64),
    error: PointingError,
    pause: CenterPause<'_>,
) -> bool {
    let ops = &ctx.run.device_ops;
    let now = match ops.mount_side_of_pier(mount_id).await {
        Ok(side @ (PierSide::East | PierSide::West)) => side,
        _ => return false,
    };
    let destination = match ops
        .mount_destination_side_of_pier(mount_id, to.0, to.1)
        .await
    {
        Ok(Some(side)) => side,
        Ok(None) => return false,
        Err(error) => {
            tracing::debug!("Centering: the mount could not say where the slew would end: {error}");
            return false;
        }
    };
    if destination == now {
        return false;
    }
    let support = ops
        .mount_pulse_guide_support(mount_id)
        .await
        .unwrap_or_default();
    if support.can_pulse_guide == Some(false) {
        let message = format!(
            "The mount does not take guide pulses, so centering corrects with a slew, which may \
             turn it to its {destination:?} side of the pier. Skotiq handles that as a meridian \
             flip if it happens."
        );
        tracing::warn!("Centering: {message}");
        if let Some(tx) = &ctx.run.event_tx {
            let _ = tx.send(crate::executor::ExecutorEvent::Warning { message });
        }
        return false;
    }
    if error.total_arcsec > NUDGE_MAX_ARCSEC {
        tracing::warn!(
            "Centering: the correction slew would turn the mount to its {:?} side and the \
             error ({:.0}\") is too large to pulse; slewing",
            destination,
            error.total_arcsec
        );
        return false;
    }
    let usable = |rate: f64| rate.is_finite() && rate > 0.0;
    let (ra_rate, dec_rate, rate_source) = match support.guide_rates_deg_per_sec {
        Some((ra, dec)) if usable(ra) && usable(dec) => {
            (ra * 3600.0, dec * 3600.0, "as the mount reports")
        }
        _ => (
            NUDGE_ASSUMED_GUIDE_RATE_ARCSEC_PER_SEC,
            NUDGE_ASSUMED_GUIDE_RATE_ARCSEC_PER_SEC,
            "assumed half sidereal: the mount does not report its guide rates",
        ),
    };
    tracing::info!(
        "Centering: a correction slew would turn the mount to its {:?} side; correcting the \
         {:.0}\" error by guide pulses instead, at guide rates RA {ra_rate:.2}\"/s, Dec \
         {dec_rate:.2}\"/s ({rate_source})",
        destination,
        error.total_arcsec
    );
    // RA axis motion is the on-sky RA error over cos(Dec); a solve east of
    // the target (positive RA error) is corrected by a pulse west.
    let cos_dec = to.1.to_radians().cos().abs().max(0.05);
    let pulses = [
        (
            if error.ra_arcsec > 0.0 {
                GuideDirection::West
            } else {
                GuideDirection::East
            },
            error.ra_arcsec.abs() / cos_dec,
            ra_rate,
        ),
        (
            if error.dec_arcsec > 0.0 {
                GuideDirection::South
            } else {
                GuideDirection::North
            },
            error.dec_arcsec.abs(),
            dec_rate,
        ),
    ];
    let mut pulsed = false;
    for (direction, axis_arcsec, rate) in pulses {
        let mut left_ms = nudge_duration_ms(axis_arcsec, rate);
        while left_ms > 0 {
            // A stop or a pause ends the pulses; the attempt loop sees it
            // before the next frame.
            if ctx.check_canceled().is_some() || pause_requested(pause) {
                return true;
            }
            let pulse = left_ms.min(NUDGE_MAX_PULSE_MS);
            if let Err(error) = ops.mount_pulse_guide(mount_id, direction, pulse).await {
                tracing::warn!("Centering: guide pulse refused ({error})");
                return pulsed;
            }
            pulsed = true;
            left_ms -= pulse;
        }
    }
    true
}

fn pause_requested(pause: CenterPause<'_>) -> bool {
    match pause {
        CenterPause::Stop(paused) => paused.load(std::sync::atomic::Ordering::Relaxed),
        CenterPause::Hold(gate) => gate.is_paused(),
        CenterPause::Ignored => false,
    }
}

/// How long to pulse to remove [`NUDGE_SHARE`] of `axis_arcsec`.
fn nudge_duration_ms(axis_arcsec: f64, rate_arcsec_per_sec: f64) -> u32 {
    let secs = axis_arcsec * NUDGE_SHARE / rate_arcsec_per_sec;
    // Bounded by NUDGE_MAX_ARCSEC / cos(Dec) worth of pulses: well inside u32.
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let ms = (secs * 1000.0).round().max(0.0) as u32;
    ms
}

/// Apply the run's pause before a frame or a correction: hold until it
/// resumes, or end the loop. `Err` is where the loop stops.
async fn honor_pause(ctx: &InstructionContext, pause: CenterPause<'_>) -> Result<(), CenterStop> {
    match pause {
        CenterPause::Ignored => Ok(()),
        CenterPause::Hold(gate) => {
            if gate.wait_while_paused(&ctx.cancellation_token).await {
                Ok(())
            } else {
                Err(CenterStop::Attempt)
            }
        }
        CenterPause::Stop(paused) => {
            if paused.load(Ordering::Relaxed) {
                tracing::info!("Centering stopped: the run was paused");
                Err(CenterStop::Paused)
            } else {
                Ok(())
            }
        }
    }
}

/// The least a Center waits after a correction slew before its next frame.
const CENTER_SETTLE_MIN: Duration = Duration::from_secs(2);

/// Wait for the mount to come to rest before a frame, at least `min`: a mount
/// can report a slew done while it still swings in, and a frame taken then
/// trails. Bounded; on the bound the frame is taken anyway and the solve
/// judges. `Err` is a stopped run.
async fn settle_before_frame(
    mount_id: &str,
    ctx: &InstructionContext,
    min: Duration,
) -> Result<(), ()> {
    let max = crate::tracking_check::settle_bound(min);
    let canceled = || ctx.cancellation_token.load(Ordering::Relaxed);
    match crate::tracking_check::wait_until_mount_settled(
        &ctx.run.device_ops,
        mount_id,
        min,
        max,
        &canceled,
    )
    .await
    {
        crate::tracking_check::SettleOutcome::Settled { after_secs } => {
            tracing::info!("Centering: mount settled after {:.0}s", after_secs);
            Ok(())
        }
        crate::tracking_check::SettleOutcome::TimedOut { reason } => {
            tracing::warn!(
                "Centering: mount did not settle within {:.0}s ({}); taking the frame anyway",
                max.as_secs_f64(),
                reason
            );
            Ok(())
        }
        crate::tracking_check::SettleOutcome::Canceled => Err(()),
    }
}

/// Where to send the mount (RA hours, Dec degrees) so it lands on `target`,
/// given that commanding `commanded` put it at `solved`.
pub(crate) fn offset_by_pointing_error(
    commanded: (f64, f64),
    target: (f64, f64),
    solved: (f64, f64),
) -> (f64, f64) {
    let ra = commanded.0 - crate::meridian::wrap_hours(solved.0 - target.0);
    let dec = commanded.1 - (solved.1 - target.1);
    (ra.rem_euclid(24.0), dec.clamp(-90.0, 90.0))
}

/// Apply the active target's framing rotation during centering.
///
/// Returns `Ok(())` (leaving the rotator untouched — both are clean, expected
/// skips, NOT errors) when:
/// * the target specifies no rotation (`ctx.target_rotation` is `None`), or
/// * no rotator device is configured (`ctx.rotator_id` is `None`).
///
/// When BOTH a target rotation and a rotator are present, the rotator is moved
/// to the target mechanical angle and the achieved angle is verified within
/// `ROTATOR_TOLERANCE_DEG`. Any move/read error or arrival timeout fails closed
/// via the returned `Err(InstructionResult)` so the caller aborts centering
/// rather than imaging at the wrong angle.
pub(crate) async fn apply_center_rotation(
    ctx: &InstructionContext,
    attempt: u32,
    progress_callback: CenterProgressSink<'_>,
) -> Result<(), InstructionResult> {
    let Some(target_rotation) = ctx.target_rotation else {
        // No framing rotation requested for this target — leave the rotator
        // wherever it is.
        return Ok(());
    };
    if !target_rotation.is_finite() {
        return Err(InstructionResult::failure(format!(
            "Target framing rotation is not a finite angle ({})",
            target_rotation
        )));
    }
    let Some(rotator_id) = ctx.run.rig.rotator_id.as_deref() else {
        // Target wants a specific angle but no rotator is configured. This is a
        // clean skip: the rig physically cannot rotate, so centering succeeds
        // on position alone (matches the behavior of a non-rotator rig).
        tracing::info!(
            "Center: target requests rotation {:.1}° but no rotator is configured; \
             skipping rotation",
            target_rotation
        );
        return Ok(());
    };

    tracing::info!(
        "Center: applying target framing rotation {:.1}° on attempt {}",
        target_rotation,
        attempt
    );
    let rotating = CenterProgress::Rotating {
        target_degrees: target_rotation,
    };
    if let Some(cb) = progress_callback {
        cb(96.0, &rotating);
    }

    let achieved = rotator_move_to_verified(ctx, rotator_id, target_rotation, |pct, _| {
        if let Some(cb) = progress_callback {
            // Map the rotator's 0-100 progress into the 96-99 tail of the
            // centering bar so the final "Centered" cb keeps 100.
            cb(96.0 + (pct / 100.0) * 3.0, &rotating);
        }
    })
    .await?;

    tracing::info!(
        "Center: rotator verified at {:.1}° (target {:.1}°)",
        achieved,
        target_rotation
    );
    Ok(())
}
