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

/// Wait for an asynchronous correction slew to first report motion and then
/// report idle. The startup phase is essential for ASCOM/Alpaca/INDI drivers
/// that acknowledge the command before their `Slewing` property changes.
pub(crate) async fn wait_for_centering_correction_slew(
    mount_id: &str,
    ctx: &InstructionContext,
) -> Result<(), InstructionResult> {
    centering_slew_wait(mount_id, ctx, CENTER_CORRECTION_SLEW).await
}

/// Wait for the mount to report it is no longer slewing, aborting the slew
/// when centering is cancelled or the slew overruns its completion timeout.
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
    match wait_for_slew(&ctx.run.device_ops, mount_id, bounds, &|| {
        ctx.check_cancelled()
    })
    .await
    {
        SlewWait::Done => Ok(()),
        SlewWait::Stopped {
            reason,
            phase,
            abort,
        } => {
            if let Err(error) = abort {
                match phase {
                    SlewPhase::Starting => tracing::warn!(
                        "Centering: abort-slew failed while cancelling before the correction \
                         slew started ({}); the mount may still be moving",
                        error
                    ),
                    SlewPhase::Moving => tracing::warn!(
                        "Centering: abort-slew failed while cancelling the in-progress \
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
    // Capture, solve, sync and correction slews are one move of the mount.
    let motion = MountMotion::begin(ctx, "center").await;
    let result = center(config, ctx, progress_callback).await;
    motion.end().await;
    result
}

async fn center(
    config: &CenterConfig,
    ctx: &InstructionContext,
    progress_callback: CenterProgressSink<'_>,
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

    let target_ra_deg = target_ra_hours * 15.0;
    // Where the mount was last sent. Without sync each correction offsets
    // this by the measured error; re-deriving it from the target would throw
    // the earlier corrections away.
    let mut commanded = (target_ra_hours, target_dec);

    tracing::info!(
        "Centering on RA: {:.4}°, Dec: {:.4}° (accuracy: {:.1}\")",
        target_ra_deg,
        target_dec,
        accuracy_arcsec
    );

    if let Some(cb) = progress_callback {
        cb(0.0, &CenterProgress::Starting { accuracy_arcsec });
    }

    for attempt in 1..=policy.max_attempts {
        if let Some(result) = ctx.check_cancelled() {
            return result;
        }

        // Why: attempt is a u32 loop counter bounded by max_attempts (also u32);
        // both lossless to f64.
        let attempt_progress = (f64::from(attempt - 1) / f64::from(policy.max_attempts)) * 100.0;
        tracing::info!("Center attempt {}/{}", attempt, policy.max_attempts);

        if let Some(cb) = progress_callback {
            cb(attempt_progress, &CenterProgress::Capturing { attempt });
        }

        // A transient camera fault retries the capture under the run's camera
        // retry budget; it is not a centering attempt, which is about the
        // solve and the pointing.
        //
        // Full resolution + 1x1 binning gives the plate solver the highest
        // possible star count; binning would reduce SNR enough to fail on
        // sparse fields.
        let image_data = match take_frame(
            ctx,
            CaptureSite::CenterFrame,
            crate::device_ops::ExposureRequest::new(&camera_id, config.exposure_duration),
            &format!("on the centering frame (attempt {})", attempt),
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
            Err(FrameEnd::Stopped { abort, .. }) => {
                if let Err(error) = abort {
                    tracing::warn!(
                        "Center: abort-exposure failed on cancel ({}); the camera may still be \
                         integrating and the next instruction can find it busy",
                        error
                    );
                }
                return InstructionResult::cancelled("Center cancelled");
            }
            Err(FrameEnd::Cancelled) => return InstructionResult::cancelled("Center cancelled"),
            Err(FrameEnd::Failed(failure)) => {
                return InstructionResult::failure(format!("Failed to capture image: {failure}"))
                    .caused_by(&failure.error)
            }
        };

        // A solve that runs out of time counts as a failed one, so the
        // attempt loop's retry applies.
        let solve_result = tokio::select! {
            result = tokio::time::timeout(
                CENTER_SOLVE_TIMEOUT,
                ctx.run.device_ops.plate_solve(
                    &image_data,
                    Some(target_ra_deg),
                    Some(target_dec),
                    None,
                ),
            ) => {
                match result {
                    Ok(Ok(result)) if result.success => result,
                    Ok(Ok(_)) => {
                        tracing::warn!("Plate solve failed on attempt {}", attempt);
                        continue;
                    }
                    Ok(Err(e @ crate::device_ops::DeviceError::NO_PLATE_SOLVER)) => {
                        return InstructionResult::failure(e.to_string()).caused_by(&e);
                    }
                    Ok(Err(e)) => {
                        tracing::warn!("Plate solve error on attempt {}: {}", attempt, e);
                        continue;
                    }
                    Err(_) => {
                        tracing::warn!(
                            "Plate solve timed out after {}s on attempt {}",
                            CENTER_SOLVE_TIMEOUT.as_secs(),
                            attempt
                        );
                        continue;
                    }
                }
            }
            _ = wait_for_cancellation(ctx.cancellation_token.clone()) => {
                tracing::info!("Center cancelled during plate solve");
                return InstructionResult::cancelled("Center cancelled");
            }
        };

        let separation_arcsec = pointing_error(
            (target_ra_hours, target_dec),
            (solve_result.ra_degrees, solve_result.dec_degrees),
        )
        .total_arcsec;
        tracing::info!("Current separation: {:.1}\" from target", separation_arcsec);

        // Feeding the solve back into trigger state is what enables the
        // DriftLimit trigger to detect cumulative drift across exposures
        // without re-solving on every frame -- but only the solve centering
        // ends on. An attempt that is about to be corrected is not drift: the
        // first solve of a target is routinely degrees away, and publishing it
        // fired DriftLimit's own recenter in the middle of this one, which then
        // exposed over this loop's next frame and failed the node with "No
        // exposure is available to download" (found by the simulator soak).
        if policy.is_centered(separation_arcsec) {
            if let Some(trigger_state_lock) = &ctx.run.trigger_state {
                let mut trigger_state = trigger_state_lock.write().await;
                trigger_state.update_plate_solve(
                    solve_result.ra_degrees,
                    solve_result.dec_degrees,
                    solve_result.pixel_scale,
                );
                tracing::debug!(
                    "Updated trigger state with plate solve: RA={:.4}°, Dec={:.4}°, scale={:.2}\"/px",
                    solve_result.ra_degrees,
                    solve_result.dec_degrees,
                    solve_result.pixel_scale
                );
            }
        }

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

        if policy.is_centered(separation_arcsec) {
            if let Some(cb) = progress_callback {
                cb(95.0, &CenterProgress::Centered { separation_arcsec });
            }

            // Apply the target's framing rotation as part of centering. On a
            // rig with a rotator, imaging at the wrong camera angle breaks
            // mosaics / framing, so the rotator must be moved to the target
            // mechanical angle and VERIFIED before we declare the target
            // centered. If the target specifies no rotation, or no rotator is
            // configured, this is a clean skip (not an error).
            if let Err(rotate_err) = apply_center_rotation(ctx, attempt, progress_callback).await {
                return rotate_err;
            }

            if let Some(cb) = progress_callback {
                cb(100.0, &CenterProgress::Centered { separation_arcsec });
            }
            return InstructionResult::success_with_message(format!(
                "Centered within {:.1}\" after {} attempt{}",
                separation_arcsec,
                attempt,
                if attempt == 1 { "" } else { "s" }
            ));
        }

        // The center stopped the guider when it began; a guider started since
        // (from the guider controls, say) is stopped again before each
        // correction, because one left guiding pulls the mount back toward
        // its lock point after it.
        crate::guiding_stop::stop_guider_for_move(
            &ctx.run.device_ops,
            "centering correction",
            crate::GuidingStopReason::MountMove,
        )
        .await;
        // Synced, the mount is told where it really points, so the slew to
        // the target moves by the true pointing error.
        commanded = match correct_pointing(
            &ctx.run.device_ops,
            &mount_id,
            policy.sync_mount,
            commanded,
            (target_ra_hours, target_dec),
            (solve_result.ra_degrees / 15.0, solve_result.dec_degrees),
        )
        .await
        {
            Ok(commanded) => commanded,
            Err(e) => {
                return InstructionResult::failure(format!(
                    "Mount sync failed during centering on attempt {}: {}",
                    attempt, e
                ))
                .caused_by(&e)
            }
        };

        tracing::info!("Slewing to correct position...");
        if let Some(cb) = progress_callback {
            cb(
                attempt_progress + 75.0 / f64::from(policy.max_attempts),
                &CenterProgress::Correcting { attempt },
            );
        }

        tokio::select! {
            result = ctx.run.device_ops.mount_slew_to_coordinates(&mount_id, commanded.0, commanded.1) => {
                if let Err(e) = result {
                    return InstructionResult::failure(format!(
                        "Correction slew command failed during centering on attempt {}: {}",
                        attempt, e
                    )).caused_by(&e);
                }
            }
            _ = wait_for_cancellation(ctx.cancellation_token.clone()) => {
                tracing::info!("Center cancelled during correction slew, aborting...");
                if let Err(error) = ctx.run.device_ops.mount_abort_slew(&mount_id).await {
                    tracing::warn!(
                        "Center: abort-slew failed while cancelling the correction slew ({}); \
                         the mount may still be moving",
                        error
                    );
                }
                return InstructionResult::cancelled("Center cancelled");
            }
        }

        // Wait for the correction slew to ACTUALLY FINISH before settling and
        // re-imaging. The slew command above returns as soon as it is issued
        // (ASCOM/Alpaca async slews, INDI set-coords) — it does NOT block until
        // the mount stops. Without this poll the next plate-solve exposure
        // fires ~2 s later while the mount is still moving (real offsets take
        // 10-60+ s), so the frame is motion-blurred / off-target, the solve
        // mis-corrects or fails, and the loop burns all attempts without
        // converging. Mirrors the meridian-flip slew-completion poll.
        if let Err(result) = wait_for_centering_correction_slew(&mount_id, ctx).await {
            return result;
        }

        if let Err(result) = settle_before_next_frame(&mount_id, ctx).await {
            return result;
        }
    }

    InstructionResult::failure_because(
        format!(
            "Failed to center within {:.1}\" after {} attempts ({CENTERING_TOLERANCE_SETTING})",
            accuracy_arcsec, policy.max_attempts
        ),
        Setback::CenterNotConverged,
    )
}

/// The least a Center waits after a correction slew before its next frame.
const CENTER_SETTLE_MIN: Duration = Duration::from_secs(2);

/// Wait for the mount to come to rest after a correction slew: a mount can
/// report the slew done while it still swings in, and a frame taken then
/// trails. Bounded; on the bound the frame is taken anyway and the solve
/// judges.
async fn settle_before_next_frame(
    mount_id: &str,
    ctx: &InstructionContext,
) -> Result<(), InstructionResult> {
    let max = crate::tracking_check::settle_bound(CENTER_SETTLE_MIN);
    let cancelled = || ctx.cancellation_token.load(Ordering::Relaxed);
    match crate::tracking_check::wait_until_mount_settled(
        &ctx.run.device_ops,
        mount_id,
        CENTER_SETTLE_MIN,
        max,
        &cancelled,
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
        crate::tracking_check::SettleOutcome::Cancelled => {
            Err(InstructionResult::cancelled("Center cancelled"))
        }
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
        // on position alone (matches the behaviour of a non-rotator rig).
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
