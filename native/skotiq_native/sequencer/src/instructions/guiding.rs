//! Starting, verifying and stopping guiding, and the guider's part in the
//! run's own mount moves.

use super::*;

pub(crate) struct GuiderStartupCleanupGuard {
    device_ops: SharedDeviceOps,
    armed: bool,
}

impl GuiderStartupCleanupGuard {
    fn new(device_ops: SharedDeviceOps) -> Self {
        Self {
            device_ops,
            armed: true,
        }
    }

    fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for GuiderStartupCleanupGuard {
    fn drop(&mut self) {
        if !self.armed {
            return;
        }

        let device_ops = self.device_ops.clone();
        match tokio::runtime::Handle::try_current() {
            Ok(handle) => {
                let _cleanup_task = handle.spawn(async move {
                    if let Err(error) = device_ops.guider_stop().await {
                        tracing::error!("Failed to stop guider during startup cleanup: {}", error);
                    }
                });
            }
            Err(error) => tracing::error!(
                "Could not schedule guider cleanup after dropped startup: {}",
                error
            ),
        }
    }
}

/// Why guiding did not start.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum GuidingStartError {
    /// The guider found no guide star in a fresh frame.
    NoStar(crate::device_ops::DeviceError),
    /// The guider would not start guiding.
    Start(crate::device_ops::DeviceError),
}

impl GuidingStartError {
    pub(crate) fn message(&self) -> String {
        match self {
            Self::NoStar(error) | Self::Start(error) => error.to_string(),
        }
    }
}

/// Start guiding on a star the guider has just picked from a fresh frame.
///
/// Every place the run (re)starts guiding goes through here, because the field
/// may have changed since the guider last selected a star: after a slew, a
/// center, a target change, a flip or an autofocus run. Started without it,
/// PHD2 kept the previous field's lock position and guided on nothing.
pub(crate) async fn start_guiding_on_fresh_star(
    device_ops: &SharedDeviceOps,
    settle_pixels: f64,
    settle_time: f64,
    settle_timeout: f64,
) -> Result<crate::GuiderStart, GuidingStartError> {
    start_guiding_on_fresh_star_above(device_ops, None, settle_pixels, settle_time, settle_timeout)
        .await
}

/// [`start_guiding_on_fresh_star`], refusing a star that measures below
/// `floor`.
pub(crate) async fn start_guiding_on_fresh_star_above(
    device_ops: &SharedDeviceOps,
    floor: Option<crate::GuideStarFloor>,
    settle_pixels: f64,
    settle_time: f64,
    settle_timeout: f64,
) -> Result<crate::GuiderStart, GuidingStartError> {
    match floor {
        Some(floor) => device_ops.guider_select_fresh_star_above(floor).await,
        None => device_ops.guider_select_fresh_star().await,
    }
    .map_err(|error| {
        // A rig with no guider has no frame to look for a star in.
        if error == crate::device_ops::DeviceError::NO_GUIDER {
            GuidingStartError::Start(error)
        } else {
            GuidingStartError::NoStar(error)
        }
    })?;
    device_ops
        .guider_start(settle_pixels, settle_time, settle_timeout)
        .await
        .map_err(GuidingStartError::Start)
}

/// Whether a guider start or dither failed only because the guider did not
/// settle in time, as opposed to finding no star or not starting at all.
pub(crate) fn is_settle_timeout(error: &DeviceError) -> bool {
    matches!(error, DeviceError::Timeout(_))
}

/// How a restart of guiding on a fresh star ended when it did not fail.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum GuidingStarted {
    Settled,
    /// The settle ran out while the guider kept guiding on the star: guiding
    /// goes on, and the note says so.
    HeldWithoutSettling {
        note: String,
    },
}

/// Restart guiding on a fresh star at `settle`, judging the guider's answer:
/// a guider that held its star without settling inside the bar carries on,
/// with a note for the operator.
pub(crate) async fn restart_guiding(
    device_ops: &SharedDeviceOps,
    floor: Option<crate::GuideStarFloor>,
    settle: crate::GuiderSettle,
) -> Result<GuidingStarted, GuidingStartError> {
    let started = start_guiding_on_fresh_star_above(
        device_ops,
        floor,
        settle.pixels,
        settle.time_secs,
        settle.timeout_secs,
    )
    .await?;
    Ok(match started {
        crate::GuiderStart::Settled => GuidingStarted::Settled,
        crate::GuiderStart::HeldWithoutSettling { rms_pixels } => {
            let held = match rms_pixels {
                Some(rms) => format!("the guider holds the star at RMS {rms:.2} px"),
                None => "the guider holds the star".to_string(),
            };
            let note = format!(
                "Guiding did not settle to {:.1} px within {:.0} s, but {held}, so guiding \
                 carries on.",
                settle.pixels, settle.timeout_secs
            );
            tracing::warn!("[GUIDING] {note}");
            GuidingStarted::HeldWithoutSettling { note }
        }
    })
}

/// Report a missed settle against a currently usable guide lock. An instant
/// RMS sample after a failed settle is not a baseline for recommending settings.
pub(crate) async fn settle_bar_warning(
    trigger_state: Option<&Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>>,
    settle: crate::GuiderSettle,
    status: &GuidingStatus,
) -> Option<String> {
    let rms = status.rms_total;
    if !status.is_guiding
        || !rms.is_finite()
        || rms <= 0.0
        || rms <= settle.pixels
        || rms > crate::executor::REACQUIRE_SETTLE_PIXELS
    {
        return None;
    }
    if let Some(state) = trigger_state {
        let mut state = state.write().await;
        if std::mem::replace(&mut state.latches.settle_bar_warning_given, true) {
            return None;
        }
    }
    Some(format!(
        "Guiding did not settle below {:.1} px within {:.0} s. The guider currently \
         reports {:.2} px RMS while holding the star. Check tracking, the guide star \
         and sky conditions before adjusting the settle threshold.",
        settle.pixels, settle.timeout_secs, rms
    ))
}

/// Run a guider start, ending it when the run is canceled.
async fn cancelable<T>(
    ctx: &InstructionContext,
    start: impl std::future::Future<Output = T>,
) -> Option<T> {
    tokio::pin!(start);
    loop {
        tokio::select! {
            result = &mut start => return Some(result),
            _ = sleep(Duration::from_millis(250)) => {
                if ctx.check_canceled().is_some() {
                    return None;
                }
            }
        }
    }
}

/// Take the star the run's guiding has settled on as the measure for stars
/// selected later on this field, and drop a recovery's record now that
/// guiding is back.
async fn record_settled_guiding(ctx: &InstructionContext, replace_reference: bool) {
    let Some(trigger_state) = &ctx.run.trigger_state else {
        return;
    };
    let star = ctx
        .run
        .device_ops
        .guider_star_quality()
        .await
        .ok()
        .flatten();
    let mut state = trigger_state.write().await;
    state.latches.guide_recovery = None;
    if replace_reference || state.target.guide_star_reference.is_none() {
        if let Some(star) = star {
            state.target.guide_star_reference = Some(star);
        }
    }
}

/// When a guider that took a start counts as guiding.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct GuidingLockRule {
    /// Also wait for a measured guide step: an RMS of exactly zero is an
    /// empty statistics window, which PHD2 empties when guiding starts.
    pub needs_measured_step: bool,
    pub timeout: Duration,
    pub poll: Duration,
}

/// Start Guiding counts guiding as locked at the first measured guide step,
/// polled every 2 s up to the step's settle timeout.
pub(crate) const START_GUIDING_LOCK: GuidingLockRule = GuidingLockRule {
    needs_measured_step: true,
    timeout: Duration::ZERO,
    poll: Duration::from_secs(2),
};

impl GuidingLockRule {
    pub(crate) fn with_timeout(self, timeout: Duration) -> Self {
        Self { timeout, ..self }
    }
}

/// How a lock check ended.
#[derive(Debug)]
pub(crate) enum GuidingLock<S> {
    Locked(crate::device_ops::GuidingStatus),
    /// The timeout passed without the guider guiding.
    NotLocked,
    Stopped(S),
}

/// Poll the guider until it guides by `rule`, `stop` is answered, or the
/// timeout passes. `guider_start` can return before the guider has locked on
/// a star (PHD2 accepts the start while it re-acquires or calibrates).
pub(crate) async fn verify_guiding_locked<S>(
    device_ops: &SharedDeviceOps,
    rule: GuidingLockRule,
    stop: &(dyn Fn() -> Option<S> + Send + Sync),
) -> GuidingLock<S> {
    let deadline = tokio::time::Instant::now() + rule.timeout;
    while tokio::time::Instant::now() < deadline {
        if let Some(reason) = stop() {
            return GuidingLock::Stopped(reason);
        }
        match device_ops.guider_get_status().await {
            Ok(status)
                if status.is_guiding && (!rule.needs_measured_step || status.rms_total > 0.0) =>
            {
                return GuidingLock::Locked(status);
            }
            Ok(status) => tracing::debug!(
                "Guiding not yet locked (is_guiding={}, rms_total={:.2}), waiting...",
                status.is_guiding,
                status.rms_total
            ),
            Err(e) => tracing::warn!("Guider status poll failed: {}", e),
        }
        sleep(rule.poll).await;
    }
    GuidingLock::NotLocked
}

/// The post-settle RMS check: `samples` readings `interval` apart, after a
/// guider started guiding. A guider can guide and still track badly (a lock
/// on a hot pixel, drift or over-correction that shows only after the
/// settle).
pub(crate) const POST_SETTLE_RMS_SAMPLES: u32 = 3;
pub(crate) const POST_SETTLE_RMS_INTERVAL: Duration = Duration::from_secs(2);

/// The peak RMS over the readings that answered.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct RmsPeak {
    pub peak_pixels: f64,
    pub samples: u32,
}

/// Sample the guiding RMS [`POST_SETTLE_RMS_SAMPLES`] times; `Err` with the
/// stop's answer when `stop` is answered first.
pub(crate) async fn sample_post_settle_rms<S>(
    device_ops: &SharedDeviceOps,
    stop: &(dyn Fn() -> Option<S> + Send + Sync),
) -> Result<RmsPeak, S> {
    let mut peak = RmsPeak {
        peak_pixels: 0.0,
        samples: 0,
    };
    for _ in 0..POST_SETTLE_RMS_SAMPLES {
        if let Some(reason) = stop() {
            return Err(reason);
        }
        sleep(POST_SETTLE_RMS_INTERVAL).await;
        match device_ops.guider_get_status().await {
            Ok(status) => {
                peak.peak_pixels = peak.peak_pixels.max(status.rms_total);
                peak.samples += 1;
            }
            Err(e) => tracing::warn!("Guiding RMS sample failed: {}", e),
        }
    }
    Ok(peak)
}

/// How restarting guiding after one of the run's own moves went, before the
/// caller judges the RMS against its own ceiling.
#[derive(Debug)]
pub(crate) enum MoveGuidingRestart {
    /// The rig has no guider: there is nothing to restart.
    NoGuider,
    /// The guider found no star or would not start.
    NotStarted(String),
    /// The guider started but gave no measured guide step within the settle
    /// timeout, in seconds.
    NotLocked { timeout_secs: f64 },
    /// `stop` answered while the restart was checked.
    Stopped,
    /// Guiding is locked. `notes` are for the operator (a start held without
    /// settling, a settle bar set below what the guider holds); `peak` is the
    /// RMS over the post-settle window.
    Locked { notes: Vec<String>, peak: RmsPeak },
}

/// Restart guiding on a fresh star after a move the run made (a flip, a
/// recenter), and check that it locks and what RMS it then holds. The flip
/// and a trigger recenter both restart guiding through here.
pub(crate) async fn restart_guiding_after_move(
    device_ops: &SharedDeviceOps,
    trigger_state: Option<&Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>>,
    floor: Option<crate::GuideStarFloor>,
    settle: crate::GuiderSettle,
    stop: &(dyn Fn() -> bool + Send + Sync),
) -> MoveGuidingRestart {
    let mut notes = Vec::new();
    match restart_guiding(device_ops, floor, settle).await {
        Ok(GuidingStarted::Settled) => {}
        Ok(GuidingStarted::HeldWithoutSettling { note }) => {
            notes.push(note);
            if let Ok(status) = device_ops.guider_get_status().await {
                if let Some(warning) = settle_bar_warning(trigger_state, settle, &status).await {
                    notes.push(warning);
                }
            }
        }
        Err(GuidingStartError::Start(crate::device_ops::DeviceError::NO_GUIDER)) => {
            return MoveGuidingRestart::NoGuider;
        }
        Err(error) => return MoveGuidingRestart::NotStarted(error.message()),
    }
    let stopped = || stop().then_some(());
    match verify_guiding_locked(
        device_ops,
        crate::meridian_flip_executor::POST_FLIP_GUIDING_LOCK
            .with_timeout(Duration::from_secs_f64(settle.timeout_secs)),
        &stopped,
    )
    .await
    {
        GuidingLock::Locked(status) => {
            tracing::info!("[GUIDING] Guiding locked again: {}", status.rms_summary());
        }
        GuidingLock::NotLocked => {
            return MoveGuidingRestart::NotLocked {
                timeout_secs: settle.timeout_secs,
            }
        }
        GuidingLock::Stopped(()) => return MoveGuidingRestart::Stopped,
    }
    match sample_post_settle_rms(device_ops, &stopped).await {
        Ok(peak) => MoveGuidingRestart::Locked { notes, peak },
        Err(()) => MoveGuidingRestart::Stopped,
    }
}

/// How guiding came back after one of the run's own recenters.
#[derive(Debug)]
pub(crate) enum GuidingAfterRecenter {
    /// Locked and armed; any notes and an RMS over `max_rms_pixels` were told.
    Locked,
    /// No guider, or the run stopped while it restarted.
    NotRestarted,
    /// It did not come back: the guider is stopped and the run images
    /// unguided until the unguided retry. `problem` says so for the operator,
    /// who has not been told yet.
    Unguided { problem: String },
}

/// Whether the run's guiding should come back after a move: the run has it
/// on, a move already left it to restart, or the guider is guiding (the
/// operator may have started it by hand).
pub(crate) async fn guiding_wanted(ctx: &super::InstructionContext) -> bool {
    if let Some(state) = &ctx.run.trigger_state {
        let state = state.read().await;
        if state.guiding.is_enabled() || state.guiding.resume_pending() {
            return true;
        }
    }
    matches!(
        ctx.run.device_ops.guider_get_status().await,
        Ok(status) if status.is_guiding
    )
}

/// Start guiding again on a fresh star after one of the run's recenters
/// (`after`, in words: "the recenter", "the recenter after the weather
/// hold"), check that it locks and what RMS it holds, and arm the run's
/// guiding. A guider that does not come back is stopped and the run marked
/// unguided; the caller tells the operator.
pub(crate) async fn restart_guiding_after_recenter(
    ctx: &super::InstructionContext,
    after: &str,
    max_rms_pixels: f64,
) -> GuidingAfterRecenter {
    let trigger_state = ctx.run.trigger_state.as_ref();
    let (reference, settle) = match trigger_state {
        Some(state) => {
            let state = state.read().await;
            (state.target.guide_star_reference, state.restart_settle())
        }
        None => (None, crate::GuiderSettle::DITHER),
    };
    tracing::info!("[GUIDING] Restarting guiding on a fresh star after {after}");
    let stop = || ctx.check_canceled().is_some();
    let problem = match restart_guiding_after_move(
        &ctx.run.device_ops,
        trigger_state,
        crate::GuideStarFloor::relative_to(reference),
        settle,
        &stop,
    )
    .await
    {
        MoveGuidingRestart::NoGuider | MoveGuidingRestart::Stopped => {
            return GuidingAfterRecenter::NotRestarted
        }
        MoveGuidingRestart::NotStarted(problem) => problem,
        MoveGuidingRestart::NotLocked { timeout_secs } => {
            format!("Guiding did not lock on a star within {timeout_secs:.0} s")
        }
        MoveGuidingRestart::Locked { notes, peak } => {
            guiding_back(trigger_state).await;
            for message in notes {
                tracing::warn!("[GUIDING] {message}");
                if let Some(tx) = &ctx.run.event_tx {
                    let _ = tx.send(crate::executor::ExecutorEvent::Warning { message });
                }
            }
            if peak.samples > 0 && peak.peak_pixels > max_rms_pixels {
                ctx.notify_quality_problem_continuing(
                    "Resume guiding",
                    &format!(
                        "Guiding RMS after {after} is {:.2} px (limit {max_rms_pixels:.2} px). \
                         Imaging continues.",
                        peak.peak_pixels
                    ),
                );
            } else {
                tracing::info!(
                    "[GUIDING] Guiding restarted after {after}: peak RMS {:.2} px",
                    peak.peak_pixels
                );
            }
            return GuidingAfterRecenter::Locked;
        }
    };
    continue_unguided(&ctx.run.device_ops, trigger_state).await;
    GuidingAfterRecenter::Unguided {
        problem: format!(
            "{problem} after {after}. Imaging continues unguided; guiding is tried again every \
             {} min.",
            UNGUIDED_RETRY_INTERVAL.as_secs() / 60
        ),
    }
}

/// Guiding the run restarted after its own move (a recenter, an autofocus)
/// is back: armed, nothing pending, and the run no longer unguided.
pub(crate) async fn guiding_back(
    trigger_state: Option<&Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>>,
) {
    if let Some(state) = trigger_state {
        let mut state = state.write().await;
        state.guiding.set_resume_pending(false);
        state.guiding.set_unguided(false);
        state.set_guiding_enabled(true);
    }
}

/// Guiding the run restarted after its own move did not come back: the
/// guider is stopped, because one left chasing no star drags the mount while
/// the run images (PHD2 answers Guiding while it does), and the run images
/// unguided, disarmed, until the unguided retry. The caller tells the
/// operator.
pub(crate) async fn continue_unguided(
    device_ops: &SharedDeviceOps,
    trigger_state: Option<&Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>>,
) {
    if let Err(error) = device_ops.guider_stop().await {
        tracing::warn!("[GUIDING] The guider did not stop after a failed restart: {error}");
    }
    if let Some(state) = trigger_state {
        let mut state = state.write().await;
        state.guiding.set_resume_pending(false);
        state.guiding.give_up_guiding();
    }
}

/// A mount move the run is making: a slew, a center, a sync or a flip.
///
/// A guider cannot guide through a move. Left guiding, PHD2 chases the star
/// out of its frame and reports it lost, which would pause the run and stop
/// tracking under a running slew. So,
/// as N.I.N.A. does, the outermost move stops a guider that is guiding first.
/// Guiding this run had started is picked up again on a fresh star before the
/// next light frame ([`resume_guiding_after_motion`]), not straight after the
/// move: a Slew is usually followed by a Center and a StartGuiding, and each
/// of those would otherwise restart and settle it again. Guiding the run never
/// started (the previous run's, or the operator's) is stopped and left
/// stopped. While any move is in progress the guiding triggers stand down.
///
/// Call [`MountMotion::end`] when the move is over. A move dropped without it
/// (a canceled future) still ends, from a spawned task.
pub(crate) struct MountMotion {
    trigger_state: Option<Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>>,
}

impl MountMotion {
    pub(crate) async fn begin(ctx: &InstructionContext, what: &str) -> Self {
        Self::begin_for(ctx, what, crate::GuidingStopReason::MountMove).await
    }

    /// [`Self::begin`] naming why the guider is stopped, for a move that is
    /// more than a slew.
    pub(crate) async fn begin_for(
        ctx: &InstructionContext,
        what: &str,
        reason: crate::GuidingStopReason,
    ) -> Self {
        Self::begin_with(
            &ctx.run.device_ops,
            ctx.run.trigger_state.clone(),
            what,
            reason,
        )
        .await
    }

    /// [`Self::begin`] for a caller with no instruction context (the
    /// meridian flip).
    ///
    /// A guider is stopped whether or not the run keeps trigger state: a
    /// Center run outside a sequence moves the mount just the same.
    pub(crate) async fn begin_with(
        device_ops: &SharedDeviceOps,
        trigger_state: Option<Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>>,
        what: &str,
        reason: crate::GuidingStopReason,
    ) -> Self {
        let start = match &trigger_state {
            Some(state) => state.write().await.guiding.begin_motion(),
            None => crate::triggers::MotionStart {
                outermost: true,
                run_was_guiding: false,
            },
        };
        if start.outermost {
            if let Some(state) = &trigger_state {
                // A move the run makes is not guiding dragging the mount.
                if let Some(stall) = state.write().await.latches.guide_recovery.as_mut() {
                    stall.origin = None;
                }
            }
            crate::guiding_stop::stop_guider_for_move(device_ops, what, reason).await;
            if start.run_was_guiding {
                if let Some(state) = &trigger_state {
                    state.write().await.guiding.guiding_stopped_by_motion();
                }
            }
        }
        Self { trigger_state }
    }

    pub(crate) async fn end(mut self) {
        if let Some(trigger_state) = self.trigger_state.take() {
            trigger_state.write().await.guiding.end_motion();
        }
    }
}

impl Drop for MountMotion {
    fn drop(&mut self) {
        let Some(trigger_state) = self.trigger_state.take() else {
            return;
        };
        if let Ok(handle) = tokio::runtime::Handle::try_current() {
            let _end = handle.spawn(async move {
                trigger_state.write().await.guiding.end_motion();
            });
        }
    }
}

/// How long a light frame waits for guiding a move stopped to settle again.
const GUIDING_AFTER_MOTION_DEADLINE: Duration = Duration::from_secs(120);

/// How often a run imaging unguided tries to start guiding again.
pub(crate) const UNGUIDED_RETRY_INTERVAL: Duration = Duration::from_secs(600);

/// Why the run is starting guiding before a light frame.
#[derive(Debug, Clone, Copy, PartialEq)]
enum GuidingRestart {
    /// A move stopped the guiding this run had started.
    AfterMotion,
    /// The run is imaging unguided and it is time to try again.
    WhileUnguided,
}

/// Start guiding again, on a fresh star, before a light frame: when a move
/// stopped the guiding this run had started, and every
/// [`UNGUIDED_RETRY_INTERVAL`] while the run images unguided, so a night
/// whose guiding was lost does not stay unguided.
///
/// Nothing is started while the run is still moving the mount (a flip that
/// has turned the mount over is still confirming tracking and recentering),
/// nor on a mount that is not tracking: the guider would pull the mount
/// against the move, or chase a star the sky carries away. The restart stays
/// pending for a later frame.
///
/// A guider that does not come back is a notice and the run images unguided,
/// unless the operator asked quality problems to stop the run; then the frame
/// fails.
pub(crate) async fn resume_guiding_after_motion(
    ctx: &InstructionContext,
) -> Option<InstructionResult> {
    let trigger_state = ctx.run.trigger_state.as_ref()?;
    let restart = {
        let mut state = trigger_state.write().await;
        if state.guiding.in_motion() {
            return None;
        }
        if state.guiding.take_resume_pending() {
            GuidingRestart::AfterMotion
        } else if state.guiding.take_unguided_retry(UNGUIDED_RETRY_INTERVAL) {
            GuidingRestart::WhileUnguided
        } else {
            return None;
        }
    };
    if let Some(mount_id) = ctx.run.rig.mount_id.as_deref() {
        if matches!(
            ctx.run.device_ops.mount_is_tracking(mount_id).await,
            Ok(false)
        ) {
            let first_notice = {
                let mut state = trigger_state.write().await;
                if restart == GuidingRestart::AfterMotion {
                    state.guiding.set_resume_pending(true);
                }
                state.guiding.note_tracking_wait()
            };
            if first_notice {
                ctx.notify_quality_problem_continuing(
                    "Resume guiding",
                    "Guiding was not restarted because the mount is not tracking. It is \
                     restarted before a light frame once the mount tracks.",
                );
            }
            return None;
        }
    }
    let (reference, settle) = {
        let state = trigger_state.read().await;
        (state.target.guide_star_reference, state.restart_settle())
    };
    tracing::info!(
        "[GUIDING] {} guiding on a fresh star",
        match restart {
            GuidingRestart::AfterMotion => "Resuming guiding after the mount moved:",
            GuidingRestart::WhileUnguided => "The run is imaging unguided; trying again:",
        }
    );
    let started = cancelable(
        ctx,
        restart_guiding(
            &ctx.run.device_ops,
            crate::GuideStarFloor::relative_to(reference),
            settle,
        ),
    )
    .await;
    let problem = match started {
        None => {
            if let Err(error) = ctx.run.device_ops.guider_stop().await {
                tracing::warn!("[GUIDING] The guider did not stop after a canceled start: {error}");
            }
            return ctx.check_canceled();
        }
        Some(Err(error)) => error.message().to_string(),
        Some(Ok(started)) => {
            let settled_on_start = matches!(started, GuidingStarted::Settled);
            if let GuidingStarted::HeldWithoutSettling { note } = started {
                if let Some(event_tx) = &ctx.run.event_tx {
                    if event_tx
                        .send(crate::executor::ExecutorEvent::Warning { message: note })
                        .is_err()
                    {
                        tracing::debug!("No run feed listens for the guiding restart's note");
                    }
                }
            }
            let deadline = tokio::time::Instant::now() + GUIDING_AFTER_MOTION_DEADLINE;
            loop {
                let settled = settled_on_start
                    || matches!(
                        ctx.run.device_ops.guider_get_status().await,
                        Ok(status) if crate::executor::guiding_settled_for_restart(&status, settle)
                    );
                if settled {
                    {
                        let mut state = trigger_state.write().await;
                        state.guiding.set_unguided(false);
                        state.set_guiding_enabled(true);
                    }
                    record_settled_guiding(ctx, false).await;
                    if restart == GuidingRestart::WhileUnguided {
                        ctx.notify_guiding_resumed();
                    }
                    return None;
                }
                if let Some(canceled) = ctx.check_canceled() {
                    return Some(canceled);
                }
                if tokio::time::Instant::now() >= deadline {
                    break;
                }
                sleep(Duration::from_secs(2)).await;
            }
            format!(
                "Guiding did not settle within {} s",
                GUIDING_AFTER_MOTION_DEADLINE.as_secs()
            )
        }
    };
    if restart == GuidingRestart::WhileUnguided {
        tracing::warn!(
            "[GUIDING] Guiding is still not running ({problem}); trying again in {} min",
            UNGUIDED_RETRY_INTERVAL.as_secs() / 60
        );
        return None;
    }
    if ctx.stops_on_quality_problems().await {
        return Some(InstructionResult::failure(problem));
    }
    trigger_state.write().await.guiding.set_unguided(true);
    ctx.notify_quality_problem_continuing(
        "Resume guiding",
        &format!(
            "{problem} after the mount moved. Imaging continues unguided; guiding is tried \
             again every {} min.",
            UNGUIDED_RETRY_INTERVAL.as_secs() / 60
        ),
    );
    None
}

/// Execute start guiding - starts PHD2 guiding and waits for settle
pub async fn execute_start_guiding(
    config: &StartGuidingConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    // This node starts guiding itself; the next light frame has nothing to
    // resume.
    if let Some(trigger_state) = &ctx.run.trigger_state {
        trigger_state
            .write()
            .await
            .guiding
            .set_resume_pending(false);
    }
    let result = start_guiding(config, ctx, progress_callback).await;
    match result.status {
        NodeStatus::Success => {
            // Guiding is back: the steps that need it get it again.
            if ctx.imaging_unguided().await {
                if let Some(trigger_state) = &ctx.run.trigger_state {
                    trigger_state.write().await.guiding.set_unguided(false);
                }
            }
            result
        }
        // A guider that cannot start (no star, no lock, no guider at all) is a
        // quality problem: the operator is told and the run images unguided,
        // with guiding tried again before later light frames. Only the
        // operator's "stop the run for quality problems" makes it fatal.
        NodeStatus::Failure if !ctx.stops_on_quality_problems().await => {
            if let Some(trigger_state) = &ctx.run.trigger_state {
                trigger_state.write().await.guiding.set_unguided(true);
            }
            let reason = result
                .message
                .unwrap_or_else(|| "Guiding did not start".to_string());
            let sentence = if reason.trim_end().ends_with(['.', '!', '?']) {
                reason.trim_end().to_string()
            } else {
                format!("{}.", reason.trim_end())
            };
            ctx.notify_quality_problem_continuing(
                "Start guiding",
                &format!("{sentence} Imaging continues unguided."),
            );
            InstructionResult::success_with_message(format!(
                "Guiding did not start; imaging continues unguided ({reason})"
            ))
        }
        _ => result,
    }
}

async fn start_guiding(
    config: &StartGuidingConfig,
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    tracing::info!(
        "Starting guiding with settle threshold {} px",
        config.settle_pixels
    );

    if let Some(cb) = progress_callback {
        cb(0.0, "Starting guiding".to_string());
    }

    if let Some(result) = ctx.check_canceled() {
        return result;
    }

    if let Some(cb) = progress_callback {
        cb(20.0, "Connecting to guider".to_string());
    }

    // Pre-flight status read serves two purposes: surface connection
    // problems before issuing a guider_start (which has worse error
    // diagnostics), and seed the log with the pre-state so post-start
    // RMS readings can be compared to the baseline.
    match ctx.run.device_ops.guider_get_status().await {
        Ok(status) => {
            tracing::debug!(
                "Guider status: is_guiding={}, rms_total={:.2}",
                status.is_guiding,
                status.rms_total
            );
        }
        Err(e) => {
            // Some guiders (PHD2 in calibration) cannot answer status
            // queries but still accept Start; treat the read failure as a
            // soft warning rather than abort the sequence.
            tracing::warn!("Could not get guider status: {}", e);
        }
    }

    if let Some(result) = ctx.check_canceled() {
        return result;
    }

    if let Some(cb) = progress_callback {
        cb(40.0, "Starting guide camera loop".to_string());
    }

    if let Some(cb) = progress_callback {
        cb(60.0, "Waiting for guiding to stabilize".to_string());
    }

    let start = async {
        if config.auto_select_star {
            start_guiding_on_fresh_star(
                &ctx.run.device_ops,
                config.settle_pixels,
                config.settle_time,
                config.settle_timeout,
            )
            .await
        } else {
            ctx.run
                .device_ops
                .guider_start(
                    config.settle_pixels,
                    config.settle_time,
                    config.settle_timeout,
                )
                .await
                .map_err(GuidingStartError::Start)
        }
    };
    let Some(started) = cancelable(ctx, start).await else {
        if let Err(error) = ctx.run.device_ops.guider_stop().await {
            tracing::warn!("[GUIDING] The guider did not stop after a canceled start: {error}");
        }
        return ctx
            .check_canceled()
            .unwrap_or_else(|| InstructionResult::canceled("Operation canceled"));
    };
    match started {
        Ok(_) => {
            let mut cleanup_guard = GuiderStartupCleanupGuard::new(ctx.run.device_ops.clone());
            let result = async {
                if let Some(cb) = progress_callback {
                    cb(80.0, "Verifying guiding is active".to_string());
                }

                // Why: settle_timeout is f64 seconds (UI-bounded 0..3600 typical).
                // f64 -> u64 saturates per Rust 1.45 spec; negatives clamp to 0
                // which Duration::from_secs treats as "no wait" — surfaces as an
                // immediate timeout, not a silent hang.
                let rule = START_GUIDING_LOCK
                    .with_timeout(Duration::from_secs(config.settle_timeout as u64));
                match verify_guiding_locked(&ctx.run.device_ops, rule, &|| ctx.check_canceled())
                    .await
                {
                    GuidingLock::Locked(status) => {
                        tracing::info!("Guiding confirmed active: {}", status.rms_summary());
                    }
                    GuidingLock::NotLocked => {
                        return InstructionResult::failure(format!(
                            "Guiding did not reach active state within {:.0}s timeout. \
                         The guider may have failed to calibrate or lock onto a star.",
                            config.settle_timeout
                        ));
                    }
                    GuidingLock::Stopped(result) => return result,
                }

                // Post-start calibration quality validation. A guider can
                // report `is_guiding == true` and still be hopelessly miscalibrated
                // — wrong axis directions, mirror-flipped pulses, near-singular
                // matrix.
                if config.validate_calibration {
                    if let Some(cb) = progress_callback {
                        cb(90.0, "Validating calibration quality".to_string());
                    }

                    // Step 1: axis geometry — fetch calibration data and check
                    // that the reported axis angles are reasonably perpendicular.
                    match ctx.run.device_ops.guider_get_calibration().await {
                        Ok(calib) => {
                            if let Err(reason) = validate_calibration_quality(&calib, config) {
                                // Skewed axes are a judgment about a guider that is
                                // guiding, so by default the operator is told and
                                // the run goes on (owner decision 2026-10-06). A
                                // guider that says it is not calibrated is not
                                // guiding the frames at all and keeps its failure.
                                if !calib.is_calibrated || ctx.stops_on_quality_problems().await {
                                    return InstructionResult::failure(reason);
                                }
                                ctx.notify_quality_problem_continuing("Start guiding", &reason);
                            }
                        }
                        Err(e) => {
                            // Driver doesn't expose calibration angles (some Alpaca
                            // backends): warn but don't fail — the RMS check below
                            // is the safety net.
                            tracing::warn!(
                                "Skipping calibration-axis validation: {} \
                             (driver does not report calibration data)",
                                e
                            );
                        }
                    }

                    // Step 2: post-settle RMS sanity — sample over a short window
                    // to catch calibrations whose RMS only blows up after the
                    // initial settle (drift / over-correction).
                    let (max_rms, sample_count) =
                        match sample_post_settle_rms(&ctx.run.device_ops, &|| ctx.check_canceled())
                            .await
                        {
                            Ok(peak) => (peak.peak_pixels, peak.samples),
                            Err(result) => return result,
                        };
                    let rms_samples = POST_SETTLE_RMS_SAMPLES;
                    let rms_interval = POST_SETTLE_RMS_INTERVAL;
                    if sample_count > 0 && max_rms > config.max_post_settle_rms_pixels {
                        let problem = format!(
                            "Post-settle guiding RMS too high: {:.2}px peak across {} sample{} \
                         over {}s (limit {:.2}px). Calibration looks poor — \
                         recalibrate the guider before continuing.",
                            max_rms,
                            sample_count,
                            if sample_count == 1 { "" } else { "s" },
                            rms_samples as u64 * rms_interval.as_secs(),
                            config.max_post_settle_rms_pixels
                        );
                        // The guider is guiding; how well is a judgment, so by
                        // default it notifies and the run goes on.
                        if ctx.stops_on_quality_problems().await {
                            return InstructionResult::failure(problem);
                        }
                        ctx.notify_quality_problem_continuing("Start guiding", &problem);
                    } else {
                        tracing::info!(
                            "Calibration validation passed: peak RMS {:.2}px over {}s window",
                            max_rms,
                            rms_samples as u64 * rms_interval.as_secs()
                        );
                    }
                }

                // Arm the GuideStarLost trigger now that guiding is confirmed
                // active. Without this the trigger's `guiding_enabled` gate stays
                // false and a lost star is never detected — the sequence would
                // silently take unguided subs until dawn. The executor poll also
                // latches this from live status, but setting it here closes the
                // window between StartGuiding completing and the next poll tick.
                if let Some(trigger_state_lock) = &ctx.run.trigger_state {
                    trigger_state_lock.write().await.set_guiding_enabled(true);
                }
                record_settled_guiding(ctx, true).await;

                if let Some(cb) = progress_callback {
                    cb(100.0, "Guiding active".to_string());
                }
                InstructionResult::success_with_message("Guiding started and verified active")
            }
            .await;

            if matches!(result.status, NodeStatus::Success) {
                cleanup_guard.disarm();
                result
            } else {
                match ctx.run.device_ops.guider_stop().await {
                    // Nothing is left guiding on a rig whose guider is gone.
                    Ok(()) | Err(crate::device_ops::DeviceError::NO_GUIDER) => {
                        cleanup_guard.disarm();
                        if let Some(trigger_state) = &ctx.run.trigger_state {
                            trigger_state.write().await.set_guiding_enabled(false);
                        }
                        result
                    }
                    Err(error) => {
                        let mut result = result;
                        let prior = result
                            .message
                            .take()
                            .unwrap_or_else(|| "Guiding startup did not complete".to_string());
                        result.status = NodeStatus::Failure;
                        result.message = Some(format!(
                            "{}; CRITICAL CLEANUP FAILURE: failed to stop guider: {}",
                            prior, error
                        ));
                        result
                    }
                }
            }
        }
        Err(GuidingStartError::NoStar(e)) => InstructionResult::failure_because(
            format!("The guider found no guide star in a fresh frame: {}.", e),
            Setback::NoGuideStar,
        )
        .caused_by(&e),
        Err(GuidingStartError::Start(e)) => {
            InstructionResult::failure(format!("Failed to start guiding: {}", e)).caused_by(&e)
        }
    }
}

/// Pure validation function over a `GuidingCalibration` snapshot. Kept out of
/// `execute_start_guiding` so it can be unit-tested without spinning up a full
/// device stack.
///
/// Returns `Err(reason)` with a user-facing message if calibration looks
/// broken; `Ok(())` if it should proceed.
pub fn validate_calibration_quality(
    calib: &crate::GuidingCalibration,
    config: &StartGuidingConfig,
) -> Result<(), String> {
    if !calib.is_calibrated {
        return Err(
            "Guider reports it is not calibrated after StartGuiding completed. \
             This usually means calibration was canceled or failed silently."
                .to_string(),
        );
    }

    if let (Some(ra), Some(dec)) = (calib.ra_angle_deg, calib.dec_angle_deg) {
        // The axes should be ~90° apart (modulo 180°, since either axis
        // could be the "positive" direction). Compute the deviation from
        // perpendicularity in degrees in [0, 90].
        let raw_diff = (ra - dec).abs() % 180.0;
        let perpendicularity_error = (raw_diff - 90.0).abs();
        if perpendicularity_error > config.max_calibration_axis_error_deg {
            return Err(format!(
                "Calibration axes look broken: RA angle {:.1}°, Dec angle {:.1}° \
                 — off-perpendicular by {:.1}° (limit {:.1}°). \
                 The guider may have miscalibrated; recalibrate before continuing.",
                ra, dec, perpendicularity_error, config.max_calibration_axis_error_deg
            ));
        }
    }

    Ok(())
}

/// Execute stop guiding - stops PHD2 guiding
pub async fn execute_stop_guiding(
    ctx: &InstructionContext,
    progress_callback: Option<&(dyn Fn(f64, String) + Send + Sync)>,
) -> InstructionResult {
    tracing::info!("Stopping guiding");

    if let Some(cb) = progress_callback {
        cb(0.0, "Stopping guiding".to_string());
    }

    if let Some(result) = ctx.check_canceled() {
        return result;
    }

    if let Some(cb) = progress_callback {
        cb(50.0, "Sending stop command".to_string());
    }

    match ctx
        .run
        .device_ops
        .guider_stop_for(crate::GuidingStopReason::SequenceStep)
        .await
    {
        Ok(_) => {
            if let Some(trigger_state) = &ctx.run.trigger_state {
                trigger_state.write().await.guiding.guiding_ended();
            }
            if let Some(cb) = progress_callback {
                cb(100.0, "Guiding stopped".to_string());
            }
            InstructionResult::success_with_message("Guiding stopped")
        }
        Err(crate::device_ops::DeviceError::NO_GUIDER) => {
            if let Some(trigger_state) = &ctx.run.trigger_state {
                trigger_state.write().await.guiding.guiding_ended();
            }
            InstructionResult::success_with_message("No guider is connected; nothing to stop")
        }
        // A guider that will not answer must not keep the steps after this one
        // (warming the camera, parking) from running.
        Err(e) => {
            let problem = format!("Failed to stop guiding: {e}");
            if ctx.stops_on_quality_problems().await {
                return InstructionResult::failure(problem);
            }
            ctx.notify_quality_problem_continuing("Stop guiding", &problem);
            InstructionResult::success_with_message(format!("{problem}; the next steps run anyway"))
        }
    }
}
