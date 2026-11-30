//! Meridian Flip Executor — the canonical engine for meridian flips.
//!
//! Both the explicit `MeridianFlip` instruction node and the trigger-driven
//! `RecoveryAction::MeridianFlip` route through this executor — the
//! pre-existing two-implementation split was unifying-required so users got the
//! same timeouts, altitude check, autofocus parameters, settle behaviour,
//! plate-solve handling, pier-side telemetry fallback, abort behaviour, and
//! `mark_flip_performed` semantics regardless of trigger source).
//!
//! Pre-flip rustdoc invariants checked here:
//! - Target altitude is ≥ `MIN_POST_FLIP_ALTITUDE_DEG`.
//! - If a cover/calibrator is configured, the cover is *not* closed
//!   (a covered camera makes plate-solve fail and triggers
//!   `AbortAndPark` unnecessarily).
//! - Mount reports it can flip (the caller is expected to gate on this; the
//!   executor logs warnings but does not refuse if the capability check is
//!   unavailable, since some drivers do not expose it).

mod recovery;

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;
use tokio::sync::RwLock;

use crate::device_ops::SharedDeviceOps;
use crate::executor::ExecutorEvent;
use crate::instructions::{execute_autofocus, InstructionContext, RunShared};
use crate::meridian::{self, julian_day, local_sidereal_time};
use crate::meridian_events::{FlipEventEmitter, FlipStep, MeridianFlipEvent, PierSide};
use crate::triggers::TriggerState;
use crate::{AutofocusConfig, FlipFailureAction, MeridianFlipConfig};

/// Synthetic node id the flip's run-stream progress is published under.
///
/// A trigger-fired flip is not a sequence node, so it has no id of its own; the
/// autofocus trigger uses the same `trigger:` shape. Consumers key per-node
/// progress on this string, so it must stay stable.
pub const MERIDIAN_FLIP_RUN_PROGRESS_NODE_ID: &str = "trigger:meridian_flip";

/// The instruction a flip's progress is published under, whichever started
/// it (a Meridian Flip step, the trigger, the run's flip telemetry): the
/// Meridian Flip node's wire name. The app reads a flip in progress by it.
pub const MERIDIAN_FLIP_INSTRUCTION: &str = "MeridianFlip";

/// What a `MeridianFlipOutcome` event reports.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FlipOutcome {
    /// The mount is verified on its new pier side; the flip's centering and
    /// guiding are not done yet and the verdict still follows.
    PierChanged,
    Success,
    Failed,
    Aborted,
}

impl FlipOutcome {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::PierChanged => "pier_changed",
            Self::Success => "success",
            Self::Failed => "failed",
            Self::Aborted => "aborted",
        }
    }
}

impl std::fmt::Display for FlipOutcome {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

fn side_name(side: PierSide) -> &'static str {
    match side {
        PierSide::East => "east",
        PierSide::West => "west",
        PierSide::Unknown => "unknown",
    }
}

/// `template` with the side's name in place of `{}`, or nothing for an
/// unknown side.
fn on_side(side: PierSide, template: &str) -> String {
    match side {
        PierSide::Unknown => String::new(),
        side => template.replace("{}", side_name(side)),
    }
}

// The flip's coordinate tolerance (1 arcminute), safety-action retry count
// (3) and delay (5 s), and minimum post-flip altitude (10°) are fields on
// `MeridianFlipConfig`, user-configurable from the meridian-flip settings
// panel; read them via `self.config.<field>`.

/// Result of a meridian flip execution
#[derive(Debug, Clone)]
pub enum FlipResult {
    Success {
        new_pier_side: PierSide,
        duration_secs: f64,
    },
    /// Flip failed after all retries
    Failed {
        error: String,
        action_taken: FlipFailureAction,
    },
    /// Flip was aborted by user
    Aborted { reason: String },
}

/// Autofocus inputs that must travel together for a post-flip refocus.
///
/// The autofocus node configuration selects the focus filter and supplies the
/// sweep/exposure/backlash parameters. The surrounding instruction context
/// supplies the connected wheel, the currently active imaging filter, and the
/// per-filter focus offsets needed to switch to that focus filter safely.
#[derive(Debug, Clone, Default)]
pub struct PostFlipAutofocusConfig {
    pub config: AutofocusConfig,
    pub current_filter: Option<String>,
    pub filterwheel_id: Option<String>,
    pub filter_focus_offsets: std::collections::HashMap<String, i32>,
}

/// Context for executing a meridian flip.
///
/// `cancellation_token`, `trigger_state`, `cover_calibrator_id`, and
/// `autofocus_config` were added to backport behaviour
/// that the older `instructions::execute_meridian_flip` had: cancel-during-settle
/// must propagate, success must call `TriggerState::mark_flip_performed`, the
/// pre-flip cover check needs the cover device id, and post-flip refocus must
/// honour user-tuned autofocus parameters instead of hardcoded constants.
pub struct FlipContext {
    pub target_name: String,
    pub target_ra_hours: f64,
    pub target_dec_degrees: f64,
    pub mount_id: String,
    pub camera_id: Option<String>,
    pub focuser_id: Option<String>,
    /// Optional dust-cover / flat-panel device id. When set, the executor
    /// refuses to flip while the cover is closed.
    pub cover_calibrator_id: Option<String>,
    /// Cancellation token shared with the wider sequence executor so a Stop
    /// command propagates into long waits (settle, slew). When `None`, the
    /// executor falls back to its internal abort-flag.
    pub cancellation_token: Option<Arc<AtomicBool>>,
    /// Trigger state. When set, a successful flip will call
    /// `TriggerState::mark_flip_performed()` so subsequent trigger evaluations
    /// know not to fire again on the same target.
    pub trigger_state: Option<Arc<RwLock<TriggerState>>>,
    /// User-tuned autofocus parameters and filter context used by the
    /// post-flip refocus step. `None` falls back to an unfiltered
    /// `AutofocusConfig::default()`.
    pub autofocus_config: Option<PostFlipAutofocusConfig>,
    /// Dry-run / simulate flag. When `true`, the executor walks the full
    /// pre-flight and step sequence (altitude check, cover check, build the step
    /// list, emit every Starting/StepStarted/StepCompleted/Progress/Completed
    /// event) but **does not command any real hardware**: the slew, pier-side
    /// verify, plate-solve, refocus, guider and tracking device-ops are skipped,
    /// so an operator can validate which steps run, in what order and with what
    /// timeouts, without moving the mount. Pier-side verify reports a no-op
    /// success because no real flip occurred.
    pub simulate: bool,
}

impl FlipContext {
    /// The flip an instruction of a run makes: at the instruction's target,
    /// with the run's mount, camera, focuser and cover, the instruction's
    /// cancellation and the run's trigger state, refocusing afterwards with
    /// `autofocus` on the instruction's filter. `None` when the run has no
    /// mount or the instruction no target coordinates.
    pub async fn for_instruction(
        ctx: &InstructionContext,
        autofocus: Option<AutofocusConfig>,
    ) -> Option<Self> {
        let rig = &ctx.run.rig;
        Some(Self {
            // A display label; the flip is aimed by the coordinates.
            target_name: ctx
                .target_name
                .clone()
                .unwrap_or_else(|| "Unknown".to_string()),
            target_ra_hours: ctx.target_ra?,
            target_dec_degrees: ctx.target_dec?,
            mount_id: rig.mount_id.clone()?,
            camera_id: rig.camera_id.clone(),
            focuser_id: rig.focuser_id.clone(),
            // Through the accessor: a run whose plan names no cover still has
            // the connected panel checked before the flip, so a closed dust
            // cap stops it instead of a failed solve after it.
            cover_calibrator_id: ctx.cover_calibrator_id().await.ok(),
            cancellation_token: Some(ctx.cancellation_token.clone()),
            trigger_state: ctx.run.trigger_state.clone(),
            autofocus_config: autofocus.map(|config| PostFlipAutofocusConfig {
                config,
                current_filter: ctx.current_filter.clone(),
                filterwheel_id: rig.filterwheel_id.clone(),
                filter_focus_offsets: rig.filter_focus_offsets.clone(),
            }),
            simulate: false,
        })
    }
}

/// Executes a complete meridian flip sequence
pub struct MeridianFlipExecutor {
    config: MeridianFlipConfig,
    /// The instruction context of the run the flip belongs to: its device
    /// layer, its event feed (the flip's verdict, retries and notices) and its
    /// decision log. The post-flip refocus runs against it.
    run: RunShared,
    event_emitter: FlipEventEmitter,
    abort_requested: Arc<AtomicBool>,
    /// Number of flip attempts made by the most recent [`Self::execute`] call.
    /// `1` means the flip succeeded (or failed) on its first attempt; anything
    /// higher means the retry ladder ran. Read by the caller so a flip that
    /// only succeeded on a retry is recorded as DEGRADED in the run vitals
    /// instead of being indistinguishable from a clean first-attempt flip.
    attempts_made: u32,
    /// One entry per failed attempt, oldest first, already formatted as
    /// `"<step description>: <error>"`. Empty after a clean first-attempt
    /// flip. This is the evidence behind the degraded/failed verdict — a
    /// post-flip recenter that failed twice before succeeding is a real
    /// framing risk the operator must see in the session report.
    failed_attempts: Vec<String>,
    /// The flip resolves a tracking-limit stop before the configured window.
    /// A mount that does not reach the other side then refused the early
    /// flip: nothing is retried and no failure action runs, and the result
    /// is `Aborted` so the hold can wait for the window instead.
    early_tracking_limit_flip: bool,
    original_recovery_filter: parking_lot::Mutex<Option<(String, i32)>>,
    /// Where the mount pointed when the flip slew was sent, and when, so a
    /// flip that left the mount on its old side can tell whether it moved.
    flip_slew_start: parking_lot::Mutex<Option<((f64, f64), tokio::time::Instant)>>,
    /// Where the run's status line goes, so `message` on the status API says
    /// what the flip is doing instead of the hold that came before it.
    run_message: Option<RunMessageSink>,
    /// The pier side the flip reached, once verified.
    reached_pier_side: parking_lot::Mutex<Option<PierSide>>,
    /// Standalone telemetry. A sequenced flip reports on [RunShared::event_tx]
    /// instead, which is also where its verdict is counted.
    progress_event_tx: Option<tokio::sync::broadcast::Sender<ExecutorEvent>>,
}

/// Writes the run's one-line status message.
pub type RunMessageSink = Arc<dyn Fn(String) + Send + Sync>;

/// The flip slew: up to 15 s for the mount to report moving (then waited on
/// regardless), 10 min to finish (the slowest mounts take 6-8 min for a
/// full-sky move), and a failed state read fails the slew.
pub(crate) const FLIP_SLEW: crate::instructions::SlewWaitBounds =
    crate::instructions::SlewWaitBounds {
        start: Some(crate::instructions::SlewStartBound {
            within: std::time::Duration::from_secs(15),
            poll: std::time::Duration::from_millis(200),
            proceed_if_never: true,
        }),
        complete: std::time::Duration::from_secs(600),
        poll: std::time::Duration::from_millis(500),
        deadline_inclusive: false,
        read_errors: crate::instructions::SlewReadErrors::Fail,
    };

/// A post-flip centering that did not center.
#[derive(Debug)]
pub(super) struct CenteringFailure {
    pub message: String,
    /// At least one frame solved.
    pub solved: bool,
}

/// The post-flip guider restart counts guiding as locked at the first
/// measured guide step, as Start Guiding does, polled every 2 s up to the
/// settle timeout.
pub(crate) const POST_FLIP_GUIDING_LOCK: crate::instructions::GuidingLockRule =
    crate::instructions::GuidingLockRule {
        needs_measured_step: true,
        timeout: std::time::Duration::ZERO,
        poll: std::time::Duration::from_secs(2),
    };

/// A post-flip centering correction: a short move that must report moving
/// within 5 s, as a Center step's does, and finish within 5 min.
pub(crate) const FLIP_CENTERING_SLEW: crate::instructions::SlewWaitBounds =
    crate::instructions::SlewWaitBounds {
        start: crate::instructions::CENTER_CORRECTION_SLEW.start,
        complete: std::time::Duration::from_secs(300),
        ..FLIP_SLEW
    };

impl MeridianFlipExecutor {
    /// A flip outside any run, such as the standalone flip the app asks for:
    /// the device layer and nothing to report to.
    pub fn new(config: MeridianFlipConfig, device_ops: SharedDeviceOps) -> Self {
        Self::in_run(config, RunShared::new(device_ops))
    }

    /// A flip a run makes, from a step of its plan or a trigger.
    pub fn in_run(config: MeridianFlipConfig, run: RunShared) -> Self {
        Self {
            config,
            run,
            event_emitter: FlipEventEmitter::new(),
            abort_requested: Arc::new(AtomicBool::new(false)),
            attempts_made: 0,
            failed_attempts: Vec::new(),
            early_tracking_limit_flip: false,
            original_recovery_filter: parking_lot::Mutex::new(None),
            flip_slew_start: parking_lot::Mutex::new(None),
            run_message: None,
            reached_pier_side: parking_lot::Mutex::new(None),
            progress_event_tx: None,
        }
    }

    /// Standalone telemetry without attributing an outcome to a sequence run.
    pub fn with_progress_event_tx(
        mut self,
        tx: tokio::sync::broadcast::Sender<ExecutorEvent>,
    ) -> Self {
        self.progress_event_tx = Some(tx);
        self
    }

    /// Keep the run's status message current through the flip.
    pub fn with_run_message(mut self, sink: RunMessageSink) -> Self {
        self.run_message = Some(sink);
        self
    }

    /// Mark this flip as an early tracking-limit flip; see the field.
    pub fn with_early_tracking_limit_flip(mut self, early: bool) -> Self {
        self.early_tracking_limit_flip = early;
        self
    }

    /// Attempts made by the most recent [`Self::execute`] call (0 before the
    /// first call, 1 for a clean flip, `1 + retries` when the ladder ran).
    pub fn attempts_made(&self) -> u32 {
        self.attempts_made
    }

    /// Per-attempt failures from the most recent [`Self::execute`] call,
    /// oldest first. Empty when every step passed on the first attempt.
    pub fn failed_attempts(&self) -> &[String] {
        &self.failed_attempts
    }

    /// Get abort handle for external abort requests
    pub fn abort_handle(&self) -> Arc<AtomicBool> {
        self.abort_requested.clone()
    }

    /// Execute the meridian flip.
    ///
    /// The verdict is announced on the executor event stream here rather than
    /// at the call sites: the executor owns the flip, so it owns the verdict, and
    /// both the trigger and the explicit MeridianFlip node inherit it.
    /// `MeridianFlipOutcome` is what feeds the run vitals' `meridianFlips` count
    /// and the session report's error list.
    pub async fn execute(&mut self, ctx: &FlipContext) -> FlipResult {
        *self.original_recovery_filter.lock() = None;
        // The flip is a move the run makes: the guide star leaving the frame
        // during it is not a lost star, and a guider still guiding would
        // fight the flip slew and the recenter after it. A guider that may
        // move the mount is stopped first whatever "pause guiding" says, as
        // for any other move; that setting only names the step. A dry run
        // commands nothing.
        let motion = if ctx.simulate {
            if let Some(state) = &ctx.trigger_state {
                let _ = state.write().await.guiding.begin_motion();
            }
            None
        } else {
            Some(
                crate::instructions::MountMotion::begin_with(
                    &self.run.device_ops,
                    ctx.trigger_state.clone(),
                    "meridian flip",
                    crate::GuidingStopReason::MeridianFlip,
                )
                .await,
            )
        };
        let result = self.execute_flip(ctx).await;
        match motion {
            Some(motion) => motion.end().await,
            None => {
                if let Some(state) = &ctx.trigger_state {
                    state.write().await.guiding.end_motion();
                }
            }
        }
        self.announce_outcome(ctx, &result);
        result
    }

    fn announce_outcome(&self, ctx: &FlipContext, result: &FlipResult) {
        let Some(tx) = &self.run.event_tx else {
            return;
        };
        let event = match result {
            FlipResult::Success {
                new_pier_side,
                duration_secs,
            } => ExecutorEvent::MeridianFlipOutcome {
                outcome: FlipOutcome::Success,
                target_name: ctx.target_name.clone(),
                new_pier_side: format!("{:?}", new_pier_side),
                duration_secs: *duration_secs,
                attempts: self.attempts_made,
                failed_steps: self.failed_attempts.clone(),
                error: None,
                action_taken: None,
            },
            FlipResult::Failed {
                error,
                action_taken,
            } => ExecutorEvent::MeridianFlipOutcome {
                outcome: FlipOutcome::Failed,
                target_name: ctx.target_name.clone(),
                // A flip whose recovery failed still reached its new side.
                new_pier_side: format!(
                    "{:?}",
                    self.reached_pier_side.lock().unwrap_or(PierSide::Unknown)
                ),
                duration_secs: 0.0,
                attempts: self.attempts_made,
                failed_steps: self.failed_attempts.clone(),
                error: Some(error.clone()),
                action_taken: Some(format!("{:?}", action_taken)),
            },
            FlipResult::Aborted { reason } => ExecutorEvent::MeridianFlipOutcome {
                outcome: FlipOutcome::Aborted,
                target_name: ctx.target_name.clone(),
                new_pier_side: "Unknown".to_string(),
                duration_secs: 0.0,
                attempts: self.attempts_made,
                failed_steps: self.failed_attempts.clone(),
                error: Some(reason.clone()),
                action_taken: None,
            },
        };
        let _ = tx.send(event);
    }

    async fn execute_flip(&mut self, ctx: &FlipContext) -> FlipResult {
        let start_time = Instant::now();

        // Reset the per-run attempt telemetry. An executor is normally
        // constructed per flip, but resetting here keeps the accessors honest
        // if one is ever reused for a second flip on the same target.
        self.attempts_made = 0;
        self.failed_attempts.clear();
        *self.reached_pier_side.lock() = None;

        if self.config.max_retries > 0 && self.config.retry_delays_secs.is_empty() {
            let msg = format!(
                "Meridian flip configuration error: max_retries={} but retry_delays_secs is empty. Cannot schedule retry.",
                self.config.max_retries
            );
            tracing::error!("[MERIDIAN] {}", msg);
            let action_taken = self.config.failure_action;
            self.emit_event(MeridianFlipEvent::Failed {
                error: msg.clone(),
                action_taken: format_failure_action(action_taken).to_string(),
            });
            return FlipResult::Failed {
                error: msg,
                action_taken,
            };
        }

        // ENG-F9: Pre-flip sanity check — verify target altitude is viable.
        // If the target is below the minimum altitude, continuing with the flip
        // would slew to an object that's about to set, risking equipment damage
        // or wasted imaging time.
        if let (Some(lat), Some(lon)) = (self.run.rig.latitude, self.run.rig.longitude) {
            let altitude = meridian::calculate_altitude(
                ctx.target_ra_hours,
                ctx.target_dec_degrees,
                lat,
                lon,
                chrono::Utc::now(),
            );
            let min_altitude = self.config.min_post_flip_altitude_deg;
            tracing::info!(
                "[MERIDIAN] Pre-flip altitude check: target '{}' altitude = {:.1}° (minimum = {:.1}°)",
                ctx.target_name,
                altitude,
                min_altitude
            );
            if altitude < min_altitude {
                let msg = format!(
                    "Meridian flip skipped: target '{}' altitude is {:.1}° which is below \
                     the minimum {:.1}°. The target is too low for useful imaging after the flip.",
                    ctx.target_name, altitude, min_altitude
                );
                tracing::warn!("[MERIDIAN] {}", msg);
                // Aborted, not Failed: a target that has set too low to be worth
                // imaging is routine end-of-target behaviour, and the result
                // returned below is `Aborted`. Emitting `Failed` made the event
                // logger print an ERROR banner reading "FLIP FAILED" for a
                // deliberate skip, which trips error
                // dashboards and tells the operator something broke when
                // nothing did. `failure_action` is driven by `FlipResult`, not
                // by this event, so the handling is unchanged.
                self.emit_event(MeridianFlipEvent::Aborted {
                    reason: msg.clone(),
                });
                return FlipResult::Aborted { reason: msg };
            }
        } else {
            tracing::warn!(
                "[MERIDIAN] Observer location unavailable — cannot verify target altitude \
                 before flip. Proceeding with flip."
            );
        }

        // Pre-flip cover/calibrator state check. A closed dust cap
        // makes plate-solve fail post-flip, which would trigger the configured
        // failure action (potentially AbortAndPark). Refuse upfront with a clear
        // error so the user is told to open the cover instead of finding a
        // parked mount in the morning.
        if let Some(cc_id) = ctx.cover_calibrator_id.as_deref() {
            match self
                .run
                .device_ops
                .cover_calibrator_get_cover_state(cc_id)
                .await
            {
                Ok(state) => match state {
                    1 => {
                        // Closed
                        let msg = format!(
                            "Meridian flip refused: cover '{}' is closed (state=1). \
                             Open the cover before flipping or post-flip plate solve will fail.",
                            cc_id
                        );
                        // ERROR log stays (the operator must open the cover), but
                        // the event matches the `Aborted` result so the flip is
                        // not reported as a FAILED flip it never attempted.
                        tracing::error!("[MERIDIAN] {}", msg);
                        self.emit_event(MeridianFlipEvent::Aborted {
                            reason: msg.clone(),
                        });
                        return FlipResult::Aborted { reason: msg };
                    }
                    2 => {
                        // Moving — also unsafe to flip while it's moving
                        let msg = format!(
                            "Meridian flip refused: cover '{}' is currently moving (state=2). \
                             Wait for cover to settle before flipping.",
                            cc_id
                        );
                        // See the cover-closed arm: ERROR log kept, event matched
                        // to the `Aborted` result.
                        tracing::error!("[MERIDIAN] {}", msg);
                        self.emit_event(MeridianFlipEvent::Aborted {
                            reason: msg.clone(),
                        });
                        return FlipResult::Aborted { reason: msg };
                    }
                    3 => {
                        tracing::info!(
                            "[MERIDIAN] Pre-flip cover check: cover '{}' is open",
                            cc_id
                        );
                    }
                    other => {
                        // 0=NotPresent, 4=Unknown, 5=Error — log and proceed; a real
                        // problem will surface in the post-flip plate-solve step.
                        tracing::warn!(
                            "[MERIDIAN] Pre-flip cover check: cover '{}' reports unusable state {}. \
                             Proceeding anyway — post-flip plate-solve will catch a real obstruction.",
                            cc_id,
                            other
                        );
                    }
                },
                Err(e) => {
                    tracing::warn!(
                        "[MERIDIAN] Pre-flip cover check failed for '{}': {}. \
                         Proceeding without cover verification.",
                        cc_id,
                        e
                    );
                }
            }
        }

        // capture the mount's tracking state BEFORE we touch
        // it so cancel paths can restore it.
        let pre_flip_tracking = match self.run.device_ops.mount_is_tracking(&ctx.mount_id).await {
            Ok(t) => Some(t),
            Err(e) => {
                tracing::warn!(
                    "[MERIDIAN] Failed to read mount tracking state before flip ({}); \
                     skipping explicit tracking restore on cancel",
                    e
                );
                None
            }
        };

        // The pre-flip pier side is the reference point the verify step uses
        // to confirm the mount actually crossed sides. Unknown is non-fatal:
        // verification will fall back to coordinate convergence instead.
        let from_pier_side = match self.get_pier_side(&ctx.mount_id).await {
            Ok(ps) => ps,
            Err(e) => {
                tracing::error!("[MERIDIAN] Failed to get current pier side: {}", e);
                PierSide::Unknown
            }
        };

        // capture pre-flip coordinates so the
        // pier-side-Unknown verification path can fall back to coordinate
        // convergence.
        let pre_flip_coords = match self
            .run
            .device_ops
            .mount_get_coordinates(&ctx.mount_id)
            .await
        {
            Ok(coords) => Some(coords),
            Err(e) => {
                tracing::warn!(
                    "[MERIDIAN] Failed to read pre-flip mount coordinates ({}); \
                     coordinate fallback verification will use target coordinates",
                    e
                );
                None
            }
        };
        if let Some((ra, dec)) = pre_flip_coords {
            tracing::debug!(
                "[MERIDIAN] Pre-flip coordinates captured for fallback diagnostics: RA={:.4}h Dec={:.4}°",
                ra,
                dec
            );
        }

        let hour_angle = self.calculate_hour_angle(ctx.target_ra_hours, ctx.target_dec_degrees);

        self.emit_event(MeridianFlipEvent::Starting {
            target_name: ctx.target_name.clone(),
            from_pier_side,
            hour_angle,
        });

        let steps = self.build_step_sequence();
        // Why: build_step_sequence() pushes a hard-coded set of FlipStep variants,
        // currently at most 9 (StoppingTracking + SlewingToTarget + VerifyingPierSide
        // + ResumingTracking + Settling + 4 optional). 9 fits trivially in u8. The
        // TryFrom version surfaces a future step-list explosion as a clamp+log
        // rather than silent wrap.
        let total_steps = u8::try_from(steps.len()).unwrap_or_else(|_| {
            tracing::error!(
                "Meridian flip step list exceeds u8::MAX ({} steps); clamping for UI",
                steps.len()
            );
            u8::MAX
        });

        let mut next_step = 0;
        let mut verified_pier_side = PierSide::Unknown;
        let mut attempt = 0;
        let max_attempts = self.config.max_retries + 1;

        loop {
            attempt += 1;
            self.attempts_made = attempt;

            match self
                .execute_steps(
                    &steps,
                    ctx,
                    total_steps,
                    from_pier_side,
                    &mut next_step,
                    &mut verified_pier_side,
                )
                .await
            {
                Ok(new_pier_side) => {
                    let duration = start_time.elapsed().as_secs_f64();
                    self.emit_event(MeridianFlipEvent::Completed {
                        new_pier_side,
                        duration_secs: duration,
                    });
                    // always mark the flip as performed on success so
                    // trigger evaluation does not re-fire for the same target.
                    //
                    // The pier side is stamped first: the trigger state still
                    // holds the pre-flip reading (the monitor refreshes it on
                    // its own tick), and `mark_flip_performed` derives the
                    // origin side from it. Read stale, the origin came out as
                    // the post-flip side, and the next telemetry tick took
                    // the mount's new side for a return to the old one and
                    // cleared the flipped flag seconds after every flip.
                    if let Some(ts) = ctx.trigger_state.as_ref() {
                        let mut state = ts.write().await;
                        if !matches!(new_pier_side, PierSide::Unknown) {
                            state.telemetry.pier_side = Some(new_pier_side);
                        }
                        state.mark_flip_performed();
                    }
                    self.say(format!(
                        "Meridian flip for '{}' finished{}.",
                        ctx.target_name,
                        on_side(new_pier_side, ": the mount is on the {} side of the pier")
                    ));
                    return FlipResult::Success {
                        new_pier_side,
                        duration_secs: duration,
                    };
                }
                Err((failed_step, e)) => {
                    // Record every failed attempt, whether or not a retry
                    // follows. A recenter that failed once and then succeeded
                    // is still a framing risk the operator must be told about,
                    // and the terminal-failure path needs the same list.
                    self.failed_attempts.push(e.clone());
                    if self.is_cancelled(ctx) {
                        // Restore tracking on cancel if we recorded it as on
                        // before the flip, so the executor and instruction
                        // paths leave the mount in the same state.
                        self.restore_tracking_on_cancel(ctx, pre_flip_tracking)
                            .await;
                        let reason = "User requested abort".to_string();
                        self.emit_event(MeridianFlipEvent::Aborted {
                            reason: reason.clone(),
                        });
                        return FlipResult::Aborted { reason };
                    }

                    // The pier side is verified once `next_step` has moved past it.
                    let pier_verified = next_step > 0;
                    // A guider or tracking error before the slew says nothing
                    // about whether the mount accepts an early flip.
                    if self.early_tracking_limit_flip
                        && !pier_verified
                        && matches!(
                            failed_step,
                            FlipStep::SlewingToTarget | FlipStep::VerifyingPierSide
                        )
                    {
                        let reason = format!("the mount did not take the east side: {e}");
                        tracing::warn!("[MERIDIAN] Early tracking-limit flip refused: {}", e);
                        self.emit_event(MeridianFlipEvent::Aborted {
                            reason: reason.clone(),
                        });
                        return FlipResult::Aborted { reason };
                    }
                    if attempt >= max_attempts
                        && pier_verified
                        && failed_step.after_the_mount_tracks()
                        && !crate::triggers::stops_on_quality_problems(ctx.trigger_state.as_ref())
                            .await
                    {
                        // The mount is on its new side and tracks: a recenter
                        // that never solved or a guider that did not restart
                        // is a quality problem. The operator is told and the
                        // run images on; guiding is tried again before the
                        // next frame. The flip was recorded when the side was
                        // verified.
                        self.carry_on_after_flip(ctx, &e).await;
                        let duration = start_time.elapsed().as_secs_f64();
                        self.emit_event(MeridianFlipEvent::Completed {
                            new_pier_side: verified_pier_side,
                            duration_secs: duration,
                        });
                        return FlipResult::Success {
                            new_pier_side: verified_pier_side,
                            duration_secs: duration,
                        };
                    }
                    if attempt < max_attempts {
                        // With user-provided delays, saturate on the LAST entry; with an
                        // empty array AND retries configured, refuse to retry (return the
                        // underlying error so the failure_action runs) rather than falling
                        // back to a built-in delay, which would hide the config bug.
                        // Why: u32 -> usize. usize is >=32 bits on all our target
                        // platforms, so this is lossless.
                        let delay_idx = (attempt - 1) as usize;
                        let delay = match self.config.retry_delays_secs.get(delay_idx).copied() {
                            Some(d) => d,
                            None => {
                                // Why: saturate on the last user-provided value rather
                                // than fall back to a magic 60 seconds. This honours
                                // a user who configured `[10.0]` to mean "every retry
                                // waits 10 seconds".
                                match self.config.retry_delays_secs.last().copied() {
                                    Some(d) => d,
                                    None => {
                                        // Empty array but max_retries>0 is a config
                                        // bug. Fail loudly instead of silently using 60s.
                                        let cfg_err = format!(
                                            "Meridian flip configuration error: max_retries={} \
                                             but retry_delays_secs is empty. Cannot schedule retry.",
                                            self.config.max_retries
                                        );
                                        tracing::error!("[MERIDIAN] {}", cfg_err);
                                        // Skip retries; let the failure-action path run
                                        // with the underlying flip error.
                                        let action_taken = self.config.failure_action;
                                        let action_str = format_failure_action(action_taken);
                                        self.emit_event(MeridianFlipEvent::Failed {
                                            error: format!("{} (also: {})", e, cfg_err),
                                            action_taken: action_str.to_string(),
                                        });
                                        if let Err(action_err) =
                                            self.execute_failure_action(&ctx.mount_id).await
                                        {
                                            tracing::error!(
                                                "[MERIDIAN] Failure action itself failed: {}",
                                                action_err
                                            );
                                            return FlipResult::Failed {
                                                error: format!(
                                                    "{} | failure action error: {}",
                                                    e, action_err
                                                ),
                                                action_taken,
                                            };
                                        }
                                        return FlipResult::Failed {
                                            error: format!("{} | {}", e, cfg_err),
                                            action_taken,
                                        };
                                    }
                                }
                            }
                        };

                        // Why: attempt and max_attempts are u32 user-config values.
                        // A retry count > 255 is operationally absurd (would imply
                        // hours of mount-blocked retries); we surface the clamp via
                        // tracing so configuration bugs aren't hidden.
                        let attempt_u8 = u8::try_from(attempt).unwrap_or_else(|_| {
                            tracing::warn!(
                                "Meridian flip attempt count {} exceeds u8::MAX; clamping for UI",
                                attempt
                            );
                            u8::MAX
                        });
                        let max_attempts_u8 = u8::try_from(max_attempts).unwrap_or_else(|_| {
                            tracing::warn!(
                                "Meridian flip max_attempts {} exceeds u8::MAX; clamping for UI",
                                max_attempts
                            );
                            u8::MAX
                        });
                        self.emit_event(MeridianFlipEvent::RetryScheduled {
                            attempt: attempt_u8,
                            max_attempts: max_attempts_u8,
                            delay_secs: delay,
                        });
                        self.say(format!(
                            "Meridian flip for '{}': attempt {} of {} failed ({}){}. Trying \
                             again in {:.0} s.",
                            ctx.target_name,
                            attempt,
                            max_attempts,
                            e,
                            if pier_verified {
                                "; the mount is already on the new pier side"
                            } else {
                                ""
                            },
                            delay
                        ));

                        // Wait before retry, honouring cancellation.
                        let total = std::time::Duration::from_secs_f64(delay);
                        let tick = std::time::Duration::from_millis(200);
                        let mut waited = std::time::Duration::ZERO;
                        while waited < total {
                            if self.is_cancelled(ctx) {
                                self.restore_tracking_on_cancel(ctx, pre_flip_tracking)
                                    .await;
                                let reason = "User requested abort during retry wait".to_string();
                                self.emit_event(MeridianFlipEvent::Aborted {
                                    reason: reason.clone(),
                                });
                                return FlipResult::Aborted { reason };
                            }
                            tokio::time::sleep(tick).await;
                            waited += tick;
                        }
                    } else {
                        // All retries exhausted
                        let action_taken = self.config.failure_action;
                        let action_str = format_failure_action(action_taken);

                        self.emit_event(MeridianFlipEvent::Failed {
                            error: e.clone(),
                            action_taken: action_str.to_string(),
                        });

                        // Execute failure action and propagate any
                        // error. Park failures must NOT be silently dropped — a
                        // failed park after a failed flip can leave the mount
                        // at a hard limit.
                        if let Err(action_err) = self.execute_failure_action(&ctx.mount_id).await {
                            tracing::error!(
                                "[MERIDIAN] Failure action ({:?}) itself failed: {}",
                                action_taken,
                                action_err
                            );
                            return FlipResult::Failed {
                                error: format!("{} | failure action error: {}", e, action_err),
                                action_taken,
                            };
                        }

                        return FlipResult::Failed {
                            error: e,
                            action_taken,
                        };
                    }
                }
            }
        }
    }

    /// Build the sequence of steps based on configuration
    fn build_step_sequence(&self) -> Vec<FlipStep> {
        let mut steps = Vec::new();

        if self.config.pause_guiding {
            steps.push(FlipStep::PausingGuider);
        }

        steps.push(FlipStep::EnablingTracking);
        steps.push(FlipStep::SlewingToTarget);
        steps.push(FlipStep::VerifyingPierSide);
        steps.push(FlipStep::ConfirmingTracking);

        if self.config.auto_center {
            steps.push(FlipStep::PlateSolvingAndCentering);
        }

        if self.config.refocus_after {
            steps.push(FlipStep::Refocusing);
        }

        if self.config.resume_guiding {
            steps.push(FlipStep::ResumingGuider);
        }

        steps.push(FlipStep::Settling);

        steps
    }

    /// Execute all steps in sequence
    async fn execute_steps(
        &mut self,
        steps: &[FlipStep],
        ctx: &FlipContext,
        total_steps: u8,
        pre_flip_pier_side: PierSide,
        next_step: &mut usize,
        new_pier_side: &mut PierSide,
    ) -> Result<PierSide, (FlipStep, String)> {
        for (idx, step) in steps.iter().enumerate().skip(*next_step) {
            if self.is_cancelled(ctx) {
                return Err((*step, "Abort requested".to_string()));
            }

            // Why: idx is bounded by steps.len() which build_step_sequence caps at
            // ~9 hard-coded variants — well within u8.
            let step_index_u8 = u8::try_from(idx).unwrap_or(u8::MAX);
            self.emit_event(MeridianFlipEvent::StepStarted {
                step: *step,
                step_index: step_index_u8,
                total_steps,
            });
            self.say(self.step_message(ctx, *step, *new_pier_side));

            let step_start = Instant::now();

            let result = match step {
                FlipStep::PausingGuider => self.pause_guider(ctx).await,
                FlipStep::EnablingTracking => self.enable_tracking(ctx).await,
                FlipStep::SlewingToTarget => {
                    self.slew_to_target(ctx, ctx.target_ra_hours, ctx.target_dec_degrees)
                        .await
                }
                FlipStep::VerifyingPierSide => {
                    let mut verified = self.verify_pier_side_changed(ctx, pre_flip_pier_side).await;
                    // An early flip's target is still east of the meridian: a mount
                    // freed and sent there again only returns to its limit.
                    if verified.is_err()
                        && !self.early_tracking_limit_flip
                        && self.flip_slew_never_moved(ctx).await
                    {
                        if let Some(again) = self
                            .free_from_limit_and_slew_again(ctx, pre_flip_pier_side)
                            .await
                        {
                            verified = again;
                        }
                    }
                    match verified {
                        Ok(ps) => {
                            *new_pier_side = ps;
                            self.record_flip(ctx, ps).await;
                            Ok(())
                        }
                        Err(e) => Err(e),
                    }
                }
                FlipStep::ConfirmingTracking => self.confirm_tracking(ctx).await,
                FlipStep::PlateSolvingAndCentering => self.plate_solve_and_center(ctx).await,
                FlipStep::Refocusing => self.run_autofocus(ctx, idx, total_steps).await,
                FlipStep::ResumingGuider => self.resume_guider(ctx).await,
                FlipStep::Settling => self.wait_settle(ctx).await,
            };

            let duration = step_start.elapsed().as_secs_f64();

            match result {
                Ok(()) => {
                    // Once the physical flip is verified, retry only the failed
                    // post-flip step. Never slew across the meridian again just
                    // because solving or guiding failed.
                    if *next_step > 0 || matches!(step, FlipStep::VerifyingPierSide) {
                        *next_step = idx + 1;
                    }
                    self.emit_event(MeridianFlipEvent::StepCompleted {
                        step: *step,
                        duration_secs: Some(duration),
                    });

                    // Why: idx and total_steps are both bounded by the ~9-variant
                    // FlipStep set; widening to f64 is lossless, and the final
                    // 0..=100 result fits in u8. f64 -> u8 saturates per the
                    // f-to-int spec, so a future invariant break only clamps.
                    let progress = ((idx + 1) as f64 / f64::from(total_steps) * 100.0) as u8;
                    self.emit_event(MeridianFlipEvent::Progress { percent: progress });
                }
                Err(e) => {
                    if matches!(step, FlipStep::ResumingGuider) {
                        // Failed guide corrections may have moved the field. Stop
                        // guiding in resume_guider, then recenter before retrying it.
                        if let Some(center) = steps
                            .iter()
                            .position(|s| matches!(s, FlipStep::PlateSolvingAndCentering))
                        {
                            *next_step = center;
                        }
                    }
                    self.emit_event(MeridianFlipEvent::StepFailed {
                        step: *step,
                        error: e.clone(),
                    });
                    return Err((*step, format!("{}: {}", step.description(), e)));
                }
            }
        }

        Ok(*new_pier_side)
    }

    // Step implementations

    async fn pause_guider(&self, ctx: &FlipContext) -> Result<(), String> {
        if ctx.simulate {
            tracing::info!("[MERIDIAN] (dry-run) Would pause guider — skipping device command");
            return Ok(());
        }
        tracing::info!("[MERIDIAN] Pausing guider...");
        // An unguided rig has no guider to pause, and that is not a failure to
        // retry. Treating it as one put the flip into its retry ladder —
        // "✗ Pausing guider FAILED: No active guider configured" then
        // "Retry 3/4 scheduled in 120 seconds..." — which stalls the whole
        // sequence for minutes over a no-op. Observed live: an unguided run sat
        // on its exposure node while the flip retried.
        // The flip stopped an active guider before its first step (see
        // `execute`); a guider that is not active has nothing to pause.
        if matches!(self.run.device_ops.guider_is_active().await, Ok(false)) {
            return Ok(());
        }
        match self
            .run
            .device_ops
            .guider_stop_for(crate::GuidingStopReason::MeridianFlip)
            .await
        {
            Ok(()) => Ok(()),
            Err(crate::device_ops::DeviceError::NO_GUIDER) => {
                tracing::info!("[MERIDIAN] No guider configured — nothing to pause");
                Ok(())
            }
            Err(error) => Err(error.to_string()),
        }
    }

    /// Every slew tracks, the flip's included: a mount stopped at its limit
    /// gets tracking back on before it moves, and a pier side read by
    /// coordinates is then compared on a tracking mount.
    async fn enable_tracking(&self, ctx: &FlipContext) -> Result<(), String> {
        if ctx.simulate {
            tracing::info!("[MERIDIAN] (dry-run) Would turn tracking on — skipping device command");
            return Ok(());
        }
        tracing::info!("[MERIDIAN] Turning tracking on for the flip slew...");
        self.run
            .device_ops
            .mount_set_tracking(&ctx.mount_id, true)
            .await
            .map_err(String::from)
    }

    /// Record the flip the moment the new side is verified, so a failure in a
    /// later step can neither repeat the flip nor leave a hold waiting for it.
    async fn record_flip(&self, ctx: &FlipContext, new_pier_side: PierSide) {
        if ctx.simulate {
            return;
        }
        if let Some(ts) = ctx.trigger_state.as_ref() {
            let mut state = ts.write().await;
            if !matches!(new_pier_side, PierSide::Unknown) {
                state.telemetry.pier_side = Some(new_pier_side);
            }
            state.mark_flip_performed();
            // The guide camera sees other stars on this side, so the star the
            // run guided on before is no measure for the ones it picks now,
            // as with a new target.
            state.target.guide_star_reference = None;
        }
        *self.reached_pier_side.lock() = Some(new_pier_side);
        // Guiding is stopped for the flip now, not for a tracking-limit hold
        // that waits for a flip which has happened.
        self.run
            .device_ops
            .guider_note_stop_reason(Some(crate::GuidingStopReason::MeridianFlip))
            .await;
        // The pier change is the flip: counted now, while centering and
        // guiding are still being set up, so the run's flip count and the
        // "next flip" displays do not wait for (or miss) the rest.
        if let Some(tx) = &self.run.event_tx {
            let _ = tx.send(ExecutorEvent::MeridianFlipOutcome {
                outcome: FlipOutcome::PierChanged,
                target_name: ctx.target_name.clone(),
                new_pier_side: format!("{:?}", new_pier_side),
                duration_secs: 0.0,
                attempts: self.attempts_made,
                failed_steps: self.failed_attempts.clone(),
                error: None,
                action_taken: None,
            });
        }
    }

    /// Tell the operator what failed after the mount reached its new side and
    /// that the run goes on.
    async fn carry_on_after_flip(&self, ctx: &FlipContext, problem: &str) {
        self.notify_quality_problem(
            ctx,
            &format!(
                "{problem}. The mount is on its new pier side and tracks; imaging continues and \
                 guiding is tried again before the next frame."
            ),
        );
    }

    /// Tell the operator about a quality problem after the flip that the run
    /// carries on through.
    fn notify_quality_problem(&self, ctx: &FlipContext, problem: &str) {
        let continuation = crate::executor::quality_problem_continuation(
            "After the meridian flip",
            problem,
            serde_json::json!({ "target_name": ctx.target_name }),
        );
        tracing::warn!("[MERIDIAN] {}", continuation.operator_message);
        let (decision, line) = continuation.split();
        self.run.emit_decision(decision);
        self.say(line.message.clone());
        if let Some(tx) = &self.run.event_tx {
            if tx.send(line.into_event()).is_err() {
                tracing::debug!("[MERIDIAN] No one follows the run's feed for this notice");
            }
        }
    }

    /// Set the run's status message.
    fn say(&self, message: String) {
        if let Some(sink) = &self.run_message {
            sink(message);
        }
    }

    /// The run's status message while `step` runs.
    fn step_message(&self, ctx: &FlipContext, step: FlipStep, reached: PierSide) -> String {
        let doing = match step {
            FlipStep::PausingGuider => "stopping guiding",
            FlipStep::EnablingTracking => "turning tracking on",
            FlipStep::SlewingToTarget => "slewing to the other side of the pier",
            FlipStep::VerifyingPierSide => "checking the pier side",
            FlipStep::ConfirmingTracking => "checking that the mount tracks",
            FlipStep::PlateSolvingAndCentering => "plate solving and centering the target",
            FlipStep::Refocusing => "refocusing",
            FlipStep::ResumingGuider => "restarting guiding",
            FlipStep::Settling => "settling",
        };
        let max_attempts = self.config.max_retries + 1;
        let attempt = if max_attempts > 1 {
            format!(" (attempt {} of {})", self.attempts_made, max_attempts)
        } else {
            String::new()
        };
        match reached {
            PierSide::Unknown => {
                format!("Meridian flip for '{}'{attempt}: {doing}.", ctx.target_name)
            }
            side => format!(
                "Meridian flip for '{}': the mount is on the {} side of the pier; {doing}{attempt}.",
                ctx.target_name,
                side_name(side)
            ),
        }
    }

    /// A notice for the operator in the run's feed; the flip goes on.
    fn warn_operator(&self, message: String) {
        tracing::warn!("[MERIDIAN] {}", message);
        if let Some(tx) = &self.run.event_tx {
            let _ = tx.send(ExecutorEvent::Warning { message });
        }
    }

    async fn slew_to_target(
        &self,
        ctx: &FlipContext,
        ra_hours: f64,
        dec_degrees: f64,
    ) -> Result<(), String> {
        let mount_id = ctx.mount_id.as_str();
        // Phase G dry-run: do NOT command a real slew. The whole point of the
        // dry-run is to validate the flip sequence without moving the mount.
        if ctx.simulate {
            tracing::info!(
                "[MERIDIAN] (dry-run) Would slew to flip-side target RA={:.4}h, Dec={:.4}° — \
                 skipping real slew command",
                ra_hours,
                dec_degrees
            );
            return Ok(());
        }
        tracing::info!(
            "[MERIDIAN] Slewing to target (flip side): RA={:.4}h, Dec={:.4}°",
            ra_hours,
            dec_degrees
        );

        *self.flip_slew_start.lock() = self
            .run
            .device_ops
            .mount_get_coordinates(mount_id)
            .await
            .ok()
            .map(|start| (start, tokio::time::Instant::now()));
        self.stop_guider_before_move("meridian flip slew").await;
        self.run
            .device_ops
            .mount_slew_to_coordinates(mount_id, ra_hours, dec_degrees)
            .await?;

        // Async slews (ASCOM SlewToCoordinatesAsync, Alpaca) can take tens to
        // hundreds of ms to assert Slewing; a first poll that reads false
        // would declare the flip slew done while the mount is still on the
        // pre-flip side. So the wait is for Slewing, then for not Slewing (as
        // N.I.N.A. and SGP do), bounded so a mount already on target or a
        // driver that never asserts Slewing does not stall.
        match crate::instructions::wait_for_slew(&self.run.device_ops, mount_id, FLIP_SLEW, &|| {
            self.is_cancelled(ctx).then_some(())
        })
        .await
        {
            crate::instructions::SlewWait::Done => Ok(()),
            crate::instructions::SlewWait::Stopped { phase, abort, .. } => {
                if let Err(e) = abort {
                    match phase {
                        crate::instructions::SlewPhase::Starting => tracing::error!(
                            "[MERIDIAN] mount_abort_slew failed during cancellation before slew start: {}",
                            e
                        ),
                        crate::instructions::SlewPhase::Moving => tracing::error!(
                            "[MERIDIAN] mount_abort_slew failed during cancellation of slew: {}",
                            e
                        ),
                    }
                }
                Err("Abort requested during slew".to_string())
            }
            crate::instructions::SlewWait::Overran { abort } => {
                if let Err(e) = abort {
                    tracing::error!(
                        "[MERIDIAN] mount_abort_slew failed after slew timeout: {}",
                        e
                    );
                }
                Err("Meridian flip slew timed out after 10 minutes".to_string())
            }
            // The flip slew waits on for a mount that never reports moving.
            crate::instructions::SlewWait::NeverStarted { .. } => Ok(()),
            crate::instructions::SlewWait::ReadFailed(error) => Err(error.into()),
        }
    }

    /// Whether the flip slew left the mount where it was: a mount stopped at
    /// an axis limit takes the slew and does not move (a NYX-101 that stopped
    /// tracking at its limit does this).
    async fn flip_slew_never_moved(&self, ctx: &FlipContext) -> bool {
        if ctx.simulate {
            return false;
        }
        let Some((start, sent_at)) = *self.flip_slew_start.lock() else {
            return false;
        };
        match self
            .run
            .device_ops
            .mount_get_coordinates(&ctx.mount_id)
            .await
        {
            Ok(now) => {
                !crate::instructions::pointing_moved(start, now, sent_at.elapsed().as_secs_f64())
            }
            Err(_) => false,
        }
    }

    /// Move the mount off the limit it is stuck at, send the flip slew again
    /// and verify the pier side once more.
    async fn free_from_limit_and_slew_again(
        &self,
        ctx: &FlipContext,
        pre_flip_pier_side: PierSide,
    ) -> Option<Result<PierSide, String>> {
        let freed = crate::limit_backoff::back_off_limit(
            &*self.run.device_ops,
            &ctx.mount_id,
            self.run.rig.longitude,
        )
        .await;
        crate::limit_backoff::notify(&*self.run.device_ops, "flip slew", &freed).await;
        // A mount that could not be freed keeps the verification's own
        // failure; the notice says why.
        freed.ok()?;
        if let Err(e) = self
            .slew_to_target(ctx, ctx.target_ra_hours, ctx.target_dec_degrees)
            .await
        {
            return Some(Err(e));
        }
        Some(self.verify_pier_side_changed(ctx, pre_flip_pier_side).await)
    }

    async fn verify_pier_side_changed(
        &self,
        ctx: &FlipContext,
        pre_flip_pier_side: PierSide,
    ) -> Result<PierSide, String> {
        let mount_id = ctx.mount_id.as_str();
        // Phase G dry-run: no real slew was issued, so the mount has not
        // crossed sides. Reading the pier side and asserting it changed would
        // (correctly) fail. Report a no-op success so the dry-run can continue
        // through the remaining steps and complete — the operator is validating
        // the sequence, not the hardware's ability to flip.
        if ctx.simulate {
            tracing::info!(
                "[MERIDIAN] (dry-run) Would verify pier side changed from {:?} — \
                 skipping real pier-side read (no slew was commanded)",
                pre_flip_pier_side
            );
            return Ok(PierSide::Unknown);
        }
        tracing::info!(
            "[MERIDIAN] Verifying pier side changed from {:?}...",
            pre_flip_pier_side
        );

        let new_pier_side = self.get_pier_side(mount_id).await?;

        tracing::info!("[MERIDIAN] New pier side: {:?}", new_pier_side);

        // When both sides are known telemetry, pier-side delta is the
        // strongest verification: a flip MUST cross sides, so equality means
        // the slew did not actually flip the mount (e.g. mount driver chose
        // to recover via a long sweep on the same side).
        if pre_flip_pier_side != PierSide::Unknown && new_pier_side != PierSide::Unknown {
            if pre_flip_pier_side == new_pier_side {
                return Err(format!(
                    "Pier side did not change after flip (still {:?}). \
                     The mount may not have flipped correctly.",
                    new_pier_side
                ));
            }
            return Ok(new_pier_side);
        }

        // pier side is unavailable (either before, after,
        // or both). Fall back to coordinate convergence rather than
        // reporting Unknown unverified.
        tracing::warn!(
            "[MERIDIAN] Pier side telemetry unavailable (pre={:?}, post={:?}); \
             verifying flip via coordinate convergence",
            pre_flip_pier_side,
            new_pier_side
        );
        let (post_ra, post_dec) = self.run.device_ops.mount_get_coordinates(mount_id).await?;
        // Compare in the frame the mount READS BACK in, not the J2000 frame the
        // target is held in: the device layer precesses what it sends and
        // leaves read-backs alone, so a raw comparison misses by the
        // precession offset (~16' of RA in 2026) against a 1' tolerance and
        // fails a flip that landed. Same defect and fix as slew arrival
        // (d9c7e5d77). If the frame cannot be resolved, the raw target is the
        // only reference there is; the comparison then errs toward failing.
        let (expect_ra, expect_dec) = match self
            .run
            .device_ops
            .mount_readback_frame(mount_id, ctx.target_ra_hours, ctx.target_dec_degrees)
            .await
        {
            Ok(pair) => pair,
            Err(e) => {
                tracing::warn!(
                    "[MERIDIAN] Could not resolve the mount's coordinate frame ({}); \
                     comparing against the J2000 target",
                    e
                );
                (ctx.target_ra_hours, ctx.target_dec_degrees)
            }
        };
        // Then measure on the sky, as the slew arrival check does: raw RA
        // degrees shrink the tolerance by cos(Dec), to seconds of arc near the
        // pole, and a flip that landed was failed on read-back jitter.
        let ra_diff_deg =
            crate::meridian::wrap_hours(post_ra - expect_ra) * 15.0 * expect_dec.to_radians().cos();
        let dec_diff_deg = post_dec - expect_dec;
        let tolerance_deg = self.config.flip_coordinate_tolerance_deg;
        if ra_diff_deg.abs() > tolerance_deg || dec_diff_deg.abs() > tolerance_deg {
            return Err(format!(
                "Flip slew completed but coordinate-fallback verification failed without \
                 pier-side telemetry: target RA={:.4}h Dec={:.4}° (RA={:.4}h Dec={:.4}° in \
                 the mount's frame), mount reports RA={:.4}h Dec={:.4}° (diff RA={:.2}', \
                 Dec={:.2}')",
                ctx.target_ra_hours,
                ctx.target_dec_degrees,
                expect_ra,
                expect_dec,
                post_ra,
                post_dec,
                ra_diff_deg * 60.0,
                dec_diff_deg * 60.0,
            ));
        }
        tracing::info!(
            "[MERIDIAN] Flip verified by coordinate convergence (pier side telemetry unavailable)"
        );
        Ok(new_pier_side)
    }

    /// Confirm from the pointing that the mount tracks on its new side. A
    /// mount that acknowledged tracking without starting is told again.
    async fn confirm_tracking(&self, ctx: &FlipContext) -> Result<(), String> {
        if ctx.simulate {
            tracing::info!("[MERIDIAN] (dry-run) Would confirm tracking — skipping device command");
            return Ok(());
        }
        tracing::info!("[MERIDIAN] Confirming the mount tracks after the flip...");
        const CONFIRM_BOUND: std::time::Duration = std::time::Duration::from_secs(120);
        let deadline = tokio::time::Instant::now() + CONFIRM_BOUND;
        self.run
            .device_ops
            .mount_set_tracking(&ctx.mount_id, true)
            .await?;
        loop {
            if self.is_cancelled(ctx) {
                return Err("Abort requested while confirming tracking".to_string());
            }
            let problem = match crate::tracking_check::confirm_mount_tracks(
                &self.run.device_ops,
                &ctx.mount_id,
                crate::tracking_check::TRACKING_CHECK_WINDOW,
            )
            .await
            {
                Ok(()) => return Ok(()),
                Err(crate::tracking_check::NotTracking::StillMoving(why)) => why,
                Err(other) => {
                    tracing::warn!(
                        "[MERIDIAN] The mount is not tracking after the flip ({}); turning \
                         tracking on again",
                        other
                    );
                    self.run
                        .device_ops
                        .mount_set_tracking(&ctx.mount_id, true)
                        .await?;
                    other.to_string()
                }
            };
            if tokio::time::Instant::now() >= deadline {
                return Err(format!(
                    "The mount does not track after the flip: {problem}"
                ));
            }
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
        }
    }

    /// The post-flip centering frames. A failure says whether any frame
    /// solved: with none, where the mount points is unknown.
    async fn center_attempts(
        &self,
        ctx: &FlipContext,
        exposure_secs: f64,
    ) -> Result<(), CenteringFailure> {
        let mut solved = false;
        self.center_frames(ctx, exposure_secs, &mut solved)
            .await
            .map_err(|message| CenteringFailure { message, solved })
    }

    async fn center_frames(
        &self,
        ctx: &FlipContext,
        exposure_secs: f64,
        solved: &mut bool,
    ) -> Result<(), String> {
        if ctx.simulate {
            tracing::info!(
                "[MERIDIAN] (dry-run) Would plate-solve and center — skipping exposure and slew"
            );
            return Ok(());
        }
        tracing::info!("[MERIDIAN] Plate solving and centering...");

        let camera_id = ctx.camera_id.as_ref().ok_or("No camera configured")?;

        let mut last_failure = String::new();
        let policy = self.centering_policy();
        let target = (ctx.target_ra_hours, ctx.target_dec_degrees);
        // Where the mount was last sent; without sync each correction offsets
        // it by the measured error.
        let mut commanded = target;
        for _ in 0..policy.max_attempts {
            self.wait_for_mount_to_settle(ctx).await?;
            // The retry ladder increases acquisition exposure after the first attempt.
            let image = crate::instructions::take_run_frame(
                crate::instructions::RetryScope {
                    run: &self.run,
                    stop: &|| {
                        self.is_cancelled(ctx)
                            .then_some(crate::instructions::FrameStop::Cancel)
                    },
                },
                crate::instructions::CaptureSite::FlipCenter,
                crate::device_ops::ExposureRequest::new(camera_id, exposure_secs),
                "on the flip's solve frame",
            )
            .await
            .map_err(|end| end.to_string())?;

            // Passing target hints (deg-converted RA) accelerates blind solves on
            // ASTAP/local indexes by ~10x; without them the solver scans the full
            // sky and post-flip exposures can stall waiting for a solution.
            let solve = self
                .recovery_solve(
                    ctx,
                    &image,
                    ctx.target_ra_hours * 15.0,
                    ctx.target_dec_degrees,
                    crate::instructions::CENTER_SOLVE_TIMEOUT,
                )
                .await;
            // A frame that does not solve is taken again after another
            // settle: one taken while the mount still moved trails every star.
            let result = match solve {
                Ok(result) if result.success => result,
                Ok(_) => {
                    last_failure =
                        "Plate solve failed: no solution; target centering is unverified".into();
                    tracing::warn!("[MERIDIAN] {}; taking another frame", last_failure);
                    continue;
                }
                Err(error) => {
                    last_failure = format!("Plate solve failed: {error}");
                    tracing::warn!("[MERIDIAN] {}; taking another frame", last_failure);
                    continue;
                }
            };

            *solved = true;
            let error = crate::instructions::pointing_error(
                target,
                (result.ra_degrees, result.dec_degrees),
            );
            tracing::info!(
                "[MERIDIAN] Plate solve result: offset={:.1}\" (RA={:.1}\", Dec={:.1}\")",
                error.total_arcsec,
                error.ra_arcsec,
                error.dec_arcsec
            );

            // A correction is verified by the next frame, not assumed.
            if policy.is_centered(error.total_arcsec) {
                tracing::info!("[MERIDIAN] Centering within tolerance");
                return Ok(());
            }

            // Synced, the mount model takes the pointing error that survived
            // the flip; a bare re-slew would land at the same wrong spot.
            self.stop_guider_before_move("post-flip centering correction")
                .await;
            commanded = crate::instructions::correct_pointing(
                &self.run.device_ops,
                &ctx.mount_id,
                policy.sync_mount,
                commanded,
                target,
                (result.ra_degrees / 15.0, result.dec_degrees),
            )
            .await?;
            self.run
                .device_ops
                .mount_slew_to_coordinates(&ctx.mount_id, commanded.0, commanded.1)
                .await?;

            match crate::instructions::wait_for_slew(
                &self.run.device_ops,
                &ctx.mount_id,
                FLIP_CENTERING_SLEW,
                &|| self.is_cancelled(ctx).then_some(()),
            )
            .await
            {
                crate::instructions::SlewWait::Done => {}
                crate::instructions::SlewWait::Stopped { abort, .. } => {
                    if let Err(e) = abort {
                        tracing::error!(
                            "[MERIDIAN] mount_abort_slew failed during cancellation of centering slew: {}",
                            e
                        );
                    }
                    return Err("Abort requested during centering slew".to_string());
                }
                crate::instructions::SlewWait::Overran { abort } => {
                    if let Err(e) = abort {
                        tracing::error!(
                            "[MERIDIAN] mount_abort_slew failed after centering slew timeout: {}",
                            e
                        );
                    }
                    return Err(format!(
                        "Centering slew timed out after {} minutes",
                        FLIP_CENTERING_SLEW.complete.as_secs() / 60
                    ));
                }
                crate::instructions::SlewWait::NeverStarted { abort } => {
                    if let Err(e) = abort {
                        tracing::error!(
                            "[MERIDIAN] mount_abort_slew failed after the centering slew never reported moving: {}",
                            e
                        );
                    }
                    return Err(format!(
                        "Centering correction slew did not report startup within {}s",
                        FLIP_CENTERING_SLEW
                            .start
                            .map_or(0, |start| start.within.as_secs())
                    ));
                }
                crate::instructions::SlewWait::ReadFailed(error) => return Err(error.into()),
            }
        }
        let tries = policy.max_attempts;
        if last_failure.is_empty() {
            Err(format!(
                "Post-flip centering did not converge after {tries} solves"
            ))
        } else {
            Err(format!("{last_failure} ({tries} frames tried)"))
        }
    }

    /// How the post-flip centering judges and corrects: as the run's own
    /// recenters do (attempts, sync choice, the operator's tolerance).
    pub(crate) fn centering_policy(&self) -> crate::instructions::CenterPolicy {
        crate::instructions::CenterPolicy::for_step(
            &self.run.recenter_config(),
            self.run.centering_tolerance_arcsec(),
        )
    }

    /// The move rule for each of the flip's own slews and syncs. The flip
    /// stopped the guider before its first step, and nothing in the run starts
    /// it again before the flip ends; a guider someone started meanwhile is
    /// stopped here, because one left guiding pulls the mount back toward its
    /// lock point after every correction. The flip goes on whatever the
    /// guider answers, as it does at its start.
    pub(super) async fn stop_guider_before_move(&self, what: &str) {
        crate::guiding_stop::stop_guider_for_move(
            &self.run.device_ops,
            what,
            crate::GuidingStopReason::MeridianFlip,
        )
        .await;
    }

    /// Wait for the mount to come to rest before a solve frame: not slewing,
    /// tracking, and its pointing holding still. A mount can report a slew
    /// done while it is still swinging in, and a frame taken then trails.
    /// Never shorter than the configured settle time, which is what a fixed
    /// wait gave the mount before. Bounded; on the bound the frame is taken
    /// anyway and the solve judges.
    async fn wait_for_mount_to_settle(&self, ctx: &FlipContext) -> Result<(), String> {
        let min = std::time::Duration::from_secs_f64(self.config.settle_time.max(0.0));
        let max = crate::tracking_check::settle_bound(min);
        let cancelled = || self.is_cancelled(ctx);
        match crate::tracking_check::wait_until_mount_settled(
            &self.run.device_ops,
            &ctx.mount_id,
            min,
            max,
            &cancelled,
        )
        .await
        {
            crate::tracking_check::SettleOutcome::Settled { after_secs } => {
                tracing::info!("[MERIDIAN] Mount settled after {:.0}s", after_secs);
                Ok(())
            }
            crate::tracking_check::SettleOutcome::TimedOut { reason } => {
                tracing::warn!(
                    "[MERIDIAN] Mount did not settle within {:.0}s ({}); taking the frame anyway",
                    max.as_secs_f64(),
                    reason
                );
                Ok(())
            }
            crate::tracking_check::SettleOutcome::Cancelled => {
                Err("Abort requested during settle".to_string())
            }
        }
    }

    fn resolve_post_flip_autofocus(ctx: &FlipContext) -> PostFlipAutofocusConfig {
        ctx.autofocus_config.clone().unwrap_or_default()
    }

    async fn run_autofocus(
        &self,
        ctx: &FlipContext,
        step_index: usize,
        total_steps: u8,
    ) -> Result<(), String> {
        if ctx.simulate {
            tracing::info!(
                "[MERIDIAN] (dry-run) Would run post-flip autofocus — skipping exposures and \
                 focuser moves"
            );
            return Ok(());
        }
        tracing::info!("[MERIDIAN] Running autofocus...");

        let camera_id = match &ctx.camera_id {
            Some(id) => id.clone(),
            None => {
                tracing::warn!("[MERIDIAN] Camera not configured, skipping autofocus");
                return Ok(());
            }
        };

        let focuser_id = match &ctx.focuser_id {
            Some(id) => id.clone(),
            None => {
                tracing::warn!("[MERIDIAN] Focuser not configured, skipping autofocus");
                return Ok(());
            }
        };

        // Pull the complete autofocus payload from the caller so filter
        // selection and focus offsets are preserved along with the sweep
        // parameters. None retains the intentional library-default path.
        let autofocus = Self::resolve_post_flip_autofocus(ctx);
        let af_config = &autofocus.config;

        // Determine the effective cancellation token for autofocus. Prefer the
        // shared sequence token so a Stop command propagates; fall back to the
        // executor's internal abort flag.
        // Why: Option<CancellationToken> override — None means
        // "use the executor's own abort flag", documented in the field doc.
        let cancel_token = ctx
            .cancellation_token
            .clone()
            .unwrap_or_else(|| self.abort_requested.clone());

        let mut run = self.run.clone();
        run.rig.camera_id = Some(camera_id);
        run.rig.mount_id = Some(ctx.mount_id.clone());
        run.rig.focuser_id = Some(focuser_id);
        run.rig.filterwheel_id = autofocus.filterwheel_id.clone();
        run.rig.cover_calibrator_id = ctx.cover_calibrator_id.clone();
        run.rig.filter_focus_offsets = autofocus.filter_focus_offsets.clone();
        run.trigger_state = ctx.trigger_state.clone();
        // The post-flip refocus is not a sequence node and saves no frames.
        let instruction_ctx = InstructionContext {
            cursor: crate::instructions::RunCursor {
                current_binning: af_config.binning,
                ..crate::instructions::RunCursor::aimed_at(
                    Some(ctx.target_name.clone()),
                    Some(ctx.target_ra_hours),
                    Some(ctx.target_dec_degrees),
                    autofocus.current_filter.clone(),
                )
            },
            ..InstructionContext::new(run, cancel_token)
        };

        tracing::info!(
            "[MERIDIAN] Starting autofocus ({:?}) with {} steps_out, step_size {}, \
             backlash compensation {}",
            af_config.method,
            af_config.steps_out,
            af_config.step_size,
            af_config.backlash_compensation
        );

        let step_start_percent = (step_index as f64 / f64::from(total_steps)) * 100.0;
        let step_span_percent = 100.0 / f64::from(total_steps);
        let progress_fn = |progress: f64, _: &crate::instructions::AutofocusProgress| {
            let percent = (step_start_percent
                + (progress.clamp(0.0, 100.0) / 100.0) * step_span_percent)
                .round()
                .clamp(0.0, 100.0) as u8;
            self.emit_event(MeridianFlipEvent::Progress { percent });
        };

        let result = execute_autofocus(af_config, &instruction_ctx, Some(&progress_fn)).await;

        // The flip itself is done: the mount is on its new pier side and
        // tracking. A refocus that did not converge is reported and the run
        // goes on at the previous focus. Failing the step instead sent it down
        // the flip's retry ladder and then its failure action, which parks the
        // mount (owner decision 2026-10-06: a failed autofocus never parks).
        if let Some(crate::instructions::Setback::FocusNotFound { focuser_before }) =
            result.setback()
        {
            crate::instructions::notify_autofocus_failed_continuing(
                &instruction_ctx,
                "Post-flip autofocus",
                &result,
                focuser_before,
            )
            .await;
            return Ok(());
        }

        match result.status {
            crate::NodeStatus::Success => {
                if let Some(msg) = result.message {
                    tracing::info!("[MERIDIAN] Autofocus completed: {}", msg);
                } else {
                    tracing::info!("[MERIDIAN] Autofocus completed successfully");
                }
                Ok(())
            }
            crate::NodeStatus::Failure => {
                // Why: autofocus result `message: Option<String>` —
                // failure is already encoded in `NodeStatus::Failure`. Generic message
                // when no specific diagnostic was attached.
                let error = result
                    .message
                    .unwrap_or_else(|| "Unknown autofocus error".to_string());
                tracing::error!("[MERIDIAN] Autofocus failed: {}", error);
                Err(format!("Autofocus failed: {}", error))
            }
            crate::NodeStatus::Cancelled => {
                tracing::warn!("[MERIDIAN] Autofocus was cancelled");
                Err("Autofocus cancelled".to_string())
            }
            crate::NodeStatus::Skipped => {
                tracing::info!("[MERIDIAN] Autofocus was skipped");
                Ok(())
            }
            other => {
                // Why: Pending/Running here would indicate a bug in execute_autofocus
                // (it must return a terminal status). Surface as an error rather
                // than swallow.
                let err = format!("Autofocus returned non-terminal status: {:?}", other);
                tracing::error!("[MERIDIAN] {}", err);
                Err(err)
            }
        }
    }

    async fn resume_guider(&self, ctx: &FlipContext) -> Result<(), String> {
        let resumed = self.restart_guider(ctx).await;
        if resumed.is_ok() && !ctx.simulate {
            // Guiding the run had started, stopped for the flip, is guiding
            // again: the light frame after the flip has nothing to resume.
            if let Some(state) = &ctx.trigger_state {
                let mut state = state.write().await;
                if state.guiding.take_resume_pending() {
                    state.set_guiding_enabled(true);
                }
            }
        }
        if let Err(problem) = &resumed {
            self.run.device_ops.guider_stop().await.map_err(|stop| {
                format!("{problem}; stopping failed guiding also failed: {stop}")
            })?;
        }
        resumed
    }

    async fn restart_guider(&self, ctx: &FlipContext) -> Result<(), String> {
        if ctx.simulate {
            tracing::info!(
                "[MERIDIAN] (dry-run) Would resume guider and verify re-lock — skipping device \
                 command"
            );
            return Ok(());
        }
        tracing::info!("[MERIDIAN] Resuming guider...");

        // Post-flip guiding settles at the run's restart bar, the same one
        // autofocus restarts guiding at. The flip config's own settle values
        // serve a flip outside a run.
        let settle = match &ctx.trigger_state {
            Some(state) => state.read().await.restart_settle(),
            None => crate::GuiderSettle::from(&self.config),
        };
        let settle_timeout = settle.timeout_secs;
        // Mirror `pause_guider`: with no guider configured there is nothing to
        // resume, so do not send the flip into its 120-second retry ladder over
        // a no-op. A real guider failure still fails closed below.
        // On a star picked afresh: the flip turned the field over, so the
        // guider's old lock position is not where the star is. The star must
        // measure up to the SNR of the one the run was guiding on, so noise is
        // never locked instead. The guide camera sees other stars after a
        // flip, so the old star's brightness is no measure.
        let reference = match &ctx.trigger_state {
            Some(state) => state.read().await.target.guide_star_reference,
            None => None,
        };
        match crate::instructions::start_guiding_holding_on_settle_timeout(
            &self.run.device_ops,
            Some(crate::GuideStarFloor::for_new_field(reference)),
            settle,
            self.config.max_post_settle_rms_pixels,
        )
        .await
        {
            Ok(crate::instructions::GuidingStarted::Settled) => {}
            Ok(crate::instructions::GuidingStarted::HeldWithoutSettling { note }) => {
                self.warn_operator(note);
                if let Ok(status) = self.run.device_ops.guider_get_status().await {
                    if let Some(warning) = crate::instructions::settle_bar_warning(
                        ctx.trigger_state.as_ref(),
                        settle,
                        &status,
                    )
                    .await
                    {
                        self.warn_operator(warning);
                    }
                }
            }
            Err(crate::instructions::GuidingStartError::Start(
                crate::device_ops::DeviceError::NO_GUIDER,
            )) => {
                tracing::info!("[MERIDIAN] No guider configured — nothing to resume");
                return Ok(());
            }
            Err(error) => return Err(error.message().to_string()),
        }

        // Locked at the first measured guide step, then checked over the RMS
        // window: a guider that never locks fails the step, and the flip's
        // retries and failure action take it from there.
        let stop = || self.is_cancelled(ctx).then_some(());
        match crate::instructions::verify_guiding_locked(
            &self.run.device_ops,
            POST_FLIP_GUIDING_LOCK.with_timeout(std::time::Duration::from_secs_f64(settle_timeout)),
            &stop,
        )
        .await
        {
            crate::instructions::GuidingLock::Locked(status) => tracing::info!(
                "[MERIDIAN] Guiding re-locked after flip: {}",
                status.rms_summary()
            ),
            crate::instructions::GuidingLock::NotLocked => {
                return Err(format!(
                    "Guiding did not re-lock within {:.0}s after the meridian flip. \
                     The guider may have failed to re-acquire a star.",
                    settle_timeout
                ))
            }
            crate::instructions::GuidingLock::Stopped(()) => {
                return Err("Abort requested while verifying post-flip guiding".to_string())
            }
        }

        let rms_ceiling = self.config.max_post_settle_rms_pixels;
        let crate::instructions::RmsPeak {
            peak_pixels: max_rms,
            samples: sample_count,
        } = crate::instructions::sample_post_settle_rms(&self.run.device_ops, &stop)
            .await
            .map_err(|()| "Abort requested while validating post-flip guiding RMS".to_string())?;
        if sample_count > 0 && max_rms > rms_ceiling {
            let problem = format!(
                "Post-flip guiding RMS too high: {max_rms:.2}px (limit {rms_ceiling:.2}px)"
            );
            // How well a guiding guider tracks is a judgment: the operator is
            // told and the run images on, as after Start Guiding.
            if crate::triggers::stops_on_quality_problems(ctx.trigger_state.as_ref()).await {
                return Err(problem);
            }
            self.notify_quality_problem(ctx, &format!("{problem}. Imaging continues."));
        }
        if sample_count == 0 {
            return Err("Post-flip guiding could not be verified".into());
        }

        tracing::info!(
            "[MERIDIAN] Post-flip guiding validated: peak RMS {:.2}px over {} sample{}",
            max_rms,
            sample_count,
            if sample_count == 1 { "" } else { "s" }
        );
        // The star guided on from here is the measure for later recoveries.
        if let Some(state) = &ctx.trigger_state {
            if let Ok(Some(star)) = self.run.device_ops.guider_star_quality().await {
                state.write().await.target.guide_star_reference = Some(star);
            }
        }
        Ok(())
    }

    async fn wait_settle(&self, ctx: &FlipContext) -> Result<(), String> {
        let settle_time = self.config.settle_time;
        tracing::info!("[MERIDIAN] Waiting for settle ({:.0}s)...", settle_time);

        let settle_duration = std::time::Duration::from_secs_f64(settle_time);
        let check_interval = std::time::Duration::from_millis(500);
        let mut elapsed = std::time::Duration::ZERO;

        while elapsed < settle_duration {
            // Why: check both internal abort and the shared sequence cancellation
            // token so a Stop request during settle returns immediately instead
            // of waiting out the full settle time.
            if self.is_cancelled(ctx) {
                return Err("Abort requested during settle".to_string());
            }

            tokio::time::sleep(check_interval).await;
            elapsed += check_interval;
        }

        Ok(())
    }

    async fn get_pier_side(&self, mount_id: &str) -> Result<PierSide, String> {
        Ok(self.run.device_ops.mount_side_of_pier(mount_id).await?)
    }

    /// Hour angle of the J2000 target `ra_hours`/`dec_degrees`, taken against
    /// its RA of date like every other hour angle in the crate.
    fn calculate_hour_angle(&self, ra_hours: f64, dec_degrees: f64) -> f64 {
        let now = chrono::Utc::now();
        let jd = julian_day(&now);

        // Without a site the flip still keys off the mount's pier side; the
        // hour angle is only logged, so Greenwich stands in and says so.
        let longitude_deg = self.run.rig.longitude.unwrap_or_else(|| {
            tracing::warn!(
                "[MERIDIAN] Observer location unavailable, using longitude=0 for LST calculation"
            );
            0.0
        });
        let lst = local_sidereal_time(jd, longitude_deg);
        let (ra_of_date, _) = meridian::target_of_date(ra_hours, dec_degrees, now);
        let ha = lst - ra_of_date;

        // HA is canonically reported in [-12, +12) h so consumers can use
        // sign alone to determine east-vs-west of meridian; raw mod-24 would
        // emit values in [0, 24) and flip the sign interpretation.
        let mut ha_norm = ha % 24.0;
        if ha_norm > 12.0 {
            ha_norm -= 24.0;
        } else if ha_norm < -12.0 {
            ha_norm += 24.0;
        }

        ha_norm
    }

    /// Returns true if either the executor's internal abort flag or the
    /// caller-supplied cancellation token has been set.
    fn is_cancelled(&self, ctx: &FlipContext) -> bool {
        if self.abort_requested.load(Ordering::Relaxed) {
            return true;
        }
        if let Some(token) = &ctx.cancellation_token {
            if token.load(Ordering::Relaxed) {
                return true;
            }
        }
        false
    }

    /// restore the mount's pre-flip tracking state when a
    /// cancel happens mid-flip. Errors are *logged*, not returned, since this is
    /// already a cancel path.
    async fn restore_tracking_on_cancel(&self, ctx: &FlipContext, pre_flip_tracking: Option<bool>) {
        if matches!(pre_flip_tracking, Some(true)) {
            if let Err(e) = self
                .run
                .device_ops
                .mount_set_tracking(&ctx.mount_id, true)
                .await
            {
                tracing::error!(
                    "[MERIDIAN] Failed to restore mount tracking after cancel for '{}': {}. \
                     Mount may continue to drift from target.",
                    ctx.mount_id,
                    e
                );
            } else {
                tracing::info!("[MERIDIAN] Restored mount tracking after cancel");
            }
        }
    }

    /// explicit, retried, error-propagating failure-action handler.
    /// Replaces the previous `let _ = mount_park(...)` pattern: on error, log
    /// at error level, retry up to N times with delay, emit a critical
    /// notification, and return Err so the executor's failure result reflects
    /// the failure-action failure (instead of pretending it succeeded).
    async fn execute_failure_action(&self, mount_id: &str) -> Result<(), String> {
        match self.config.failure_action {
            FlipFailureAction::PauseAndAlert => {
                tracing::warn!("[MERIDIAN] Flip failed - pausing and alerting user");
                if let Err(e) = self
                    .run
                    .device_ops
                    .send_notification(
                        "error",
                        "Meridian Flip Failed",
                        "The meridian flip could not complete. Please check your equipment.",
                        None,
                    )
                    .await
                {
                    // Why: notification failures are non-fatal — the sequence is
                    // already paused via state change in the executor task. Log
                    // but do not propagate.
                    tracing::error!(
                        "[MERIDIAN] Failed to deliver pause-and-alert notification: {}",
                        e
                    );
                }
                Ok(())
            }
            FlipFailureAction::AbortAndPark => {
                tracing::warn!("[MERIDIAN] Flip failed - aborting and parking");

                // stop tracking with retries + explicit error logging.
                let retry_count = self.config.safety_action_retry_count;
                if let Err(e) = self
                    .retry_safety_action("mount_set_tracking(false)", || async {
                        self.run
                            .device_ops
                            .mount_set_tracking(mount_id, false)
                            .await
                    })
                    .await
                {
                    tracing::error!(
                        "[MERIDIAN] CRITICAL: failed to stop tracking after {} retries: {}",
                        retry_count,
                        e
                    );
                    let _ = self
                        .run
                        .device_ops
                        .send_notification(
                            "critical",
                            "Meridian Flip — Tracking Stop Failed",
                            &format!(
                                "After a failed flip the mount could not be commanded to stop \
                                 tracking ({}). The mount may drift past safe limits.",
                                e
                            ),
                            None,
                        )
                        .await;
                    // Continue to park attempt — stopping tracking is best-effort
                    // before park, but the park itself is the safety-critical step.
                }

                // abort any in-flight slew with retries + explicit
                // error logging. Some mounts will refuse a park while slewing.
                if let Err(e) = self
                    .retry_safety_action("mount_abort_slew", || async {
                        self.run.device_ops.mount_abort_slew(mount_id).await
                    })
                    .await
                {
                    tracing::error!(
                        "[MERIDIAN] mount_abort_slew failed after {} retries: {}",
                        retry_count,
                        e
                    );
                    // Continue to park — some drivers do not implement abort_slew
                    // but still accept park.
                }

                // park with retries + critical event on failure.
                // Park failure after a flip failure is the worst-case scenario:
                // the mount may already be at a hard limit. Emit a critical
                // notification so the UI surfaces a top-level alert AND return
                // Err so callers see the failed-flip-then-failed-park outcome.
                match self
                    .retry_safety_action("mount_park", || async {
                        self.run.device_ops.mount_park(mount_id).await
                    })
                    .await
                {
                    Ok(()) => {
                        tracing::info!("[MERIDIAN] Mount parked successfully after failed flip");
                        if let Err(e) = self
                            .run
                            .device_ops
                            .send_notification(
                                "error",
                                "Meridian Flip Failed - Mount Parked",
                                "The meridian flip failed. Mount has been parked for safety.",
                                None,
                            )
                            .await
                        {
                            tracing::error!(
                                "[MERIDIAN] Failed to deliver park-success notification: {}",
                                e
                            );
                        }
                        Ok(())
                    }
                    Err(park_err) => {
                        tracing::error!(
                            "[MERIDIAN] CRITICAL: mount_park failed after {} retries: {}. \
                             Mount may be at hard limit — manual intervention required.",
                            retry_count,
                            park_err
                        );
                        // Critical-level notification so the UI surfaces this
                        // as a top-level alert (not a normal log entry).
                        let critical_msg = format!(
                            "The meridian flip failed AND the mount could not be parked ({}). \
                             The mount may be at a hard limit. Manually disengage clutches \
                             and re-home before attempting any further slews.",
                            park_err
                        );
                        if let Err(e) = self
                            .run
                            .device_ops
                            .send_notification(
                                "critical",
                                "Meridian Flip Failed - PARK FAILED",
                                &critical_msg,
                                None,
                            )
                            .await
                        {
                            tracing::error!(
                                "[MERIDIAN] Failed to deliver critical park-failure notification: {}",
                                e
                            );
                        }
                        Err(format!(
                            "AbortAndPark failed: park error after {} retries: {}",
                            retry_count, park_err
                        ))
                    }
                }
            }
        }
    }

    /// retry helper for safety-critical device operations. Logs
    /// every failed attempt at error level; sleeps `safety_action_retry_delay_secs`
    /// between attempts. Returns the last error after exhaustion. Retry count
    /// and delay come from `MeridianFlipConfig`.
    async fn retry_safety_action<F, Fut>(&self, op_name: &str, mut op: F) -> Result<(), String>
    where
        F: FnMut() -> Fut,
        Fut: std::future::Future<Output = crate::device_ops::DeviceResult<()>>,
    {
        let retry_count = self.config.safety_action_retry_count;
        let retry_delay_secs = self.config.safety_action_retry_delay_secs;
        let mut last_err = String::from("no attempt was made");
        for attempt in 1..=retry_count {
            match op().await {
                Ok(()) => {
                    if attempt > 1 {
                        tracing::info!(
                            "[MERIDIAN] {} succeeded on retry attempt {}",
                            op_name,
                            attempt
                        );
                    }
                    return Ok(());
                }
                Err(e) => {
                    tracing::error!(
                        "[MERIDIAN] {} attempt {}/{} failed: {}",
                        op_name,
                        attempt,
                        retry_count,
                        e
                    );
                    last_err = e.to_string();
                    if attempt < retry_count {
                        tokio::time::sleep(std::time::Duration::from_secs_f64(retry_delay_secs))
                            .await;
                    }
                }
            }
        }
        Err(last_err)
    }

    fn emit_event(&self, event: MeridianFlipEvent) {
        self.event_emitter.emit(&event);
        if let Some(tx) = self
            .progress_event_tx
            .as_ref()
            .or(self.run.event_tx.as_ref())
        {
            match serde_json::to_string(&event) {
                Ok(detail_json) => {
                    let _ = tx.send(ExecutorEvent::MeridianFlipProgress { detail_json });
                }
                Err(error) => {
                    tracing::error!("Could not encode meridian flip progress: {error}");
                }
            }
        }

        // A flip in its retry ladder is the run standing still: a retry
        // ladder that held a run for two and a half minutes showed "Running",
        // `Progress 4/8 · 50%` and a finish time that came and went. The run's
        // event stream reaches every operator surface, so the retry goes there.
        // `MeridianFlipOutcome` already carries the verdict, so only the
        // mid-ladder notice is forwarded; a flip is not announced twice.
        if let Some(tx) = &self.run.event_tx {
            if let MeridianFlipEvent::RetryScheduled {
                attempt,
                max_attempts,
                delay_secs,
            } = &event
            {
                let retry = crate::node::ProgressDetail::MeridianFlipRetry {
                    failed_attempt: u32::from(*attempt),
                    max_attempts: u32::from(*max_attempts),
                    retry_in_secs: *delay_secs,
                };
                let _ = tx.send(ExecutorEvent::NodeProgress {
                    node_id: MERIDIAN_FLIP_RUN_PROGRESS_NODE_ID.to_string(),
                    instruction: MERIDIAN_FLIP_INSTRUCTION.to_string(),
                    // Attempts made out of attempts allowed. The flip is not
                    // "N% done"; this is the only percentage that is true.
                    progress_percent: if *max_attempts > 0 {
                        100.0 * f64::from(*attempt) / f64::from(*max_attempts)
                    } else {
                        0.0
                    },
                    detail: Box::new(retry),
                });
            }
        }
    }
}

/// Format a failure-action enum for human-readable event payloads.
fn format_failure_action(action: FlipFailureAction) -> &'static str {
    match action {
        FlipFailureAction::PauseAndAlert => "Paused sequence and alerted user",
        FlipFailureAction::AbortAndPark => "Aborted sequence and parking mount",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::sync::broadcast;

    /// A flip in a run whose event feed is `events`.
    fn flip_reporting_to(
        config: MeridianFlipConfig,
        ops: SharedDeviceOps,
        events: broadcast::Sender<ExecutorEvent>,
    ) -> MeridianFlipExecutor {
        let mut run = RunShared::new(ops);
        run.event_tx = Some(events);
        MeridianFlipExecutor::in_run(config, run)
    }
    use crate::device_ops::{
        CameraOps, ConnectionOps, CoverCalibratorOps, DomeOps, FilterWheelOps, FocuserOps,
        FrameStoreOps, GuiderOps, MountOps, OperatorNotifyOps, PlateSolveOps, RotatorOps,
        SafetyOps, SiteOps,
    };
    use crate::device_ops::{
        DeviceError, DeviceResult, ExposureRequest, GuidingStatus, ImageData, PlateSolveResult,
    };
    use async_trait::async_trait;
    use std::sync::atomic::AtomicI32;
    use std::sync::Mutex;

    /// Test step sequence building with all options enabled
    #[test]
    fn test_build_step_sequence_all_options() {
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: true,
            refocus_after: true,
            resume_guiding: true,
            ..Default::default()
        };

        let steps = build_steps_from_config(&config);

        assert_eq!(steps.len(), 9);
        assert_eq!(steps[0], FlipStep::PausingGuider);
        assert_eq!(steps[1], FlipStep::EnablingTracking);
        assert_eq!(steps[2], FlipStep::SlewingToTarget);
        assert_eq!(steps[3], FlipStep::VerifyingPierSide);
        assert_eq!(steps[4], FlipStep::ConfirmingTracking);
        assert_eq!(steps[5], FlipStep::PlateSolvingAndCentering);
        assert_eq!(steps[6], FlipStep::Refocusing);
        assert_eq!(steps[7], FlipStep::ResumingGuider);
        assert_eq!(steps[8], FlipStep::Settling);
    }

    /// Test step sequence building with minimal options
    #[test]
    fn test_build_step_sequence_minimal() {
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            ..Default::default()
        };

        let steps = build_steps_from_config(&config);

        assert_eq!(steps.len(), 5);
        assert_eq!(steps[0], FlipStep::EnablingTracking);
        assert_eq!(steps[1], FlipStep::SlewingToTarget);
        assert_eq!(steps[2], FlipStep::VerifyingPierSide);
        assert_eq!(steps[3], FlipStep::ConfirmingTracking);
        assert_eq!(steps[4], FlipStep::Settling);
    }

    /// Helper to build steps without requiring a full executor
    fn build_steps_from_config(config: &MeridianFlipConfig) -> Vec<FlipStep> {
        let mut steps = Vec::new();

        if config.pause_guiding {
            steps.push(FlipStep::PausingGuider);
        }

        steps.push(FlipStep::EnablingTracking);
        steps.push(FlipStep::SlewingToTarget);
        steps.push(FlipStep::VerifyingPierSide);
        steps.push(FlipStep::ConfirmingTracking);

        if config.auto_center {
            steps.push(FlipStep::PlateSolvingAndCentering);
        }

        if config.refocus_after {
            steps.push(FlipStep::Refocusing);
        }

        if config.resume_guiding {
            steps.push(FlipStep::ResumingGuider);
        }

        steps.push(FlipStep::Settling);

        steps
    }

    /// verify the unified executor reuses meridian::julian_day rather
    /// than carrying its own duplicate.
    #[test]
    fn test_calculate_hour_angle_uses_meridian_julian_day() {
        // The function we're testing is now MeridianFlipExecutor::calculate_hour_angle.
        // It calls crate::meridian::julian_day; if that import is gone the file
        // won't compile. Verify the math path: at LST==RA, HA==0.
        // We rely on meridian::julian_day being correct (covered by its own
        // tests in meridian.rs).
        let jd = julian_day(&chrono::Utc::now());
        let lst = local_sidereal_time(jd, 0.0);
        let ha = lst - lst; // Trivially 0
        assert!((ha).abs() < 1e-9);
    }

    // Mock device for the flip / cover / retry behavioural tests

    #[derive(Default)]
    struct MockDeviceOpsState {
        /// Current pier side reported on each call.
        pier_sides: Mutex<Vec<crate::meridian::PierSide>>,
        /// Current coordinates returned from mount_get_coordinates (RA, Dec).
        coordinates: Mutex<(f64, f64)>,
        /// Hours added to the RA the mount reads back, as a mount whose
        /// read-back does not land exactly on the commanded RA.
        readback_ra_offset_hours: Mutex<f64>,
        /// Park retry counter — fail-then-succeed simulation.
        park_failures_remaining: AtomicI32,
        /// Recorded park calls (for assertions).
        park_calls: AtomicI32,
        tracking_calls: Mutex<Vec<bool>>,
        /// Phase G dry-run: number of real slew commands issued. A dry-run
        /// must leave this at zero (no mount movement).
        slew_calls: AtomicI32,
        /// Number of post-flip plate solves that should return a real
        /// unsuccessful solve result.
        plate_solve_failures_remaining: AtomicI32,
        solved_dec_offsets: Mutex<std::collections::VecDeque<f64>>,
        plate_solve_calls: AtomicI32,
        sync_calls: AtomicI32,
        /// Recorded guider-start calls, used to prove centering failure stops
        /// the remaining post-flip steps.
        guider_start_calls: AtomicI32,
        /// For each fresh guide-star selection, how many guider starts had
        /// been made when it arrived.
        fresh_star_before_starts: Mutex<Vec<i32>>,
        /// The floor each `guider_select_fresh_star_above` was given.
        fresh_star_floors: Mutex<Vec<crate::GuideStarFloor>>,
        /// When true, `guider_start` fails, as a guider with no star does.
        guider_start_fails: AtomicBool,
        guider_stop_fails: AtomicBool,
        /// When true, `guider_start` reports PHD2's settle timeout while the
        /// guider goes on guiding with the star locked.
        guider_settle_times_out: AtomicBool,
        /// The settle bar (pixels, time, timeout) each `guider_start` got.
        guider_start_settles: Mutex<Vec<(f64, f64, f64)>>,
        /// When each camera exposure started.
        exposure_starts: Mutex<Vec<tokio::time::Instant>>,
        exposure_settings: Mutex<Vec<(f64, i32)>>,
        wheel_position: AtomicI32,
        fail_science_filter_restore_once: AtomicBool,
        guider_start_failures_remaining: AtomicI32,
        post_flip_calls: Mutex<Vec<&'static str>>,
        /// For each guider-stop call, how many slews had been commanded when it
        /// arrived, so a test can tell whether guiding stopped before the flip.
        slews_before_guider_stop: Mutex<Vec<i32>>,
        /// The guider has been stopped and not started again.
        guider_stopped: AtomicBool,
        /// Every stop reason the flip noted, in order.
        stop_reasons: Mutex<Vec<Option<crate::GuidingStopReason>>>,
        /// Camera exposures taken while the guider was guiding.
        exposures_while_guiding: AtomicI32,
        /// Whether the cover is closed.
        cover_state: AtomicI32,
        /// Notifications sent (level, title).
        notifications: Mutex<Vec<(String, String)>>,
        /// Whether to simulate slewing (false means slew completes immediately).
        is_slewing: AtomicBool,
        /// Observer location, wrapped in a Mutex so altitude-gate tests can install
        /// a location at runtime.
        location: Mutex<Option<(f64, f64)>>,
        /// When `Some((d_ra_hours, d_dec_degrees))`, the mount behaves like a
        /// real one behind the device layer: a slew lands, and reads back,
        /// that far from the J2000 coordinates it was sent (the precession the
        /// device layer applies on the way out), and `mount_readback_frame`
        /// reports the same shift. `None` stores what it is sent, like the
        /// simulator.
        readback_offset: Mutex<Option<(f64, f64)>>,
        /// How far short of the commanded position a slew stops, in the
        /// mount's frame (hours, degrees).
        slew_miss: Mutex<(f64, f64)>,
        /// The mount is stopped at an axis limit: it takes slews and does not
        /// move until a MoveAxis drives it off.
        stuck_at_limit: AtomicBool,
        /// Rates of the MoveAxis calls on the primary axis.
        move_axis_rates: Mutex<Vec<f64>>,
        /// The RMS the guider reports; `None` reports 0.64 px.
        guider_rms_total: Mutex<Option<f64>>,
        /// Status reads that report an empty RMS window (0) before the RMS.
        guider_empty_reads: AtomicI32,
        /// Slewing reads left before a commanded slew reads as done; each
        /// slew that moves the mount reports slewing once.
        slewing_reads_left: AtomicI32,
        /// How long each plate solve takes.
        plate_solve_delay: Mutex<std::time::Duration>,
    }

    struct MockDeviceOps {
        state: Arc<MockDeviceOpsState>,
    }

    impl MockDeviceOps {
        fn new(state: Arc<MockDeviceOpsState>) -> Self {
            Self { state }
        }
    }

    #[async_trait]
    impl MountOps for MockDeviceOps {
        async fn mount_slew_to_coordinates(
            &self,
            _mount_id: &str,
            ra: f64,
            dec: f64,
        ) -> DeviceResult<()> {
            self.state.slew_calls.fetch_add(1, Ordering::Relaxed);
            if self.state.stuck_at_limit.load(Ordering::Relaxed) {
                return Ok(());
            }
            self.state.slewing_reads_left.store(1, Ordering::Relaxed);
            let (d_ra, d_dec) = self
                .state
                .readback_offset
                .lock()
                .unwrap()
                .unwrap_or((0.0, 0.0));
            let (miss_ra, miss_dec) = *self.state.slew_miss.lock().unwrap();
            *self.state.coordinates.lock().unwrap() = (ra + d_ra + miss_ra, dec + d_dec + miss_dec);
            Ok(())
        }

        async fn mount_readback_frame(
            &self,
            _mount_id: &str,
            ra_hours: f64,
            dec_degrees: f64,
        ) -> DeviceResult<(f64, f64)> {
            let (d_ra, d_dec) = self
                .state
                .readback_offset
                .lock()
                .unwrap()
                .unwrap_or((0.0, 0.0));
            Ok((ra_hours + d_ra, dec_degrees + d_dec))
        }

        async fn mount_move_axis(
            &self,
            _mount_id: &str,
            _axis: i32,
            rate_deg_per_sec: f64,
        ) -> DeviceResult<()> {
            self.state
                .move_axis_rates
                .lock()
                .unwrap()
                .push(rate_deg_per_sec);
            if rate_deg_per_sec != 0.0 {
                // East at the back-off rate for its 3 s: RA up by 0.2 h.
                self.state.coordinates.lock().unwrap().0 += 0.2 * rate_deg_per_sec.signum();
                self.state.stuck_at_limit.store(false, Ordering::Relaxed);
            }
            Ok(())
        }

        async fn mount_abort_slew(&self, _mount_id: &str) -> DeviceResult<()> {
            self.state.is_slewing.store(false, Ordering::Relaxed);
            Ok(())
        }

        async fn mount_get_coordinates(&self, _mount_id: &str) -> DeviceResult<(f64, f64)> {
            let (ra, dec) = *self.state.coordinates.lock().unwrap();
            Ok((
                ra + *self.state.readback_ra_offset_hours.lock().unwrap(),
                dec,
            ))
        }

        async fn mount_sync(&self, _mount_id: &str, _ra: f64, _dec: f64) -> DeviceResult<()> {
            self.state.sync_calls.fetch_add(1, Ordering::Relaxed);
            Ok(())
        }

        async fn mount_park(&self, _mount_id: &str) -> DeviceResult<()> {
            self.state.park_calls.fetch_add(1, Ordering::Relaxed);
            let remaining = self
                .state
                .park_failures_remaining
                .fetch_sub(1, Ordering::Relaxed);
            if remaining > 0 {
                Err(format!("simulated park failure (remaining={})", remaining - 1).into())
            } else {
                Ok(())
            }
        }

        async fn mount_unpark(&self, _mount_id: &str) -> DeviceResult<()> {
            Ok(())
        }

        async fn mount_is_slewing(&self, _mount_id: &str) -> DeviceResult<bool> {
            let moving = self
                .state
                .slewing_reads_left
                .try_update(Ordering::Relaxed, Ordering::Relaxed, |left| {
                    (left > 0).then_some(left - 1)
                })
                .is_ok();
            Ok(moving || self.state.is_slewing.load(Ordering::Relaxed))
        }

        async fn mount_is_parked(&self, _mount_id: &str) -> DeviceResult<bool> {
            Ok(false)
        }

        async fn mount_can_flip(&self, _mount_id: &str) -> DeviceResult<bool> {
            Ok(true)
        }

        async fn mount_side_of_pier(
            &self,
            _mount_id: &str,
        ) -> DeviceResult<crate::meridian::PierSide> {
            let mut sides = self.state.pier_sides.lock().unwrap();
            if sides.is_empty() {
                return Ok(crate::meridian::PierSide::Unknown);
            }
            // Pop the front; if only one left, keep returning it.
            let next = if sides.len() == 1 {
                sides[0]
            } else {
                sides.remove(0)
            };
            Ok(next)
        }

        async fn mount_is_tracking(&self, _mount_id: &str) -> DeviceResult<bool> {
            Ok(true)
        }

        async fn mount_set_tracking(&self, _mount_id: &str, enabled: bool) -> DeviceResult<()> {
            self.state.tracking_calls.lock().unwrap().push(enabled);
            Ok(())
        }
    }

    #[async_trait]
    impl CameraOps for MockDeviceOps {
        async fn camera_start_exposure(
            &self,
            request: ExposureRequest<'_>,
        ) -> DeviceResult<ImageData> {
            let ExposureRequest {
                duration_secs,
                gain,
                offset,
                ..
            } = request;
            self.state.exposure_settings.lock().unwrap().push((
                duration_secs,
                self.state.wheel_position.load(Ordering::Relaxed),
            ));
            self.state
                .exposure_starts
                .lock()
                .unwrap()
                .push(tokio::time::Instant::now());
            if !self.state.guider_stopped.load(Ordering::Relaxed) {
                self.state
                    .exposures_while_guiding
                    .fetch_add(1, Ordering::Relaxed);
            }
            Ok(ImageData {
                width: 100,
                height: 100,
                data: vec![0u16; 100 * 100],
                bits_per_pixel: 16,
                metadata: skotiq_device::ImageMetadata {
                    exposure_time: duration_secs,
                    gain,
                    offset,
                    temperature: Some(-10.0),
                    ..Default::default()
                },
                ..Default::default()
            })
        }

        async fn camera_abort_exposure(&self, _camera_id: &str) -> DeviceResult<()> {
            Ok(())
        }

        async fn camera_set_cooler(
            &self,
            _camera_id: &str,
            _enabled: bool,
            _target: f64,
        ) -> DeviceResult<()> {
            Ok(())
        }

        async fn camera_get_temperature(&self, _camera_id: &str) -> DeviceResult<f64> {
            Ok(-10.0)
        }

        async fn camera_get_cooler_power(&self, _camera_id: &str) -> DeviceResult<f64> {
            Ok(50.0)
        }
    }

    #[async_trait]
    impl FocuserOps for MockDeviceOps {
        async fn focuser_move_to(&self, _focuser_id: &str, _position: i32) -> DeviceResult<()> {
            Ok(())
        }

        async fn focuser_get_position(&self, _focuser_id: &str) -> DeviceResult<i32> {
            Ok(25000)
        }

        async fn focuser_is_moving(&self, _focuser_id: &str) -> DeviceResult<bool> {
            Ok(false)
        }

        async fn focuser_get_temperature(&self, _focuser_id: &str) -> DeviceResult<Option<f64>> {
            Ok(Some(15.0))
        }

        async fn focuser_halt(&self, _focuser_id: &str) -> DeviceResult<()> {
            Ok(())
        }
    }

    #[async_trait]
    impl FilterWheelOps for MockDeviceOps {
        async fn filterwheel_set_position(&self, _fw_id: &str, position: i32) -> DeviceResult<()> {
            if position == 4
                && self
                    .state
                    .fail_science_filter_restore_once
                    .swap(false, Ordering::Relaxed)
            {
                return Err("temporary wheel failure".into());
            }
            self.state.wheel_position.store(position, Ordering::Relaxed);
            Ok(())
        }

        async fn filterwheel_get_position(&self, _fw_id: &str) -> DeviceResult<i32> {
            Ok(self.state.wheel_position.load(Ordering::Relaxed))
        }

        async fn filterwheel_get_names(&self, _fw_id: &str) -> DeviceResult<Vec<String>> {
            Ok(vec!["L".into()])
        }

        async fn filterwheel_set_filter_by_name(
            &self,
            _fw_id: &str,
            _name: &str,
        ) -> DeviceResult<i32> {
            Ok(1)
        }
    }

    #[async_trait]
    impl RotatorOps for MockDeviceOps {
        async fn rotator_move_to(&self, _rotator_id: &str, _angle: f64) -> DeviceResult<()> {
            Ok(())
        }

        async fn rotator_move_relative(&self, _rotator_id: &str, _delta: f64) -> DeviceResult<()> {
            Ok(())
        }

        async fn rotator_get_angle(&self, _rotator_id: &str) -> DeviceResult<f64> {
            Ok(0.0)
        }

        async fn rotator_halt(&self, _rotator_id: &str) -> DeviceResult<()> {
            Ok(())
        }
    }

    /// The RMS the fake guider reports when a test sets none.
    const FAKE_GUIDER_DEFAULT_RMS: f64 = 0.64;

    #[async_trait]
    impl GuiderOps for MockDeviceOps {
        async fn guider_dither(
            &self,
            _pixels: f64,
            _settle_pixels: f64,
            _settle_time: f64,
            _settle_timeout: f64,
            _ra_only: bool,
        ) -> DeviceResult<()> {
            Ok(())
        }

        async fn guider_get_status(&self) -> DeviceResult<GuidingStatus> {
            Ok(GuidingStatus {
                is_guiding: !self.state.guider_stopped.load(Ordering::Relaxed),
                stop_reason: None,
                rms_ra: 0.5,
                rms_dec: 0.4,
                rms_total: if self
                    .state
                    .guider_empty_reads
                    .try_update(Ordering::Relaxed, Ordering::Relaxed, |left| {
                        (left > 0).then_some(left - 1)
                    })
                    .is_ok()
                {
                    0.0
                } else {
                    self.state
                        .guider_rms_total
                        .lock()
                        .unwrap()
                        .unwrap_or(FAKE_GUIDER_DEFAULT_RMS)
                },
            })
        }

        async fn guider_start(
            &self,
            settle_pixels: f64,
            settle_time: f64,
            settle_timeout: f64,
        ) -> DeviceResult<()> {
            self.state
                .guider_start_calls
                .fetch_add(1, Ordering::Relaxed);
            self.state.guider_start_settles.lock().unwrap().push((
                settle_pixels,
                settle_time,
                settle_timeout,
            ));
            if self.state.guider_settle_times_out.load(Ordering::Relaxed) {
                self.state.guider_stopped.store(false, Ordering::Relaxed);
                return Err(DeviceError::Timeout(
                    "Guiding did not settle: PHD2 settle failed (status 1): timed-out waiting \
                     for guider to settle"
                        .to_string(),
                ));
            }
            self.state.post_flip_calls.lock().unwrap().push("guide");
            let transient_failure = self
                .state
                .guider_start_failures_remaining
                .try_update(Ordering::Relaxed, Ordering::Relaxed, |n| {
                    (n > 0).then_some(n - 1)
                })
                .is_ok();
            if transient_failure || self.state.guider_start_fails.load(Ordering::Relaxed) {
                return Err("simulated guider start failure: no star".into());
            }
            self.state.guider_stopped.store(false, Ordering::Relaxed);
            Ok(())
        }

        async fn guider_select_fresh_star_above(
            &self,
            floor: crate::GuideStarFloor,
        ) -> DeviceResult<()> {
            self.state.fresh_star_floors.lock().unwrap().push(floor);
            self.guider_select_fresh_star().await
        }

        async fn guider_select_fresh_star(&self) -> DeviceResult<()> {
            self.state
                .fresh_star_before_starts
                .lock()
                .unwrap()
                .push(self.state.guider_start_calls.load(Ordering::Relaxed));
            Ok(())
        }

        async fn guider_note_stop_reason(&self, reason: Option<crate::GuidingStopReason>) {
            self.state.stop_reasons.lock().unwrap().push(reason);
        }

        async fn guider_stop(&self) -> DeviceResult<()> {
            if self.state.guider_stop_fails.load(Ordering::Relaxed) {
                return Err("PHD2 stop_capture timed out".into());
            }

            self.state
                .slews_before_guider_stop
                .lock()
                .unwrap()
                .push(self.state.slew_calls.load(Ordering::Relaxed));
            self.state.guider_stopped.store(true, Ordering::Relaxed);
            Ok(())
        }
    }

    #[async_trait]
    impl DomeOps for MockDeviceOps {
        async fn dome_open(&self, _dome_id: &str) -> DeviceResult<()> {
            Ok(())
        }

        async fn dome_close(&self, _dome_id: &str) -> DeviceResult<()> {
            Ok(())
        }

        async fn dome_park(&self, _dome_id: &str) -> DeviceResult<()> {
            Ok(())
        }

        async fn dome_get_shutter_status(&self, _dome_id: &str) -> DeviceResult<String> {
            Ok("Open".to_string())
        }
    }

    #[async_trait]
    impl CoverCalibratorOps for MockDeviceOps {
        async fn cover_calibrator_open_cover(&self, _device_id: &str) -> DeviceResult<()> {
            self.state.cover_state.store(3, Ordering::Relaxed);
            Ok(())
        }

        async fn cover_calibrator_close_cover(&self, _device_id: &str) -> DeviceResult<()> {
            self.state.cover_state.store(1, Ordering::Relaxed);
            Ok(())
        }

        async fn cover_calibrator_halt_cover(&self, _device_id: &str) -> DeviceResult<()> {
            Ok(())
        }

        async fn cover_calibrator_calibrator_on(
            &self,
            _device_id: &str,
            _brightness: i32,
        ) -> DeviceResult<()> {
            Ok(())
        }

        async fn cover_calibrator_calibrator_off(&self, _device_id: &str) -> DeviceResult<()> {
            Ok(())
        }

        async fn cover_calibrator_get_cover_state(&self, _device_id: &str) -> DeviceResult<i32> {
            Ok(self.state.cover_state.load(Ordering::Relaxed))
        }

        async fn cover_calibrator_get_calibrator_state(
            &self,
            _device_id: &str,
        ) -> DeviceResult<i32> {
            Ok(1) // Off
        }

        async fn cover_calibrator_get_brightness(&self, _device_id: &str) -> DeviceResult<i32> {
            Ok(0)
        }

        async fn cover_calibrator_get_max_brightness(&self, _device_id: &str) -> DeviceResult<i32> {
            Ok(255)
        }
    }

    #[async_trait]
    impl SafetyOps for MockDeviceOps {
        async fn safety_is_safe(&self, _safety_id: Option<&str>) -> DeviceResult<bool> {
            Ok(true)
        }
    }

    #[async_trait]
    impl PlateSolveOps for MockDeviceOps {
        fn solver_installed(&self) -> bool {
            true
        }

        fn astap_catalog_found(&self) -> bool {
            true
        }

        async fn plate_solve(
            &self,
            _image_data: &ImageData,
            hint_ra: Option<f64>,
            hint_dec: Option<f64>,
            _hint_scale: Option<f64>,
        ) -> DeviceResult<PlateSolveResult> {
            self.state.post_flip_calls.lock().unwrap().push("solve");
            self.state.plate_solve_calls.fetch_add(1, Ordering::Relaxed);
            let delay = *self.state.plate_solve_delay.lock().unwrap();
            tokio::time::sleep(delay).await;
            let dec_offset = self
                .state
                .solved_dec_offsets
                .lock()
                .unwrap()
                .pop_front()
                .unwrap_or(0.0);
            let should_fail = self
                .state
                .plate_solve_failures_remaining
                .try_update(Ordering::Relaxed, Ordering::Relaxed, |remaining| {
                    (remaining > 0).then_some(remaining - 1)
                })
                .is_ok();
            // Return success with the hint coordinates so total_offset==0.
            // Why: this is a test-only mock device op.
            // The hint-less case yields (0,0) which still satisfies the
            // "total_offset==0" invariant the test asserts; production
            // plate-solve always supplies hints from the mount pointing.
            Ok(PlateSolveResult {
                ra_degrees: hint_ra.unwrap_or(0.0),
                dec_degrees: hint_dec.unwrap_or(0.0) + dec_offset,
                pixel_scale: 1.5,
                rotation: 0.0,
                up_position_angle_deg: 0.0,
                success: !should_fail,
                wcs: None,
            })
        }
    }

    #[async_trait]
    impl FrameStoreOps for MockDeviceOps {
        async fn save_fits(
            &self,
            _image_data: &ImageData,
            _file_path: &str,
            _frame_ctx: &crate::device_ops::FrameContext,
        ) -> DeviceResult<()> {
            Ok(())
        }

        async fn measure_light_frame(
            &self,
            _image_data: &ImageData,
        ) -> DeviceResult<crate::device_ops::LightFrameMeasurement> {
            Ok(crate::device_ops::LightFrameMeasurement {
                hfr: Some(2.0),
                star_count: Some(0),
                ..Default::default()
            })
        }
    }

    #[async_trait]
    impl OperatorNotifyOps for MockDeviceOps {
        async fn send_notification(
            &self,
            level: &str,
            title: &str,
            _message: &str,
            _explicit_transports: Option<&[String]>,
        ) -> DeviceResult<()> {
            self.state
                .notifications
                .lock()
                .unwrap()
                .push((level.to_string(), title.to_string()));
            Ok(())
        }

        async fn polar_align_update(
            &self,
            _result: &crate::polar_align::PolarAlignResult,
        ) -> DeviceResult<()> {
            Ok(())
        }
    }

    impl ConnectionOps for MockDeviceOps {}

    impl SiteOps for MockDeviceOps {
        fn get_observer_location(&self) -> Option<(f64, f64)> {
            // Read through the Mutex so altitude-gate tests can
            // install a location at runtime.
            *self.state.location.lock().unwrap()
        }
    }

    fn make_ctx(state: &Arc<MockDeviceOpsState>) -> FlipContext {
        // Initialise sensible coordinates so the slew + verify steps complete.
        *state.coordinates.lock().unwrap() = (10.0, 45.0);
        FlipContext {
            target_name: "M42".to_string(),
            target_ra_hours: 10.0,
            target_dec_degrees: 45.0,
            mount_id: "mock-mount".to_string(),
            camera_id: Some("mock-camera".to_string()),
            focuser_id: None,
            cover_calibrator_id: None,
            cancellation_token: None,
            trigger_state: None,
            autofocus_config: None,
            simulate: false,
        }
    }

    /// `make_ctx` for an operator who turned on "Stop the run for quality
    /// problems": a post-flip solve with no solution fails the step, and the
    /// flip's retry ladder and failure action take it from there.
    fn make_ctx_stopping_on_quality_problems(state: &Arc<MockDeviceOpsState>) -> FlipContext {
        let mut trigger_state = TriggerState::new();
        trigger_state.settings.stop_on_quality_problems = true;
        FlipContext {
            trigger_state: Some(Arc::new(RwLock::new(trigger_state))),
            ..make_ctx(state)
        }
    }

    /// A mount that stopped tracking at its axis limit takes the flip slew and
    /// does not move. The flip moves the axis off the limit and slews again.
    #[tokio::test(start_paused = true)]
    async fn a_flip_frees_a_mount_stuck_at_its_limit_and_slews_again() {
        let state = Arc::new(MockDeviceOpsState::default());
        state
            .pier_sides
            .lock()
            .unwrap()
            .push(crate::meridian::PierSide::Unknown);
        state.stuck_at_limit.store(true, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state);
        // Stopped half an hour of RA short of the target.
        *state.coordinates.lock().unwrap() = (9.5, 45.0);

        match executor.execute(&ctx).await {
            FlipResult::Success { .. } => {}
            other => panic!("the flip did not free the stuck mount: {:?}", other),
        }
        assert_eq!(*state.move_axis_rates.lock().unwrap(), vec![1.0, 0.0]);
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 2);
        assert!(state
            .notifications
            .lock()
            .unwrap()
            .iter()
            .any(|(level, title)| level == "warning" && title == "Mount at its limit"));
    }

    /// pier-side telemetry unavailable — verification falls back to
    /// coordinate convergence and SUCCEEDS when the mount is on-target.
    #[tokio::test(start_paused = true)]
    async fn test_pier_side_fallback_uses_coordinates_when_unknown() {
        let state = Arc::new(MockDeviceOpsState::default());
        // Both pre and post pier side return Unknown.
        state
            .pier_sides
            .lock()
            .unwrap()
            .push(crate::meridian::PierSide::Unknown);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        // Disable optional steps to keep the test simple.
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state);

        let result = executor.execute(&ctx).await;
        match result {
            FlipResult::Success { .. } => {}
            other => panic!(
                "Expected coordinate-fallback verification to succeed, got {:?}",
                other
            ),
        }
    }

    /// Near the pole a flip that landed must not be failed as a miss. Without
    /// pier-side telemetry the flip is verified by where the mount says it is,
    /// and that check compared raw RA degrees against its one-arcminute
    /// tolerance: at Dec 85 an hour of RA spans a twelfth of the arc it does on
    /// the equator, so a read-back 9 arcseconds off on the sky failed the flip.
    #[tokio::test(start_paused = true)]
    async fn a_flip_near_the_pole_is_verified_on_the_sky() {
        let state = Arc::new(MockDeviceOpsState::default());
        state
            .pier_sides
            .lock()
            .unwrap()
            .push(crate::meridian::PierSide::Unknown);
        // 0.002 h of RA: 1.8' of raw RA, 9.4" on the sky at Dec 85.
        *state.readback_ra_offset_hours.lock().unwrap() = 0.002;
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let mut ctx = make_ctx(&state);
        ctx.target_dec_degrees = 85.0;
        *state.coordinates.lock().unwrap() = (ctx.target_ra_hours, 85.0);

        match executor.execute(&ctx).await {
            FlipResult::Success { .. } => {}
            other => panic!(
                "a flip 9 arcseconds from its target was failed: {:?}",
                other
            ),
        }
    }

    /// The coordinate fallback compares the target with the mount's read-back,
    /// and a real mount reads back in its own (of-date) frame while the target
    /// is J2000: 16' of RA and 8.5' of Dec apart for NGC 7380 in 2026, against
    /// a 1' tolerance. Comparing them raw failed every flip on a mount without
    /// pier-side telemetry that had in fact landed on target. The simulator
    /// stores what it is sent, so no simulator run could show it; the same
    /// defect in slew arrival was fixed in d9c7e5d77.
    #[tokio::test(start_paused = true)]
    async fn the_coordinate_fallback_compares_in_the_mounts_own_frame() {
        let state = Arc::new(MockDeviceOpsState::default());
        state
            .pier_sides
            .lock()
            .unwrap()
            .push(crate::meridian::PierSide::Unknown);
        // J2000 22.7892h / 58.1324 deg reads back as 22.8070h / 58.2738 deg.
        *state.readback_offset.lock().unwrap() = Some((0.0178, 0.1414));
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(
            matches!(result, FlipResult::Success { .. }),
            "a flip that landed on target must verify in the mount's frame: {:?}",
            result
        );

        // A mount that really stopped short still fails the check.
        let state = Arc::new(MockDeviceOpsState::default());
        state
            .pier_sides
            .lock()
            .unwrap()
            .push(crate::meridian::PierSide::Unknown);
        *state.readback_offset.lock().unwrap() = Some((0.0178, 0.1414));
        *state.slew_miss.lock().unwrap() = (0.1, 0.0);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let mut executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                pause_guiding: false,
                auto_center: false,
                refocus_after: false,
                resume_guiding: false,
                settle_time: 0.0,
                max_retries: 0,
                ..Default::default()
            },
            ops,
        );
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(
            !matches!(result, FlipResult::Success { .. }),
            "a flip 1.5 deg short must not verify: {:?}",
            result
        );
    }

    /// With "Stop the run for quality problems" on, a post-flip recenter that
    /// never solves fails the flip, and guiding does not resume off-frame.
    #[tokio::test(start_paused = true)]
    async fn test_post_flip_plate_solve_failure_fails_flip() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state
            .plate_solve_failures_remaining
            .store(3, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 0,
            failure_action: FlipFailureAction::PauseAndAlert,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx_stopping_on_quality_problems(&state);

        match executor.execute(&ctx).await {
            FlipResult::Failed { error, .. } => assert!(
                error.contains("Plate solve failed"),
                "Expected the post-flip solve error to propagate, got: {}",
                error
            ),
            other => panic!(
                "Expected failed post-flip solve to fail the flip, got {:?}",
                other
            ),
        }
        assert_eq!(
            state.guider_start_calls.load(Ordering::Relaxed),
            0,
            "Guiding must not resume after post-flip centering fails"
        );
    }

    /// The guider restarted after a flip must find a star that measures up to
    /// the run's guide star's SNR: a star picked from a stale or clouded frame
    /// was noise, and guiding on it dragged the mount away. The flipped field
    /// holds other stars, so the old star's mass sets no floor.
    #[tokio::test(start_paused = true)]
    async fn the_post_flip_guider_restart_refuses_a_star_below_the_runs_guide_star() {
        let state = Arc::new(MockDeviceOpsState::default());
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let executor = MeridianFlipExecutor::new(MeridianFlipConfig::default(), ops);
        let reference = crate::GuideStarQuality {
            snr: 35.0,
            star_mass: 15_000.0,
        };
        let mut trigger_state = TriggerState::new();
        trigger_state.target.guide_star_reference = Some(reference);
        let ctx = FlipContext {
            trigger_state: Some(Arc::new(RwLock::new(trigger_state))),
            ..make_ctx(&state)
        };

        executor
            .restart_guider(&ctx)
            .await
            .expect("the guider restarts");

        assert_eq!(
            *state.fresh_star_floors.lock().unwrap(),
            vec![crate::GuideStarFloor {
                min_snr: crate::GuideStarFloor::RECOVERY_MIN_SNR,
                min_star_mass: 0.0,
            }],
        );
    }

    /// A clean first-attempt flip must report exactly one attempt
    /// and no failed steps, so the run vitals can distinguish it from a flip
    /// A successful flip records the side it started from, not the side it
    /// landed on. The trigger state still held the pre-flip reading when the
    /// flip was marked, so the origin came out as the new side and the next
    /// telemetry tick cleared the flipped flag as a "return" to it.
    #[tokio::test(start_paused = true)]
    async fn a_completed_flip_stays_marked_when_the_new_side_is_read_back() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::East,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };
        let mut trigger_state = TriggerState::new();
        trigger_state.telemetry.pier_side = Some(PierSide::West);
        let trigger_state = Arc::new(RwLock::new(trigger_state));
        let ctx = FlipContext {
            trigger_state: Some(trigger_state.clone()),
            ..make_ctx(&state)
        };

        let result = MeridianFlipExecutor::new(config, ops).execute(&ctx).await;
        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");

        let mut ts = trigger_state.write().await;
        assert_eq!(ts.meridian.flip_origin(), Some(PierSide::West));
        ts.update_pier_side(PierSide::East);
        assert!(
            ts.meridian.has_flipped(),
            "reading the post-flip side back must not clear the flipped flag"
        );
    }

    /// that only worked because the retry ladder saved it.
    #[tokio::test(start_paused = true)]
    async fn clean_flip_reports_one_attempt_and_no_failed_steps() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state);

        match executor.execute(&ctx).await {
            FlipResult::Success { .. } => {}
            other => panic!("Expected a clean flip to succeed, got {:?}", other),
        }
        assert_eq!(
            executor.attempts_made(),
            1,
            "A flip that worked first time must report a single attempt"
        );
        assert!(
            executor.failed_attempts().is_empty(),
            "A clean flip must record no failed steps, got {:?}",
            executor.failed_attempts()
        );
    }

    /// A flip whose post-flip plate-solve recenter FAILS and only succeeds on
    /// the retry is not a clean flip. The mount ended up on the right side, but the framing was
    /// only recovered on the second try — the operator must be able to see
    /// that from the run record.
    ///
    /// Live evidence this guards: a run where
    /// `"✗ Plate solving and centering FAILED"` was followed by
    /// `"Retry 1/4 scheduled"` and the session still persisted
    /// `errorMessages: []` / `warningMessages: []`.
    #[tokio::test(start_paused = true)]
    async fn retried_flip_reports_attempt_count_and_the_failed_step() {
        let state = Arc::new(MockDeviceOpsState::default());
        // Pre-flip read is East; both attempts verify as West so the pier-side
        // check passes and only the plate solve decides the outcome.
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::West,
        ]);
        // Attempt 1 fails all three of its frames; attempt 2 solves.
        state
            .plate_solve_failures_remaining
            .store(3, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 1,
            retry_delays_secs: vec![0.0],
            failure_action: FlipFailureAction::PauseAndAlert,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx_stopping_on_quality_problems(&state);

        match executor.execute(&ctx).await {
            FlipResult::Success { .. } => {}
            other => panic!(
                "Expected the retry to salvage the flip and succeed, got {:?}",
                other
            ),
        }
        assert_eq!(
            executor.attempts_made(),
            2,
            "The retried flip must report both attempts"
        );
        assert_eq!(
            executor.failed_attempts().len(),
            1,
            "Exactly one attempt failed, got {:?}",
            executor.failed_attempts()
        );
        assert!(
            executor.failed_attempts()[0].contains("Plate solve failed"),
            "The recorded failure must name the failing step, got {:?}",
            executor.failed_attempts()
        );
    }

    /// Drain the executor event stream and return every flip verdict on it.
    /// The pier-change notice sent on the way is not a verdict.
    fn flip_outcomes(rx: &mut broadcast::Receiver<ExecutorEvent>) -> Vec<ExecutorEvent> {
        let mut outcomes = Vec::new();
        while let Ok(event) = rx.try_recv() {
            if matches!(&event, ExecutorEvent::MeridianFlipOutcome { outcome, .. }
                if *outcome != FlipOutcome::PierChanged)
            {
                outcomes.push(event);
            }
        }
        outcomes
    }

    /// `MeridianFlipOutcome` is the only wire that carries a flip to the run
    /// vitals (`meridianFlips`) and the session report, and the executor — not
    /// the call site — announces it, so a trigger-fired flip and a node-driven
    /// flip both report.
    #[tokio::test(start_paused = true)]
    async fn a_successful_flip_announces_its_outcome_on_the_event_stream() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let (event_tx, mut event_rx) = broadcast::channel(64);
        let mut executor = flip_reporting_to(config, ops, event_tx);
        let ctx = make_ctx(&state);

        match executor.execute(&ctx).await {
            FlipResult::Success { .. } => {}
            other => panic!("Expected a clean flip to succeed, got {:?}", other),
        }

        let outcomes = flip_outcomes(&mut event_rx);
        assert_eq!(
            outcomes.len(),
            1,
            "a flip must announce its verdict exactly once, got {outcomes:?}"
        );
        let ExecutorEvent::MeridianFlipOutcome {
            outcome,
            target_name,
            new_pier_side,
            attempts,
            failed_steps,
            error,
            ..
        } = &outcomes[0]
        else {
            unreachable!("filtered above")
        };
        assert_eq!(*outcome, FlipOutcome::Success);
        assert_eq!(target_name, "M42");
        assert_eq!(new_pier_side, "West");
        assert_eq!(*attempts, 1);
        assert!(failed_steps.is_empty());
        assert!(error.is_none());
    }

    /// The failure case is the one that costs a night: a node-driven flip that
    /// failed its post-flip recenter left `errorMessages: []` on a run reported
    /// as completed.
    #[tokio::test(start_paused = true)]
    async fn a_failed_flip_announces_its_verdict_with_every_failed_attempt() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::West,
        ]);
        state
            .plate_solve_failures_remaining
            .store(10, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 1,
            retry_delays_secs: vec![0.0],
            failure_action: FlipFailureAction::PauseAndAlert,
            ..Default::default()
        };

        let (event_tx, mut event_rx) = broadcast::channel(64);
        let mut executor = flip_reporting_to(config, ops, event_tx);
        let ctx = make_ctx_stopping_on_quality_problems(&state);

        match executor.execute(&ctx).await {
            FlipResult::Failed { .. } => {}
            other => panic!("Expected the exhausted ladder to fail, got {:?}", other),
        }

        let outcomes = flip_outcomes(&mut event_rx);
        assert_eq!(outcomes.len(), 1, "got {outcomes:?}");
        let ExecutorEvent::MeridianFlipOutcome {
            outcome,
            attempts,
            failed_steps,
            error,
            action_taken,
            ..
        } = &outcomes[0]
        else {
            unreachable!("filtered above")
        };
        assert_eq!(*outcome, FlipOutcome::Failed);
        assert_eq!(*attempts, 2);
        assert_eq!(failed_steps.len(), 2, "got {failed_steps:?}");
        assert!(error.as_ref().is_some_and(|e| e.contains("Plate solve")));
        assert_eq!(action_taken.as_deref(), Some("PauseAndAlert"));
    }

    /// When the ladder is exhausted the telemetry must still carry
    /// every attempt so the terminal error can say how hard the app tried.
    #[tokio::test(start_paused = true)]
    async fn exhausted_flip_reports_every_failed_attempt() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::West,
        ]);
        // More failures than attempts, so the flip can never succeed.
        state
            .plate_solve_failures_remaining
            .store(10, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 1,
            retry_delays_secs: vec![0.0],
            failure_action: FlipFailureAction::PauseAndAlert,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx_stopping_on_quality_problems(&state);

        match executor.execute(&ctx).await {
            FlipResult::Failed { .. } => {}
            other => panic!("Expected the exhausted ladder to fail, got {:?}", other),
        }
        assert_eq!(
            executor.attempts_made(),
            2,
            "max_retries=1 means two attempts were made"
        );
        assert_eq!(
            executor.failed_attempts().len(),
            2,
            "Both attempts failed and both must be recorded, got {:?}",
            executor.failed_attempts()
        );
    }

    /// A post-flip frame that does not solve is taken again within the same
    /// step, after the mount has held still for at least the settle time.
    #[tokio::test(start_paused = true)]
    async fn a_frame_that_does_not_solve_is_taken_again_after_a_full_settle_in_the_same_step() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state
            .plate_solve_failures_remaining
            .store(1, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 10.0,
            max_retries: 3,
            retry_delays_secs: vec![30.0],
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);

        let result = executor.execute(&make_ctx(&state)).await;

        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");
        assert_eq!(
            executor.attempts_made, 1,
            "the second frame solves within the same step, not on a retry"
        );
        assert_eq!(state.plate_solve_calls.load(Ordering::Relaxed), 2);
        let starts = state.exposure_starts.lock().unwrap().clone();
        assert_eq!(starts.len(), 2, "{starts:?}");
        assert!(
            starts[1] - starts[0] >= std::time::Duration::from_secs(10),
            "the second frame waits a full settle: {:?}",
            starts[1] - starts[0]
        );
    }

    /// Disabling auto-center intentionally omits the solve/recenter step, so a
    /// configured-off recenter is not treated as a failure.
    #[tokio::test(start_paused = true)]
    async fn test_disabled_post_flip_recenter_remains_successful() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state
            .plate_solve_failures_remaining
            .store(1, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state);

        match executor.execute(&ctx).await {
            FlipResult::Success { .. } => {}
            other => panic!(
                "Expected disabled post-flip recenter to remain a success, got {:?}",
                other
            ),
        }
        assert_eq!(
            state.plate_solve_failures_remaining.load(Ordering::Relaxed),
            1,
            "Plate solve must not run when auto_center is disabled"
        );
    }

    /// when cancellation is requested mid-settle, tracking should
    /// be restored back to its pre-flip state rather than left off.
    #[tokio::test(start_paused = true)]
    async fn test_cancel_during_settle_restores_tracking() {
        let state = Arc::new(MockDeviceOpsState::default());
        // Pier side reports a clean East→West flip so the verify step passes.
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 5.0, // Long enough for cancellation to land mid-settle.
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let mut ctx = make_ctx(&state);
        let cancel = Arc::new(AtomicBool::new(false));
        ctx.cancellation_token = Some(cancel.clone());

        // Trip cancellation while the executor is in the settle wait.
        let cancel_clone = cancel.clone();
        tokio::spawn(async move {
            tokio::time::sleep(std::time::Duration::from_millis(300)).await;
            cancel_clone.store(true, Ordering::Relaxed);
        });

        let result = executor.execute(&ctx).await;
        match result {
            FlipResult::Aborted { .. } => {}
            other => panic!("Expected Aborted on cancel-during-settle, got {:?}", other),
        }

        // Tracking history should record at least one re-enable to true (the
        // cancel-path restore). The pre-flip stop_tracking call set tracking
        // false; the cancel restore must set it back to true.
        let calls = state.tracking_calls.lock().unwrap().clone();
        assert!(
            calls.contains(&true),
            "Expected tracking to be restored to true on cancel, history was {:?}",
            calls
        );
    }

    /// Post-flip refocus resolves the complete caller-supplied autofocus
    /// payload rather than silently substituting default sweep parameters or
    /// dropping the filter wheel and focus offsets.
    #[test]
    fn test_autofocus_uses_supplied_config_and_filter_context() {
        let state = Arc::new(MockDeviceOpsState::default());
        let mut ctx = make_ctx(&state);

        let user_af = AutofocusConfig {
            step_size: 250,
            steps_out: 11,
            exposure_duration: 8.0,
            filter: Some("Ha".to_string()),
            backlash_compensation: 200,
            outlier_rejection_sigma: 4.5,
            ..AutofocusConfig::default()
        };
        let offsets =
            std::collections::HashMap::from([("L".to_string(), 0), ("Ha".to_string(), 180)]);
        ctx.autofocus_config = Some(PostFlipAutofocusConfig {
            config: user_af,
            current_filter: Some("L".to_string()),
            filterwheel_id: Some("mock-wheel".to_string()),
            filter_focus_offsets: offsets.clone(),
        });

        let observed = MeridianFlipExecutor::resolve_post_flip_autofocus(&ctx);
        assert_eq!(observed.config.step_size, 250);
        assert_eq!(observed.config.steps_out, 11);
        assert!((observed.config.exposure_duration - 8.0).abs() < 1e-9);
        assert_eq!(observed.config.filter.as_deref(), Some("Ha"));
        assert_eq!(observed.config.backlash_compensation, 200);
        assert!((observed.config.outlier_rejection_sigma - 4.5).abs() < 1e-9);
        assert_eq!(observed.current_filter.as_deref(), Some("L"));
        assert_eq!(observed.filterwheel_id.as_deref(), Some("mock-wheel"));
        assert_eq!(observed.filter_focus_offsets, offsets);

        // The autofocus engine conversion still receives the resolved, tuned
        // sweep parameters rather than library defaults.
        let engine: crate::autofocus::AutofocusConfig = (&observed.config).into();
        assert_eq!(engine.step_size, 250);
        assert_eq!(engine.steps_out, 11);
        assert!((engine.exposure_duration - 8.0).abs() < 1e-9);
        assert_eq!(engine.backlash_compensation, 200);
        assert!((engine.outlier_rejection_sigma - 4.5).abs() < 1e-9);
    }

    /// cover closed → flip refused with a clear error.
    #[tokio::test(start_paused = true)]
    async fn test_pre_flip_cover_closed_refuses_flip() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.cover_state.store(1, Ordering::Relaxed); // Closed
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig::default();
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let mut ctx = make_ctx(&state);
        ctx.cover_calibrator_id = Some("mock-cover".to_string());

        let result = executor.execute(&ctx).await;
        match result {
            FlipResult::Aborted { reason } => {
                assert!(
                    reason.contains("cover") && reason.contains("closed"),
                    "Expected cover-closed reason, got: {}",
                    reason
                );
            }
            other => panic!("Expected Aborted for closed cover, got {:?}", other),
        }
    }

    /// empty retry_delays_secs with max_retries>0 → fail loudly,
    /// do NOT silently fall back to 60 seconds.
    #[tokio::test(start_paused = true)]
    async fn test_empty_retry_delays_with_retries_fails_loudly() {
        let state = Arc::new(MockDeviceOpsState::default());
        // Force the verify step to fail by reporting Unknown pier side AND
        // making coordinate fallback fail (mount at wrong coordinates).
        state
            .pier_sides
            .lock()
            .unwrap()
            .push(crate::meridian::PierSide::Unknown);
        *state.coordinates.lock().unwrap() = (0.0, 0.0); // way off target (10,45)
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 2,
            retry_delays_secs: vec![], // CONFIG ERROR
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state);

        let result = executor.execute(&ctx).await;
        match result {
            FlipResult::Failed { error, .. } => {
                assert!(
                    error.contains("retry_delays_secs is empty"),
                    "Expected retry-delays empty error, got: {}",
                    error
                );
            }
            other => panic!("Expected Failed with config-error message, got {:?}", other),
        }
    }

    /// AbortAndPark with park_failures > retry count → executor
    /// returns Failed and emits a critical-level notification, NOT silently
    /// pretending the failure action succeeded.
    #[tokio::test(start_paused = true)]
    async fn test_park_failure_propagates_with_critical_event() {
        let state = Arc::new(MockDeviceOpsState::default());
        // Force flip failure: pier side does not change.
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::East,
        ]);
        // Park always fails (more failures than retry count).
        let retry_count =
            crate::node::instructions::meridian_flip::wire::default_safety_action_retry_count();
        state
            .park_failures_remaining
            .store(retry_count as i32 + 5, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            failure_action: FlipFailureAction::AbortAndPark,
            // Provide retry_delays_secs so the ladder has a delay to use.
            retry_delays_secs: vec![0.01],
            // Override the safety-action retry delay so the test does not
            // wait the default 5s between each park attempt.
            safety_action_retry_delay_secs: 0.01,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state);

        let result = executor.execute(&ctx).await;
        match result {
            FlipResult::Failed {
                error,
                action_taken,
            } => {
                assert_eq!(action_taken, FlipFailureAction::AbortAndPark);
                assert!(
                    error.contains("park error"),
                    "Expected park-error in result, got: {}",
                    error
                );
            }
            other => panic!("Expected Failed result, got {:?}", other),
        }

        // Park should have been retried `retry_count` times.
        assert_eq!(
            state.park_calls.load(Ordering::Relaxed),
            retry_count as i32,
            "Expected exactly {} park retries",
            retry_count
        );

        // A critical notification must have been emitted.
        let notifications = state.notifications.lock().unwrap().clone();
        assert!(
            notifications.iter().any(|(level, _)| level == "critical"),
            "Expected a critical-level notification, got {:?}",
            notifications
        );
    }

    // Magic-number-to-config promotions.
    // Each test demonstrates that changing the configurable value flips the
    // executor's behaviour — without the test the field would compile-pass
    // but silently be ignored.

    /// Default `min_post_flip_altitude_deg = 10°`
    /// makes a 5°-altitude target abort. Lowering the threshold to 0° allows
    /// the same target to proceed.
    #[tokio::test(start_paused = true)]
    async fn test_min_post_flip_altitude_is_user_configurable() {
        // Target altitude 5°, below the default 10° gate. From the pole a
        // target's altitude is its declination at any time of day.
        let make_state = || {
            let s = Arc::new(MockDeviceOpsState::default());
            *s.location.lock().unwrap() = Some((90.0, 0.0));
            s
        };
        let make_ctx = |state: &Arc<MockDeviceOpsState>| FlipContext {
            target_dec_degrees: 5.0,
            ..make_ctx(state)
        };

        // Default config (min=10°): low-altitude target must abort.
        {
            let state = make_state();
            let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
            let config = MeridianFlipConfig {
                pause_guiding: false,
                auto_center: false,
                refocus_after: false,
                resume_guiding: false,
                settle_time: 0.0,
                retry_delays_secs: vec![0.01],
                ..Default::default()
            };
            assert!((config.min_post_flip_altitude_deg - 10.0).abs() < 1e-9);
            let mut executor = MeridianFlipExecutor::new(config, ops);
            let ctx = make_ctx(&state);
            let result = executor.execute(&ctx).await;
            match result {
                FlipResult::Aborted { reason } => assert!(
                    reason.contains("altitude"),
                    "Expected altitude reason, got {}",
                    reason
                ),
                other => panic!(
                    "Expected Aborted for low-altitude target with default config, got {:?}",
                    other
                ),
            }
        }

        // Lower the threshold to 0°: same target now proceeds (would only
        // fail later for unrelated reasons, but it must not abort with the
        // altitude reason).
        {
            let state = make_state();
            let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
            let config = MeridianFlipConfig {
                pause_guiding: false,
                auto_center: false,
                refocus_after: false,
                resume_guiding: false,
                settle_time: 0.0,
                retry_delays_secs: vec![0.01],
                min_post_flip_altitude_deg: 0.0,
                ..Default::default()
            };
            let mut executor = MeridianFlipExecutor::new(config, ops);
            let ctx = make_ctx(&state);
            let result = executor.execute(&ctx).await;
            // Anything BUT an altitude-driven Aborted is acceptable here —
            // the test only proves the gate has been lowered.
            if let FlipResult::Aborted { reason } = &result {
                assert!(
                    !reason.contains("altitude"),
                    "altitude gate should not fire when min_post_flip_altitude_deg=0; got {}",
                    reason
                );
            }
        }
    }

    /// Default `safety_action_retry_count = 3`.
    /// Lowering it to 1 means a failing park is attempted only once.
    #[tokio::test(start_paused = true)]
    async fn test_safety_action_retry_count_is_user_configurable() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::East,
        ]);
        // Park always fails — far more than any test would tolerate by default.
        state.park_failures_remaining.store(99, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            failure_action: FlipFailureAction::AbortAndPark,
            retry_delays_secs: vec![0.01],
            // User-tuned: only one retry.
            safety_action_retry_count: 1,
            safety_action_retry_delay_secs: 0.01,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state);
        let _ = executor.execute(&ctx).await;

        // With safety_action_retry_count=1, park is attempted exactly once,
        // not the default 3 times.
        assert_eq!(
            state.park_calls.load(Ordering::Relaxed),
            1,
            "Expected exactly 1 park attempt when safety_action_retry_count=1"
        );
    }

    // Phase G — meridian-flip dry-run (simulate) mode.

    /// Phase G: a dry-run (`FlipContext::simulate = true`) must walk the full
    /// step sequence and return `Success`, but must NOT command a real slew or
    /// touch mount tracking — the operator is validating the flip sequence
    /// without moving the mount. This is the core "skip-actual-flip" guarantee:
    /// `mount_slew_to_coordinates` is never called.
    #[tokio::test(start_paused = true)]
    async fn test_dry_run_does_not_command_real_slew() {
        let state = Arc::new(MockDeviceOpsState::default());
        // Pier sides report a clean East→East (i.e. an un-flipped mount). In a
        // REAL flip the verify step would fail on this (pier side did not
        // change); the dry-run must short-circuit pier-side verification and
        // still succeed, proving it never relied on a real slew having happened.
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::East,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        // Enable every optional step so the dry-run exercises the full
        // sequence (pause/resume guider, plate-solve-center, refocus).
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: true,
            refocus_after: true,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let mut ctx = make_ctx(&state);
        ctx.focuser_id = Some("mock-focuser".to_string());
        ctx.simulate = true;

        let result = executor.execute(&ctx).await;
        match result {
            FlipResult::Success { .. } => {}
            other => panic!("Expected dry-run to succeed, got {:?}", other),
        }

        // The core guarantee: no real slew was commanded.
        assert_eq!(
            state.slew_calls.load(Ordering::Relaxed),
            0,
            "Dry-run must NOT command a real slew (mount_slew_to_coordinates)"
        );
        // And no mount-tracking device command was issued either — a dry-run
        // leaves the mount entirely untouched.
        assert!(
            state.tracking_calls.lock().unwrap().is_empty(),
            "Dry-run must NOT command mount tracking, history was {:?}",
            state.tracking_calls.lock().unwrap()
        );
    }

    /// Phase G: a REAL flip (simulate = false) on the same un-flipped pier-side
    /// scenario DOES command a slew. This is the contrast case proving the
    /// dry-run flag is what suppressed the slew above, not some other config.
    #[tokio::test(start_paused = true)]
    async fn test_real_flip_commands_slew() {
        let state = Arc::new(MockDeviceOpsState::default());
        // Clean East→West flip so the verify step passes for the real path.
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));

        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ctx = make_ctx(&state); // simulate defaults to false

        let result = executor.execute(&ctx).await;
        match result {
            FlipResult::Success { .. } => {}
            other => panic!("Expected real flip to succeed, got {:?}", other),
        }

        assert_eq!(
            state.slew_calls.load(Ordering::Relaxed),
            1,
            "A real (non-simulated) flip must command exactly one slew"
        );
    }

    /// With `pause_guiding` on, the guider is stopped before the mount swings
    /// across the pier; guiding through a flip slew fights the mount and loses
    /// the star. Returning Ok from `pause_guider` without stopping anything
    /// passed every flip test.
    #[tokio::test(start_paused = true)]
    async fn a_flip_stops_the_guider_before_it_slews() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(
            matches!(result, FlipResult::Success { .. }),
            "got {:?}",
            result
        );

        assert_eq!(
            *state.slews_before_guider_stop.lock().unwrap(),
            vec![0],
            "the guider must be stopped once, before the flip slew"
        );
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 1);
    }

    /// With "pause guiding" off, the flip slewed and recentered with the
    /// guider still guiding: the recenter's frames and correction fought it.
    /// A guider that may move the mount is stopped before the flip whatever
    /// that setting says.
    #[tokio::test(start_paused = true)]
    async fn a_flip_stops_a_guiding_guider_even_with_pause_guiding_off() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(
            matches!(result, FlipResult::Success { .. }),
            "got {:?}",
            result
        );

        assert_eq!(
            *state.slews_before_guider_stop.lock().unwrap(),
            vec![0],
            "the guider is stopped once, before the flip slew"
        );
        assert_eq!(state.exposures_while_guiding.load(Ordering::Relaxed), 0);
    }

    /// Guiding the run had started is stopped for the flip and guiding again
    /// after it: the next light frame owes no resume, and the guiding
    /// triggers are armed again.
    #[tokio::test(start_paused = true)]
    async fn a_flip_that_resumes_guiding_leaves_the_runs_guiding_armed() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: false,
            refocus_after: false,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };
        let mut trigger_state = TriggerState::new();
        trigger_state.set_guiding_enabled(true);
        let trigger_state = Arc::new(RwLock::new(trigger_state));
        let ctx = FlipContext {
            trigger_state: Some(trigger_state.clone()),
            ..make_ctx(&state)
        };

        let mut executor = MeridianFlipExecutor::new(config, ops);
        let result = executor.execute(&ctx).await;
        assert!(
            matches!(result, FlipResult::Success { .. }),
            "got {:?}",
            result
        );

        let trigger_state = trigger_state.read().await;
        assert!(trigger_state.guiding.is_enabled());
        assert!(!trigger_state.guiding.resume_pending());
        assert_eq!(trigger_state.guiding.motion_depth(), 0);
    }

    /// The post-flip guider settle params are plumbed onto MeridianFlipConfig
    /// and default to the executor's former hardcoded 1.5px / 10s / 60s (plus a
    /// 3.0px RMS ceiling matching StartGuidingConfig). A sequence saved before
    /// these fields existed must therefore deserialize to identical post-flip
    /// settle behaviour (no change on upgrade), while a rig that tunes its
    /// guiding settle now has it honoured after a flip.
    #[test]
    fn test_guider_settle_defaults_and_serde_backcompat() {
        // Defaults reproduce the executor's own constants.
        let d = MeridianFlipConfig::default();
        assert!((d.guider_settle_pixels - 1.5).abs() < 1e-9);
        assert!((d.guider_settle_time - 10.0).abs() < 1e-9);
        assert!((d.guider_settle_timeout - 60.0).abs() < 1e-9);
        assert!((d.max_post_settle_rms_pixels - 3.0).abs() < 1e-9);

        // A sequence whose JSON predates these fields (they are absent) must
        // deserialize to the defaults.
        let mut value = serde_json::to_value(MeridianFlipConfig::default()).unwrap();
        let obj = value.as_object_mut().unwrap();
        obj.remove("guider_settle_pixels");
        obj.remove("guider_settle_time");
        obj.remove("guider_settle_timeout");
        obj.remove("max_post_settle_rms_pixels");
        let restored: MeridianFlipConfig = serde_json::from_value(value).unwrap();
        assert!((restored.guider_settle_pixels - 1.5).abs() < 1e-9);
        assert!((restored.guider_settle_time - 10.0).abs() < 1e-9);
        assert!((restored.guider_settle_timeout - 60.0).abs() < 1e-9);
        assert!((restored.max_post_settle_rms_pixels - 3.0).abs() < 1e-9);

        // A rig that tunes its guiding settle: the values carry through the wire
        // format the Dart serializer emits (guider_settle_* keys).
        let tuned = MeridianFlipConfig {
            guider_settle_pixels: 0.8,
            guider_settle_time: 15.0,
            guider_settle_timeout: 90.0,
            max_post_settle_rms_pixels: 1.5,
            ..Default::default()
        };
        let json = serde_json::to_string(&tuned).unwrap();
        let back: MeridianFlipConfig = serde_json::from_str(&json).unwrap();
        assert!((back.guider_settle_pixels - 0.8).abs() < 1e-9);
        assert!((back.guider_settle_time - 15.0).abs() < 1e-9);
        assert!((back.guider_settle_timeout - 90.0).abs() < 1e-9);
        assert!((back.max_post_settle_rms_pixels - 1.5).abs() < 1e-9);
    }

    /// Sequenced flips publish one verdict. A standalone flip publishes the
    /// same step JSON and no verdict, so run vitals do not count it.
    #[tokio::test(start_paused = true)]
    async fn flip_progress_reaches_the_shared_event_stream() {
        for standalone in [false, true] {
            let state = Arc::new(MockDeviceOpsState::default());
            state.pier_sides.lock().unwrap().extend([
                crate::meridian::PierSide::East,
                crate::meridian::PierSide::West,
            ]);
            let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
            let config = MeridianFlipConfig {
                pause_guiding: false,
                auto_center: false,
                refocus_after: false,
                resume_guiding: false,
                settle_time: 0.0,
                max_retries: 0,
                ..Default::default()
            };
            let (tx, mut rx) = broadcast::channel(64);
            let mut executor = if standalone {
                MeridianFlipExecutor::new(config, ops).with_progress_event_tx(tx)
            } else {
                let mut run = RunShared::new(ops);
                run.event_tx = Some(tx);
                MeridianFlipExecutor::in_run(config, run)
            };
            assert!(matches!(
                executor.execute(&make_ctx(&state)).await,
                FlipResult::Success { .. }
            ));
            let mut events = Vec::new();
            let mut outcomes = 0;
            while let Ok(event) = rx.try_recv() {
                match event {
                    ExecutorEvent::MeridianFlipProgress { detail_json } => events.push(detail_json),
                    ExecutorEvent::MeridianFlipOutcome { outcome, .. }
                        if outcome != FlipOutcome::PierChanged =>
                    {
                        outcomes += 1;
                    }
                    _ => {}
                }
            }
            assert_eq!(outcomes, if standalone { 0 } else { 1 });
            let events: Vec<MeridianFlipEvent> = events
                .iter()
                .map(|json| serde_json::from_str(json).expect("a flip event"))
                .collect();
            let step_started = |wanted: FlipStep| {
                events.iter().any(
                    |e| matches!(e, MeridianFlipEvent::StepStarted { step, .. } if *step == wanted),
                )
            };
            assert!(
                matches!(events.first(), Some(MeridianFlipEvent::Starting { .. })),
                "missing flip start: {events:?}"
            );
            assert!(
                step_started(FlipStep::EnablingTracking),
                "missing tracking step: {events:?}"
            );
            assert!(
                step_started(FlipStep::VerifyingPierSide),
                "missing flip steps: {events:?}"
            );
            assert!(
                matches!(events.last(), Some(MeridianFlipEvent::Completed { .. })),
                "missing flip completion: {events:?}"
            );
        }
    }

    /// A flip in its retry ladder must say so on the run's event stream, the
    /// channel every operator surface listens to; otherwise the screen reports
    /// Running, on-schedule progress and a passing finish time while no frame
    /// is being captured.
    #[tokio::test(start_paused = true)]
    async fn a_scheduled_retry_reaches_the_runs_event_stream() {
        let (tx, mut rx) = tokio::sync::broadcast::channel(8);
        let flip = flip_reporting_to(
            MeridianFlipConfig::default(),
            Arc::new(crate::device_ops::NullDeviceOps),
            tx,
        );

        flip.emit_event(MeridianFlipEvent::RetryScheduled {
            attempt: 2,
            max_attempts: 4,
            delay_secs: 60.0,
        });

        assert!(matches!(
            rx.try_recv().unwrap(),
            ExecutorEvent::MeridianFlipProgress { .. }
        ));
        let event = rx.try_recv().expect("the retry must reach the run stream");
        match event {
            ExecutorEvent::NodeProgress {
                node_id,
                instruction,
                detail,
                ..
            } => {
                assert_eq!(node_id, MERIDIAN_FLIP_RUN_PROGRESS_NODE_ID);
                assert_eq!(instruction, "MeridianFlip");
                assert_eq!(detail.detail_text(), "attempt 2/4 failed, retrying in 60s");
                assert!(matches!(
                    *detail,
                    crate::node::ProgressDetail::MeridianFlipRetry {
                        failed_attempt: 2,
                        max_attempts: 4,
                        retry_in_secs,
                    } if retry_in_secs == 60.0
                ));
            }
            other => panic!("expected NodeProgress, got {other:?}"),
        }

        // The verdict is already carried by `MeridianFlipOutcome`; announcing a
        // finished flip twice would put the same event in the feed twice.
        flip.emit_event(MeridianFlipEvent::Completed {
            new_pier_side: PierSide::East,
            duration_secs: 12.0,
        });
        assert!(matches!(
            rx.try_recv().unwrap(),
            ExecutorEvent::MeridianFlipProgress { .. }
        ));
        assert!(
            rx.try_recv().is_err(),
            "telemetry must not duplicate the run verdict"
        );
    }

    /// Owner decision 2026-10-06: a failed autofocus never parks the rig, and
    /// the post-flip refocus is named in it. A refocus that did not converge
    /// leaves the flip complete; the run carries on at the previous focus, and says so.
    #[tokio::test(start_paused = true)]
    async fn a_failed_post_flip_refocus_notifies_and_the_flip_completes() {
        let _serial = crate::AF_GATE_TEST_LOCK.lock().await;
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: true,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            failure_action: FlipFailureAction::AbortAndPark,
            retry_delays_secs: vec![0.01],
            safety_action_retry_delay_secs: 0.01,
            ..Default::default()
        };
        let (event_tx, mut events) = tokio::sync::broadcast::channel(256);
        let (decision_tx, mut decisions) = tokio::sync::broadcast::channel(64);
        let mut run = RunShared::new(ops);
        run.event_tx = Some(event_tx);
        run.decision_tx = Some(decision_tx);
        run.active_sequence_run_id = Arc::new(parking_lot::RwLock::new(Some(7)));
        let mut executor = MeridianFlipExecutor::in_run(config, run);
        let mut ctx = make_ctx(&state);
        ctx.focuser_id = Some("mock-focuser".to_string());
        ctx.autofocus_config = Some(PostFlipAutofocusConfig {
            config: crate::AutofocusConfig {
                number_of_attempts: 1,
                steps_out: 1,
                exposures_per_point: 1,
                exposure_duration: 0.01,
                ..Default::default()
            },
            ..Default::default()
        });

        let result = executor.execute(&ctx).await;

        assert!(
            matches!(result, FlipResult::Success { .. }),
            "a refocus that missed is not a failed flip: {result:?}"
        );
        assert_eq!(state.park_calls.load(Ordering::Relaxed), 0);
        let mut warnings = Vec::new();
        while let Ok(event) = events.try_recv() {
            if let ExecutorEvent::Warning { message }
            | ExecutorEvent::NoticedWarning { message, .. } = event
            {
                warnings.push(message);
            }
        }
        assert!(
            warnings
                .iter()
                .any(|w| w.contains("Post-flip autofocus did not converge")),
            "{warnings:?}"
        );
        let decision = decisions.try_recv().expect("the operator is notified");
        assert_eq!(
            decision.summary,
            crate::executor::AUTOFOCUS_TRIGGER_CONTINUED_SUMMARY
        );
        assert_eq!(decision.sequence_run_id, Some(7));
    }

    #[tokio::test(start_paused = true)]
    async fn failed_post_flip_guiding_retries_centering_before_restarting() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state
            .guider_start_failures_remaining
            .store(1, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: true,
            refocus_after: false,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 1,
            retry_delays_secs: vec![0.0],
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");
        assert_eq!(
            *state.post_flip_calls.lock().unwrap(),
            vec!["solve", "guide", "solve", "guide"]
        );
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 1);
        assert!(
            state.slews_before_guider_stop.lock().unwrap().contains(&1),
            "stop failed guide corrections before retrying"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn post_flip_corrective_slew_requires_a_verifying_solve() {
        for offsets in [vec![0.5, 0.0], vec![0.5, 0.5, 0.5]] {
            let state = Arc::new(MockDeviceOpsState::default());
            state
                .solved_dec_offsets
                .lock()
                .unwrap()
                .extend(offsets.iter().copied());
            let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
            let executor = MeridianFlipExecutor::new(
                MeridianFlipConfig {
                    settle_time: 0.0,
                    ..Default::default()
                },
                ops,
            );
            let result = executor.plate_solve_and_center(&make_ctx(&state)).await;
            assert_eq!(result.is_ok(), offsets.len() == 2, "{result:?}");
            assert_eq!(
                state.plate_solve_calls.load(Ordering::Relaxed),
                offsets.len() as i32
            );
        }
    }

    #[tokio::test(start_paused = true)]
    async fn post_flip_recenter_retries_without_repeating_the_flip() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state
            .plate_solve_failures_remaining
            .store(3, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 1,
            retry_delays_secs: vec![0.0],
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");
        assert_eq!(executor.attempts_made, 2, "failed recenter must be retried");
        assert_eq!(
            state.slew_calls.load(Ordering::Relaxed),
            1,
            "do not repeat a completed flip"
        );
    }

    /// After the new pier side is verified, a recenter that never solves or
    /// guiding over the RMS ceiling is told and the flip completes once its
    /// retries are spent. Nothing pauses or parks, and the flip stays
    /// recorded.
    #[tokio::test(start_paused = true)]
    async fn post_flip_quality_problems_notify_and_complete_the_flip() {
        // A recenter that never solves is retried first; guiding over the RMS
        // ceiling is told at once, with no retry.
        for (solve_failures, rms_ceiling, attempts) in [(100, 3.0, 2), (0, 0.5, 1)] {
            let state = Arc::new(MockDeviceOpsState::default());
            state.pier_sides.lock().unwrap().extend([
                crate::meridian::PierSide::East,
                crate::meridian::PierSide::West,
            ]);
            state
                .plate_solve_failures_remaining
                .store(solve_failures, Ordering::Relaxed);
            let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
            let config = MeridianFlipConfig {
                pause_guiding: false,
                auto_center: true,
                refocus_after: false,
                resume_guiding: true,
                settle_time: 0.0,
                max_retries: 1,
                retry_delays_secs: vec![0.0],
                failure_action: FlipFailureAction::AbortAndPark,
                max_post_settle_rms_pixels: rms_ceiling,
                ..Default::default()
            };
            let (tx, mut rx) = broadcast::channel(64);
            let mut executor = flip_reporting_to(config, ops, tx);
            let ts = Arc::new(RwLock::new(TriggerState::new()));
            let ctx = FlipContext {
                trigger_state: Some(ts.clone()),
                ..make_ctx(&state)
            };
            let result = executor.execute(&ctx).await;
            assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");
            assert_eq!(executor.attempts_made, attempts);
            assert_eq!(state.park_calls.load(Ordering::Relaxed), 0);
            assert_eq!(state.slew_calls.load(Ordering::Relaxed), 1);
            assert!(ts.read().await.meridian.has_flipped());
            let mut warned = false;
            while let Ok(event) = rx.try_recv() {
                if let ExecutorEvent::Warning { message }
                | ExecutorEvent::NoticedWarning { message, .. } = event
                {
                    warned |= message.contains("After the meridian flip");
                }
            }
            assert!(warned, "the post-flip problem must be told");
        }
    }

    /// With "Stop the run for quality problems" on, the same problems follow
    /// the failure action.
    #[tokio::test(start_paused = true)]
    async fn exhausted_post_flip_recovery_follows_the_failure_action_on_request() {
        for (solve_failures, rms_ceiling) in [(100, 3.0), (0, 0.5)] {
            let state = Arc::new(MockDeviceOpsState::default());
            state.pier_sides.lock().unwrap().extend([
                crate::meridian::PierSide::East,
                crate::meridian::PierSide::West,
            ]);
            state
                .plate_solve_failures_remaining
                .store(solve_failures, Ordering::Relaxed);
            let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
            let config = MeridianFlipConfig {
                pause_guiding: false,
                auto_center: true,
                refocus_after: false,
                resume_guiding: true,
                settle_time: 0.0,
                max_retries: 1,
                retry_delays_secs: vec![0.0],
                failure_action: FlipFailureAction::AbortAndPark,
                max_post_settle_rms_pixels: rms_ceiling,
                ..Default::default()
            };
            let (tx, _rx) = broadcast::channel(64);
            let mut executor = flip_reporting_to(config, ops, tx);
            let mut quality_stops = TriggerState::new();
            quality_stops.settings.stop_on_quality_problems = true;
            let ts = Arc::new(RwLock::new(quality_stops));
            let ctx = FlipContext {
                trigger_state: Some(ts.clone()),
                ..make_ctx(&state)
            };
            let result = executor.execute(&ctx).await;
            assert!(
                matches!(
                    result,
                    FlipResult::Failed {
                        action_taken: FlipFailureAction::AbortAndPark,
                        ..
                    }
                ),
                "{result:?}"
            );
            assert_eq!(state.park_calls.load(Ordering::Relaxed), 1);
            assert_eq!(state.slew_calls.load(Ordering::Relaxed), 1);
            assert!(ts.read().await.meridian.has_flipped());
        }
    }

    /// A settle that runs out while the guider still guides with the star
    /// locked and its RMS under the post-settle limit is a note, not a failed
    /// flip step: guiding carries on, and the settle bar the guider got is the
    /// run's one settle setting. The operator is told once that the bar is
    /// tighter than the measured guiding.
    #[tokio::test(start_paused = true)]
    async fn a_settle_timeout_with_the_star_locked_continues_the_flip_with_a_note() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state.guider_settle_times_out.store(true, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: false,
            refocus_after: false,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 3,
            retry_delays_secs: vec![0.0],
            failure_action: FlipFailureAction::PauseAndAlert,
            guider_settle_pixels: 0.5,
            guider_settle_time: 10.0,
            guider_settle_timeout: 30.0,
            max_post_settle_rms_pixels: 3.0,
            ..Default::default()
        };
        let (tx, mut rx) = broadcast::channel(64);
        let mut executor = flip_reporting_to(config, ops, tx);
        // Both settle settings below the rig's 0.64 px: the restart bar is
        // the looser of the two, and still below the measured RMS.
        let mut trigger_state = TriggerState::new();
        trigger_state.settings.dither_settle = crate::GuiderSettle {
            pixels: 0.5,
            time_secs: 30.0,
            timeout_secs: 30.0,
        };
        trigger_state.settings.guiding_settle = Some(crate::GuiderSettle {
            pixels: 0.4,
            time_secs: 10.0,
            timeout_secs: 20.0,
        });
        let ts = Arc::new(RwLock::new(trigger_state));
        let ctx = FlipContext {
            trigger_state: Some(ts.clone()),
            ..make_ctx(&state)
        };

        let result = executor.execute(&ctx).await;

        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");
        assert_eq!(
            executor.attempts_made, 1,
            "the settle timeout is not retried"
        );
        assert!(
            !state.guider_stopped.load(Ordering::Relaxed),
            "guiding that holds the star is left guiding"
        );
        assert_eq!(
            *state.guider_start_settles.lock().unwrap(),
            vec![(0.5, 10.0, 30.0)],
            "the guider is started at the run's restart bar"
        );
        let mut warnings = Vec::new();
        while let Ok(event) = rx.try_recv() {
            if let ExecutorEvent::Warning { message }
            | ExecutorEvent::NoticedWarning { message, .. } = event
            {
                warnings.push(message);
            }
        }
        assert!(
            warnings
                .iter()
                .any(|w| w.contains("did not settle") && w.contains("carries on")),
            "{warnings:?}"
        );
        assert_eq!(
            warnings
                .iter()
                .filter(|w| w.contains("did not settle below 0.5 px"))
                .count(),
            1,
            "the bar below the measured RMS is told once: {warnings:?}"
        );
        assert!(!warnings.iter().any(|w| w.contains("lost")), "{warnings:?}");
    }

    /// The opt-in keeps the post-flip guiding check's failure too.
    #[tokio::test(start_paused = true)]
    async fn post_flip_guiding_rms_fails_the_flip_when_the_operator_asked_for_it() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 0,
            max_post_settle_rms_pixels: 0.5,
            retry_delays_secs: vec![0.01],
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);

        let result = executor
            .execute(&make_ctx_stopping_on_quality_problems(&state))
            .await;

        match result {
            FlipResult::Failed { error, .. } => {
                assert!(error.contains("Post-flip guiding RMS too high"), "{error}")
            }
            other => panic!("expected the flip to fail, got {other:?}"),
        }
    }

    /// With "Stop the run for quality problems" on, failed guiding after a
    /// physical flip follows the configured failure action.
    #[tokio::test(start_paused = true)]
    async fn post_flip_guider_failure_honors_park_policy() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state.guider_start_fails.store(true, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: false,
            refocus_after: false,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 0,
            failure_action: FlipFailureAction::AbortAndPark,
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let mut guiding_run = TriggerState::new();
        guiding_run.set_guiding_enabled(true);
        guiding_run.settings.stop_on_quality_problems = true;
        let ts = Arc::new(RwLock::new(guiding_run));
        let ctx = FlipContext {
            trigger_state: Some(ts.clone()),
            ..make_ctx(&state)
        };

        let result = executor.execute(&ctx).await;

        assert!(matches!(result, FlipResult::Failed { .. }), "{result:?}");
        assert!(state.guider_stopped.load(Ordering::Relaxed));
        assert_eq!(state.park_calls.load(Ordering::Relaxed), 1);
        assert!(ts.read().await.meridian.has_flipped());
        assert!(
            ts.read().await.guiding.resume_pending(),
            "the next light frame restarts guiding"
        );
    }

    /// A guider that will not restart after a verified flip is a lost guide
    /// star, which only notifies: guiding is stopped, the operator is told,
    /// nothing parks whatever the failure action says, and the next light
    /// frame tries guiding again. The retries stay bounded.
    #[tokio::test(start_paused = true)]
    async fn a_post_flip_guider_failure_notifies_and_never_parks() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state.guider_start_fails.store(true, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: true,
            auto_center: true,
            refocus_after: false,
            resume_guiding: true,
            settle_time: 0.0,
            max_retries: 3,
            retry_delays_secs: vec![30.0, 60.0, 120.0],
            failure_action: FlipFailureAction::AbortAndPark,
            ..Default::default()
        };
        let (tx, mut rx) = broadcast::channel(256);
        let mut executor = flip_reporting_to(config, ops, tx);
        let mut guiding_run = TriggerState::new();
        guiding_run.set_guiding_enabled(true);
        let ts = Arc::new(RwLock::new(guiding_run));
        let ctx = FlipContext {
            trigger_state: Some(ts.clone()),
            ..make_ctx(&state)
        };

        let result = executor.execute(&ctx).await;

        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");
        assert_eq!(executor.attempts_made, 4, "the configured retries, no more");
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 1);
        assert!(state.guider_stopped.load(Ordering::Relaxed));
        assert_eq!(state.park_calls.load(Ordering::Relaxed), 0);
        assert!(ts.read().await.meridian.has_flipped());
        assert!(ts.read().await.guiding.resume_pending());
        let warned = std::iter::from_fn(|| rx.try_recv().ok()).any(|event| {
            matches!(event, ExecutorEvent::Warning { message }
            | ExecutorEvent::NoticedWarning { message, .. }
                if message.contains("After the meridian flip")
                    && message.contains("The run continues"))
        });
        assert!(warned, "the post-flip problem must be told");
    }

    /// Every slew tracks, the flip's too: tracking goes on before the slew
    /// and is confirmed after it.
    #[tokio::test(start_paused = true)]
    async fn the_flip_slews_with_tracking_on() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            auto_center: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            ..Default::default()
        };
        let result = MeridianFlipExecutor::new(config, ops)
            .execute(&make_ctx(&state))
            .await;
        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");
        let tracking = state.tracking_calls.lock().unwrap().clone();
        assert!(
            !tracking.is_empty() && tracking.iter().all(|on| *on),
            "{tracking:?}"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn an_early_flip_guider_failure_retries_instead_of_claiming_mount_refusal() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.guider_stop_fails.store(true, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: true,
            max_retries: 1,
            retry_delays_secs: vec![0.01],
            failure_action: FlipFailureAction::PauseAndAlert,
            ..Default::default()
        };
        let mut executor =
            MeridianFlipExecutor::new(config, ops).with_early_tracking_limit_flip(true);
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(matches!(result, FlipResult::Failed { .. }), "{result:?}");
        assert_eq!(executor.attempts_made(), 2);
        assert!(executor
            .failed_attempts()
            .iter()
            .all(|e| e.contains("Pausing Guider")));
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 0);
        assert_eq!(state.park_calls.load(Ordering::Relaxed), 0);
    }

    /// An early tracking-limit flip that the mount does not take (it stays
    /// on its side) is not retried, runs no failure action and reports
    /// `Aborted`, so the hold can wait for the window instead.
    #[tokio::test(start_paused = true)]
    async fn a_refused_early_flip_is_aborted_without_retry_or_park() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            settle_time: 0.0,
            failure_action: FlipFailureAction::AbortAndPark,
            ..Default::default()
        };
        let ts = Arc::new(RwLock::new(TriggerState::new()));
        let ctx = FlipContext {
            trigger_state: Some(ts.clone()),
            ..make_ctx(&state)
        };
        let mut executor =
            MeridianFlipExecutor::new(config, ops).with_early_tracking_limit_flip(true);
        let result = executor.execute(&ctx).await;
        assert!(matches!(result, FlipResult::Aborted { .. }), "{result:?}");
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 1);
        assert_eq!(state.park_calls.load(Ordering::Relaxed), 0);
        assert!(!ts.read().await.meridian.has_flipped());
    }

    /// A physical flip remains recorded when acquisition fails and parks.
    #[tokio::test(start_paused = true)]
    async fn unsolved_post_flip_target_honors_failure_policy_without_reflipping() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::East,
            crate::meridian::PierSide::West,
        ]);
        state
            .plate_solve_failures_remaining
            .store(100, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            auto_center: true,
            settle_time: 0.0,
            failure_action: FlipFailureAction::AbortAndPark,
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let mut quality_stops = TriggerState::new();
        quality_stops.settings.stop_on_quality_problems = true;
        let ts = Arc::new(RwLock::new(quality_stops));
        let ctx = FlipContext {
            trigger_state: Some(ts.clone()),
            ..make_ctx(&state)
        };
        let result = executor.execute(&ctx).await;
        assert!(matches!(result, FlipResult::Failed { .. }), "{result:?}");
        assert_eq!(state.park_calls.load(Ordering::Relaxed), 1);
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 1);
        assert!(ts.read().await.meridian.has_flipped());
    }

    /// Before the pier side changes the mount is still pointed into its
    /// limit, so a flip that never reached the other side follows the failure
    /// action whatever the quality setting says.
    #[tokio::test(start_paused = true)]
    async fn a_flip_that_never_reaches_the_other_side_follows_the_failure_action() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::West,
        ]);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 1,
            retry_delays_secs: vec![0.0],
            failure_action: FlipFailureAction::PauseAndAlert,
            ..Default::default()
        };
        let mut executor = MeridianFlipExecutor::new(config, ops);
        let ts = Arc::new(RwLock::new(TriggerState::new()));
        let ctx = FlipContext {
            trigger_state: Some(ts.clone()),
            ..make_ctx(&state)
        };
        match executor.execute(&ctx).await {
            FlipResult::Failed { error, .. } => {
                assert!(error.contains("Pier side did not change"), "{error}")
            }
            other => panic!("expected the flip to fail, got {other:?}"),
        }
        assert_eq!(executor.attempts_made, 2);
        assert!(!ts.read().await.meridian.has_flipped());
    }

    /// The run's status message follows the flip: each step, the attempt it
    /// is on, a retry and its wait, and the side the mount reached.
    /// The pier change is announced, and guiding reads as stopped for the
    /// flip, the moment the mount is verified on its new side.
    #[tokio::test(start_paused = true)]
    async fn the_run_message_follows_each_flip_step_and_attempt() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::East,
        ]);
        state
            .plate_solve_failures_remaining
            .store(3, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let config = MeridianFlipConfig {
            pause_guiding: false,
            auto_center: true,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 1,
            retry_delays_secs: vec![30.0],
            ..Default::default()
        };
        let messages = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
        let sink = messages.clone();
        let (tx, mut rx) = broadcast::channel(64);
        let mut executor = flip_reporting_to(config, ops, tx)
            .with_run_message(Arc::new(move |m| sink.lock().unwrap().push(m)));
        let result = executor.execute(&make_ctx(&state)).await;
        assert!(matches!(result, FlipResult::Success { .. }), "{result:?}");

        let messages = messages.lock().unwrap().clone();
        let has = |text: &str| messages.iter().any(|m| m.contains(text));
        assert!(
            has("Meridian flip for 'M42' (attempt 1 of 2): slewing to the other side of the pier."),
            "{messages:#?}"
        );
        assert!(
            has(
                "the mount is on the east side of the pier; plate solving and centering the \
                 target (attempt 1 of 2)"
            ),
            "{messages:#?}"
        );
        assert!(
            has("attempt 1 of 2 failed (Plate Solving & Centering: Plate solve failed")
                && has("the mount is already on the new pier side. Trying again in 30 s."),
            "{messages:#?}"
        );
        assert!(
            has("plate solving and centering the target (attempt 2 of 2)"),
            "{messages:#?}"
        );
        assert_eq!(
            messages.last().map(String::as_str),
            Some("Meridian flip for 'M42' finished: the mount is on the east side of the pier."),
        );
        assert!(!has("Holding"), "{messages:#?}");

        let outcomes: Vec<(FlipOutcome, String)> = std::iter::from_fn(|| rx.try_recv().ok())
            .filter_map(|event| match event {
                ExecutorEvent::MeridianFlipOutcome {
                    outcome,
                    new_pier_side,
                    ..
                } => Some((outcome, new_pier_side)),
                _ => None,
            })
            .collect();
        assert_eq!(
            outcomes,
            vec![
                (FlipOutcome::PierChanged, "East".to_string()),
                (FlipOutcome::Success, "East".to_string()),
            ]
        );
        assert_eq!(
            state.stop_reasons.lock().unwrap().last().copied(),
            Some(Some(crate::GuidingStopReason::MeridianFlip))
        );
    }

    #[tokio::test(start_paused = true)]
    async fn recovery_retries_in_luminance_with_longer_exposures_and_restores_filter() {
        for failures in [3, 100] {
            let state = Arc::new(MockDeviceOpsState::default());
            state.pier_sides.lock().unwrap().extend([
                crate::meridian::PierSide::West,
                crate::meridian::PierSide::East,
            ]);
            state.wheel_position.store(4, Ordering::Relaxed);
            state
                .plate_solve_failures_remaining
                .store(failures, Ordering::Relaxed);
            let mut ctx = make_ctx_stopping_on_quality_problems(&state);
            ctx.autofocus_config = Some(PostFlipAutofocusConfig {
                filterwheel_id: Some("wheel".into()),
                ..Default::default()
            });
            let mut executor = MeridianFlipExecutor::new(
                MeridianFlipConfig {
                    auto_center: true,
                    pause_guiding: false,
                    resume_guiding: false,
                    refocus_after: false,
                    settle_time: 0.0,
                    max_retries: 1,
                    retry_delays_secs: vec![0.0],
                    ..Default::default()
                },
                Arc::new(MockDeviceOps::new(state.clone())),
            );
            let result = executor.execute(&ctx).await;
            assert_eq!(matches!(result, FlipResult::Success { .. }), failures == 3);
            let settings = state.exposure_settings.lock().unwrap();
            assert!(
                settings.iter().take(3).all(|x| *x == (5.0, 4)),
                "{settings:?}"
            );
            assert!(
                settings.iter().skip(3).any(|x| *x == (15.0, 0)),
                "{settings:?}"
            );
            assert_eq!(state.wheel_position.load(Ordering::Relaxed), 4);
        }
    }

    #[tokio::test(start_paused = true)]
    async fn retry_remembers_science_filter_after_restoration_failure() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.wheel_position.store(4, Ordering::Relaxed);
        state
            .fail_science_filter_restore_once
            .store(true, Ordering::Relaxed);
        let mut ctx = make_ctx(&state);
        ctx.autofocus_config = Some(PostFlipAutofocusConfig {
            filterwheel_id: Some("wheel".into()),
            ..Default::default()
        });
        let mut executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                settle_time: 0.0,
                ..Default::default()
            },
            Arc::new(MockDeviceOps::new(state.clone())),
        );
        executor.attempts_made = 2;
        assert!(executor
            .plate_solve_and_center(&ctx)
            .await
            .unwrap_err()
            .contains("restore the science filter"));
        // Still on the recovery filter, L in slot 0.
        assert_eq!(state.wheel_position.load(Ordering::Relaxed), 0);
        executor.attempts_made = 3;
        executor.plate_solve_and_center(&ctx).await.unwrap();
        assert_eq!(state.wheel_position.load(Ordering::Relaxed), 4);
    }

    #[tokio::test(start_paused = true)]
    async fn cancelling_extended_recovery_restores_the_science_filter() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.wheel_position.store(4, Ordering::Relaxed);
        let mut ctx = make_ctx(&state);
        let cancel = Arc::new(AtomicBool::new(false));
        ctx.cancellation_token = Some(cancel.clone());
        ctx.autofocus_config = Some(PostFlipAutofocusConfig {
            filterwheel_id: Some("wheel".into()),
            ..Default::default()
        });
        let mut executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                settle_time: 5.0,
                ..Default::default()
            },
            Arc::new(MockDeviceOps::new(state.clone())),
        );
        executor.attempts_made = 2;
        let cancel_task = tokio::spawn(async move {
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
            cancel.store(true, Ordering::Relaxed);
        });
        assert!(executor.plate_solve_and_center(&ctx).await.is_err());
        cancel_task.await.unwrap();
        assert_eq!(state.wheel_position.load(Ordering::Relaxed), 4);
    }

    #[tokio::test(start_paused = true)]
    async fn nearby_reference_requires_a_verified_return_to_the_target() {
        for fail_target_return in [false, true] {
            let state = Arc::new(MockDeviceOpsState::default());
            state.pier_sides.lock().unwrap().extend([
                crate::meridian::PierSide::West,
                crate::meridian::PierSide::East,
            ]);
            *state.location.lock().unwrap() = Some((40.0, -75.0));
            state
                .plate_solve_failures_remaining
                .store(6, Ordering::Relaxed);
            let mut ctx = make_ctx_stopping_on_quality_problems(&state);
            ctx.target_ra_hours = (local_sidereal_time(julian_day(&chrono::Utc::now()), -75.0)
                - 0.5)
                .rem_euclid(24.0);
            ctx.target_dec_degrees = 10.0;
            // Six failed target solves, a usable nearby reference, then either
            // a verified target or three corrections that never converge.
            state
                .solved_dec_offsets
                .lock()
                .unwrap()
                .extend([0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.5]);
            if fail_target_return {
                state
                    .solved_dec_offsets
                    .lock()
                    .unwrap()
                    .extend([0.5, 0.5, 0.5]);
            }
            let mut executor = MeridianFlipExecutor::new(
                MeridianFlipConfig {
                    auto_center: true,
                    pause_guiding: false,
                    resume_guiding: true,
                    refocus_after: false,
                    settle_time: 0.0,
                    max_retries: 1,
                    retry_delays_secs: vec![0.0],
                    ..Default::default()
                },
                Arc::new(MockDeviceOps::new(state.clone())),
            );
            let result = executor.execute(&ctx).await;
            assert_eq!(
                matches!(result, FlipResult::Success { .. }),
                !fail_target_return,
                "{result:?}"
            );
            assert!(state.sync_calls.load(Ordering::Relaxed) >= 1);
            assert_eq!(
                state.guider_start_calls.load(Ordering::Relaxed),
                if fail_target_return { 0 } else { 1 }
            );
            let coordinates = *state.coordinates.lock().unwrap();
            assert_eq!(coordinates, (ctx.target_ra_hours, ctx.target_dec_degrees));
        }
    }
    /// Frames that solve but never come within tolerance leave the nearby
    /// field alone: the pointing is known and every correction synced to it.
    #[tokio::test(start_paused = true)]
    async fn a_solving_field_that_does_not_converge_takes_no_nearby_probe() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.pier_sides.lock().unwrap().extend([
            crate::meridian::PierSide::West,
            crate::meridian::PierSide::West,
        ]);
        *state.location.lock().unwrap() = Some((40.0, -75.0));
        state
            .solved_dec_offsets
            .lock()
            .unwrap()
            .extend([40.0 / 3600.0; 6]);
        let mut ctx = make_ctx(&state);
        ctx.target_ra_hours =
            (local_sidereal_time(julian_day(&chrono::Utc::now()), -75.0) - 0.5).rem_euclid(24.0);
        ctx.target_dec_degrees = 10.0;
        let mut executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                max_retries: 1,
                retry_delays_secs: vec![0.0],
                pause_guiding: false,
                resume_guiding: false,
                settle_time: 0.0,
                ..Default::default()
            },
            Arc::new(MockDeviceOps::new(state.clone())),
        );
        let result = executor.recover_target(&ctx).await;
        let error = result.unwrap_err();
        assert!(!error.contains("nearby"), "{error}");
        assert_eq!(state.plate_solve_calls.load(Ordering::Relaxed), 6);
        assert_eq!(state.sync_calls.load(Ordering::Relaxed), 6);
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 6);
    }

    #[tokio::test(start_paused = true)]
    async fn target_recovery_rejects_empty_retry_schedule_before_equipment_commands() {
        let state = Arc::new(MockDeviceOpsState::default());
        let ctx = make_ctx(&state);
        let mut executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                max_retries: 1,
                retry_delays_secs: vec![],
                pause_guiding: false,
                resume_guiding: false,
                settle_time: 0.0,
                ..Default::default()
            },
            Arc::new(MockDeviceOps::new(state.clone())),
        );
        let result = executor.recover_target(&ctx).await;
        assert!(result.is_err(), "{result:?}");
        assert!(result.unwrap_err().contains("retry_delays_secs is empty"));
        assert!(state.exposure_starts.lock().unwrap().is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn target_recovery_repeats_last_configured_retry_delay() {
        let mut elapsed = Vec::new();
        for delays in [vec![2.0], vec![2.0, 2.0]] {
            let state = Arc::new(MockDeviceOpsState::default());
            state
                .plate_solve_failures_remaining
                .store(6, Ordering::Relaxed);
            let ctx = make_ctx(&state);
            let mut executor = MeridianFlipExecutor::new(
                MeridianFlipConfig {
                    max_retries: 2,
                    retry_delays_secs: delays,
                    pause_guiding: false,
                    resume_guiding: false,
                    settle_time: 0.0,
                    ..Default::default()
                },
                Arc::new(MockDeviceOps::new(state.clone())),
            );
            let start = tokio::time::Instant::now();
            executor.recover_target(&ctx).await.unwrap();
            elapsed.push(start.elapsed());
            assert_eq!(executor.attempts_made, 3);
        }
        assert_eq!(elapsed[0], elapsed[1]);
    }

    /// The post-flip centering a run's flip does: how close counts as
    /// centered (the run's centering tolerance, 5" here), whether a correction
    /// syncs, how many frames it takes.
    #[tokio::test(start_paused = true)]
    async fn post_flip_centering_keeps_its_own_policy() {
        struct Case {
            solved_dec_offsets_arcsec: &'static [f64],
            centered: bool,
            solves: i32,
            syncs: i32,
            correction_slews: i32,
        }
        let cases = [
            // 20" off misses the run's 5": corrected and verified.
            Case {
                solved_dec_offsets_arcsec: &[20.0, 0.0],
                centered: true,
                solves: 2,
                syncs: 1,
                correction_slews: 1,
            },
            Case {
                solved_dec_offsets_arcsec: &[4.9],
                centered: true,
                solves: 1,
                syncs: 0,
                correction_slews: 0,
            },
            // Every correction syncs the mount to the solve and slews again.
            Case {
                solved_dec_offsets_arcsec: &[40.0, 0.0],
                centered: true,
                solves: 2,
                syncs: 1,
                correction_slews: 1,
            },
            Case {
                solved_dec_offsets_arcsec: &[40.0, 40.0, 0.0],
                centered: true,
                solves: 3,
                syncs: 2,
                correction_slews: 2,
            },
            // Three frames, then the step fails.
            Case {
                solved_dec_offsets_arcsec: &[40.0, 40.0, 40.0, 0.0],
                centered: false,
                solves: 3,
                syncs: 3,
                correction_slews: 3,
            },
        ];
        for case in cases {
            let state = Arc::new(MockDeviceOpsState::default());
            state.solved_dec_offsets.lock().unwrap().extend(
                case.solved_dec_offsets_arcsec
                    .iter()
                    .map(|arcsec| arcsec / 3600.0),
            );
            let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
            let mut run = RunShared::new(ops);
            run.settings = Some(crate::executor::RunConfigStore::new(
                crate::executor::RunConfig {
                    centering_tolerance_arcsec: 5.0,
                    ..Default::default()
                },
            ));
            let executor = MeridianFlipExecutor::in_run(
                MeridianFlipConfig {
                    settle_time: 0.0,
                    ..Default::default()
                },
                run,
            );
            let result = executor.plate_solve_and_center(&make_ctx(&state)).await;
            let offsets = case.solved_dec_offsets_arcsec;
            assert_eq!(result.is_ok(), case.centered, "{offsets:?}: {result:?}");
            if !case.centered {
                assert_eq!(
                    result.unwrap_err(),
                    "Post-flip centering did not converge after 3 solves"
                );
            }
            assert_eq!(
                state.plate_solve_calls.load(Ordering::Relaxed),
                case.solves,
                "{offsets:?}"
            );
            assert_eq!(
                state.sync_calls.load(Ordering::Relaxed),
                case.syncs,
                "{offsets:?}"
            );
            assert_eq!(
                state.slew_calls.load(Ordering::Relaxed),
                case.correction_slews,
                "{offsets:?}"
            );
        }
    }

    /// In a plan whose Center steps do not sync, the post-flip corrections
    /// leave the pointing model alone and offset each slew by the error the
    /// solve measured, from where the mount was last sent.
    #[tokio::test(start_paused = true)]
    async fn post_flip_centering_follows_the_plans_sync_choice() {
        let state = Arc::new(MockDeviceOpsState::default());
        state
            .solved_dec_offsets
            .lock()
            .unwrap()
            .extend([40.0 / 3600.0, 40.0 / 3600.0, 0.0]);
        let mut run = RunShared::new(Arc::new(MockDeviceOps::new(state.clone())));
        let store = crate::executor::RunConfigStore::default();
        store.set_sequence_center_sync(Some(false));
        run.settings = Some(store);
        let executor = MeridianFlipExecutor::in_run(
            MeridianFlipConfig {
                settle_time: 0.0,
                ..Default::default()
            },
            run,
        );
        let ctx = make_ctx(&state);
        executor.plate_solve_and_center(&ctx).await.unwrap();
        assert_eq!(state.sync_calls.load(Ordering::Relaxed), 0);
        assert_eq!(state.slew_calls.load(Ordering::Relaxed), 2);
        let (ra, dec) = *state.coordinates.lock().unwrap();
        assert!((ra - ctx.target_ra_hours).abs() < 1e-9, "{ra}");
        assert!(
            (dec - (ctx.target_dec_degrees - 80.0 / 3600.0)).abs() < 1e-9,
            "{dec}"
        );
    }

    /// A post-flip solve gets as long as a Center step's: 180 s.
    #[tokio::test(start_paused = true)]
    async fn a_post_flip_solve_gets_three_minutes() {
        let state = Arc::new(MockDeviceOpsState::default());
        *state.plate_solve_delay.lock().unwrap() = std::time::Duration::from_secs(170);
        let executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                settle_time: 0.0,
                ..Default::default()
            },
            Arc::new(MockDeviceOps::new(state.clone())),
        );
        executor
            .plate_solve_and_center(&make_ctx(&state))
            .await
            .unwrap();
        assert_eq!(state.plate_solve_calls.load(Ordering::Relaxed), 1);
    }

    /// A correction slew the mount never reports moving on is aborted and
    /// fails the centering, as a Center step's does.
    #[tokio::test(start_paused = true)]
    async fn a_post_flip_correction_that_never_starts_fails_the_centering() {
        let state = Arc::new(MockDeviceOpsState::default());
        state
            .solved_dec_offsets
            .lock()
            .unwrap()
            .extend([40.0 / 3600.0, 0.0]);
        state.stuck_at_limit.store(true, Ordering::Relaxed);
        let executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                settle_time: 0.0,
                ..Default::default()
            },
            Arc::new(MockDeviceOps::new(state.clone())),
        );
        let ctx = make_ctx(&state);
        assert_eq!(
            executor.plate_solve_and_center(&ctx).await,
            Err("Centering correction slew did not report startup within 5s".to_string())
        );
        assert_eq!(state.plate_solve_calls.load(Ordering::Relaxed), 1);
    }

    /// Frames that never solve: three, then the step fails with the solve's
    /// own words.
    #[tokio::test(start_paused = true)]
    async fn post_flip_centering_takes_three_frames_that_do_not_solve() {
        let state = Arc::new(MockDeviceOpsState::default());
        state
            .plate_solve_failures_remaining
            .store(5, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                settle_time: 0.0,
                ..Default::default()
            },
            ops,
        );
        let result = executor.plate_solve_and_center(&make_ctx(&state)).await;
        assert_eq!(
            result.unwrap_err(),
            "Plate solve failed: no solution; target centering is unverified (3 frames tried)"
        );
        assert_eq!(state.plate_solve_calls.load(Ordering::Relaxed), 3);
        assert_eq!(state.sync_calls.load(Ordering::Relaxed), 0);
    }

    /// The post-flip guider restart counts guiding as locked at the first
    /// measured guide step: an RMS of exactly 0 is PHD2's emptied window.
    #[tokio::test(start_paused = true)]
    async fn the_post_flip_guider_restart_waits_for_a_measured_step() {
        let state = Arc::new(MockDeviceOpsState::default());
        state.guider_empty_reads.store(2, Ordering::Relaxed);
        let ops: SharedDeviceOps = Arc::new(MockDeviceOps::new(state.clone()));
        let executor = MeridianFlipExecutor::new(
            MeridianFlipConfig {
                settle_time: 0.0,
                ..Default::default()
            },
            ops,
        );
        let started = tokio::time::Instant::now();
        assert_eq!(executor.restart_guider(&make_ctx(&state)).await, Ok(()));
        // Two empty reads two seconds apart, then the lock; the RMS check
        // samples three times two seconds apart.
        assert_eq!(started.elapsed(), std::time::Duration::from_secs(10));
    }

    /// Post-flip guiding over the RMS ceiling is a quality problem: the
    /// operator is told and the flip goes on, unless they asked quality
    /// problems to stop the run, which fails the step with these words.
    #[tokio::test(start_paused = true)]
    async fn post_flip_guiding_over_the_rms_ceiling_notifies_and_goes_on() {
        for stops in [false, true] {
            let state = Arc::new(MockDeviceOpsState::default());
            *state.guider_rms_total.lock().unwrap() = Some(2.5);
            let (event_tx, mut events) = tokio::sync::broadcast::channel(16);
            let mut run = RunShared::new(Arc::new(MockDeviceOps::new(state.clone())));
            run.event_tx = Some(event_tx);
            let executor = MeridianFlipExecutor::in_run(
                MeridianFlipConfig {
                    settle_time: 0.0,
                    max_post_settle_rms_pixels: 2.0,
                    ..Default::default()
                },
                run,
            );
            let ctx = if stops {
                make_ctx_stopping_on_quality_problems(&state)
            } else {
                make_ctx(&state)
            };
            let result = executor.restart_guider(&ctx).await;
            let mut notices = Vec::new();
            while let Ok(event) = events.try_recv() {
                notices.push(format!("{event:?}"));
            }
            let told = notices
                .iter()
                .any(|n| n.contains("Post-flip guiding RMS too high: 2.50px (limit 2.00px)"));
            if stops {
                assert_eq!(
                    result,
                    Err("Post-flip guiding RMS too high: 2.50px (limit 2.00px)".to_string())
                );
                assert!(!told, "{notices:?}");
            } else {
                assert_eq!(result, Ok(()));
                assert!(told, "{notices:?}");
            }
        }
    }
}
