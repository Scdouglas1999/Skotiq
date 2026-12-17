use crate::event::equipment::EventSeverity;
use flutter_rust_bridge::frb;
use serde::{Deserialize, Serialize};

/// What a [`SequencerEvent::Error`] means for the run it came from. The
/// sequencer decides this where the problem happens, because only it knows
/// whether the run goes on.
#[frb]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SequencerErrorKind {
    /// A note about a run that is going normally.
    Advisory,
    /// One step had a problem and the run carried on.
    StepProblem,
    /// The run is paused for the operator, and this is why.
    RunHeld,
    /// A step failed. The run ends with `Failed` unless recovery saves it,
    /// and `Failed` is what says the run failed.
    StepFailed,
    /// An operation started by hand (an autofocus, a polar alignment)
    /// reported it. No run is involved.
    Standalone,
    /// The run was canceled and `Stopped` follows. The message is a fixed
    /// notice; who stopped the run is on the stop decision rows.
    Canceled,
}

impl SequencerErrorKind {
    /// The severity an event of this kind is published at during a run.
    pub(crate) fn run_severity(self) -> EventSeverity {
        match self {
            Self::Advisory | Self::StepProblem => EventSeverity::Warning,
            Self::RunHeld | Self::StepFailed | Self::Standalone | Self::Canceled => {
                EventSeverity::Error
            }
        }
    }
}

/// Why a run paused (mirrors `skotiq_sequencer::PauseCause`); the event's
/// `pause_detail` carries the words that go with it.
#[frb]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SequencerPauseCause {
    /// A person asked.
    Operator,
    /// Another part of the app asked; the detail names why.
    Requested,
    /// A run trigger with a pause action fired; the detail is its name.
    Trigger,
    /// A run trigger fired past the firings it is allowed; the detail is its
    /// name.
    TriggerRepeated,
    /// The run paused itself; the detail is its own words.
    Run,
    /// The run paused itself without words (a recovery's pause).
    Unstated,
    /// A manual action's hold.
    ManualAction,
}

impl SequencerPauseCause {
    /// The cause and its words, for the `Paused` event.
    pub(crate) fn of(cause: &skotiq_sequencer::PauseCause) -> (Self, Option<String>) {
        use skotiq_sequencer::PauseCause as Cause;
        match cause {
            Cause::Operator => (Self::Operator, None),
            Cause::Requested(origin) => (Self::Requested, Some(origin.clone())),
            Cause::Trigger {
                trigger_name,
                repeated: false,
            } => (Self::Trigger, Some(trigger_name.clone())),
            Cause::Trigger {
                trigger_name,
                repeated: true,
            } => (Self::TriggerRepeated, Some(trigger_name.clone())),
            Cause::Run(message) => (Self::Run, Some(message.clone())),
            Cause::Unstated => (Self::Unstated, None),
            Cause::ManualAction => (Self::ManualAction, None),
        }
    }
}

/// A happening the run carries on through and tells the operator about once.
/// The `DecisionLogged` row that carries it is what the app raises the
/// notification from; the `Error` (a warning) that carries it is the line in
/// the run's warnings and raises nothing of its own. Mirrors
/// `skotiq_sequencer::RunNotice`.
#[frb]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum SequencerNotice {
    AutofocusContinued,
    /// A run imaging unguided is guided again: a recovery, told as one.
    GuidingResumed,
    RejectStreak {
        consecutive_rejects: u32,
        /// Why the latest frame of the streak was rejected.
        reason: String,
    },
    ProblemNoticed {
        /// What noticed the problem.
        source: String,
        /// What it found.
        problem: String,
    },
    /// Something the rig could do better; told more quietly than a problem.
    Suggestion {
        /// What it is about.
        source: String,
        /// What it suggests, and why.
        suggestion: String,
    },
}

impl From<skotiq_sequencer::RunNotice> for SequencerNotice {
    fn from(notice: skotiq_sequencer::RunNotice) -> Self {
        match notice {
            skotiq_sequencer::RunNotice::AutofocusContinued => Self::AutofocusContinued,
            skotiq_sequencer::RunNotice::GuidingResumed => Self::GuidingResumed,
            skotiq_sequencer::RunNotice::RejectStreak {
                consecutive_rejects,
                reason,
            } => Self::RejectStreak {
                consecutive_rejects,
                reason,
            },
            skotiq_sequencer::RunNotice::ProblemNoticed { source, problem } => {
                Self::ProblemNoticed { source, problem }
            }
            skotiq_sequencer::RunNotice::Suggestion { source, suggestion } => {
                Self::Suggestion { source, suggestion }
            }
        }
    }
}

/// What a stop decision row says about how a run ended. Mirrors
/// `skotiq_sequencer::RunStop`.
#[frb]
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum SequencerStop {
    /// The run's cancellation. Every way a run is stopped writes this row, so
    /// it says only that the run ended, not who ended it.
    Canceled,
    /// A person pressed Stop.
    Operator,
    /// The autopilot stopped the run on an unattended re-plan.
    Autopilot,
    /// A part of the system stopped the run.
    System {
        /// The caller the stop was given ("rollback", "disk-watchdog").
        origin: String,
    },
    /// A trigger parked the mount and ended the run.
    Trigger {
        trigger_id: String,
        trigger_name: String,
        /// Why the run's end is also the night's; `None` when it ends only
        /// the run.
        night_end: Option<SequencerNightEnd>,
    },
}

/// Why a trigger that ended the run also ended the night. Mirrors
/// `skotiq_sequencer::NightEnd`.
#[frb]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SequencerNightEnd {
    Dawn,
    Obstruction,
}

impl SequencerNightEnd {
    /// Why a park fired under `trigger_id` ends the night, as the native
    /// trigger table says.
    pub fn of_trigger(trigger_id: &str) -> Option<Self> {
        skotiq_sequencer::night_end(trigger_id).map(|end| match end {
            skotiq_sequencer::NightEnd::Dawn => Self::Dawn,
            skotiq_sequencer::NightEnd::Obstruction => Self::Obstruction,
        })
    }
}

impl From<skotiq_sequencer::RunStop> for SequencerStop {
    fn from(stop: skotiq_sequencer::RunStop) -> Self {
        use skotiq_sequencer::RunStop;
        match stop {
            RunStop::Canceled => Self::Canceled,
            RunStop::Operator => Self::Operator,
            RunStop::Autopilot => Self::Autopilot,
            RunStop::System { origin } => Self::System { origin },
            RunStop::Trigger {
                trigger_id,
                trigger_name,
            } => Self::Trigger {
                night_end: SequencerNightEnd::of_trigger(&trigger_id),
                trigger_id,
                trigger_name,
            },
        }
    }
}

/// What a fired trigger did. Mirrors `skotiq_sequencer::TriggerFiredAction`.
#[frb]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SequencerTriggerAction {
    Continue,
    Pause,
    Autofocus,
    NextTarget,
    Retry,
    /// Parked the mount and ended the run.
    ParkAndAbort,
    CustomBranch,
    MeridianFlip,
    Dither,
    Recenter,
    PauseAndWaitForClear,
    SlewToGapAndContinue,
    SwitchTargetOrFilter,
    /// Told the operator and kept imaging.
    Notify,
    /// Ended the run without parking.
    Abort,
    /// Skipped a target whose end condition was already met.
    SkipTarget,
}

impl From<skotiq_sequencer::TriggerFiredAction> for SequencerTriggerAction {
    fn from(action: skotiq_sequencer::TriggerFiredAction) -> Self {
        use skotiq_sequencer::TriggerFiredAction as Action;
        match action {
            Action::Continue => Self::Continue,
            Action::Pause => Self::Pause,
            Action::Autofocus => Self::Autofocus,
            Action::NextTarget => Self::NextTarget,
            Action::Retry => Self::Retry,
            Action::ParkAndAbort => Self::ParkAndAbort,
            Action::CustomBranch => Self::CustomBranch,
            Action::MeridianFlip => Self::MeridianFlip,
            Action::Dither => Self::Dither,
            Action::Recenter => Self::Recenter,
            Action::PauseAndWaitForClear => Self::PauseAndWaitForClear,
            Action::SlewToGapAndContinue => Self::SlewToGapAndContinue,
            Action::SwitchTargetOrFilter => Self::SwitchTargetOrFilter,
            Action::Notify => Self::Notify,
            Action::Abort => Self::Abort,
            Action::SkipTarget => Self::SkipTarget,
        }
    }
}

#[cfg(test)]
mod trigger_action_word_tests {
    use super::SequencerTriggerAction;
    use skotiq_wire_fixtures::assert_lists_every_variant;

    /// The bridge's mirror reads and sends exactly the executor's words, the
    /// ones the event codec generator reads from the same file.
    #[test]
    fn trigger_action_words_are_the_executors() {
        let words: Vec<String> =
            skotiq_wire_fixtures::fixture_json("wire_words/trigger_fired_actions.json");
        let actions: Vec<SequencerTriggerAction> = words
            .iter()
            .map(|word| serde_json::from_value(word.as_str().into()).expect(word))
            .collect();
        assert_lists_every_variant!(
            actions,
            [
                SequencerTriggerAction::Continue,
                SequencerTriggerAction::Pause,
                SequencerTriggerAction::Autofocus,
                SequencerTriggerAction::NextTarget,
                SequencerTriggerAction::Retry,
                SequencerTriggerAction::ParkAndAbort,
                SequencerTriggerAction::CustomBranch,
                SequencerTriggerAction::MeridianFlip,
                SequencerTriggerAction::Dither,
                SequencerTriggerAction::Recenter,
                SequencerTriggerAction::PauseAndWaitForClear,
                SequencerTriggerAction::SlewToGapAndContinue,
                SequencerTriggerAction::SwitchTargetOrFilter,
                SequencerTriggerAction::Notify,
                SequencerTriggerAction::Abort,
                SequencerTriggerAction::SkipTarget,
            ]
        );
        assert_eq!(
            serde_json::to_value(&actions).expect("serialize"),
            serde_json::json!(words)
        );
    }
}

/// What a `MeridianFlipOutcome` event reports. Mirrors
/// `skotiq_sequencer::meridian_flip_executor::FlipOutcome`.
#[frb]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FlipOutcome {
    /// The mount reached its new pier side; the verdict still follows.
    PierChanged,
    Success,
    Failed,
    Aborted,
}

impl From<skotiq_sequencer::meridian_flip_executor::FlipOutcome> for FlipOutcome {
    fn from(outcome: skotiq_sequencer::meridian_flip_executor::FlipOutcome) -> Self {
        use skotiq_sequencer::meridian_flip_executor::FlipOutcome as Outcome;
        match outcome {
            Outcome::PierChanged => Self::PierChanged,
            Outcome::Success => Self::Success,
            Outcome::Failed => Self::Failed,
            Outcome::Aborted => Self::Aborted,
        }
    }
}

/// A step of a running meridian flip, as the flip executor reports it.
/// Mirrors `skotiq_sequencer::meridian_events::MeridianFlipEvent`; a step is
/// named as `FlipStep` spells it (`SlewingToTarget`), as
/// `test_fixtures/meridian_flip_events.json` lists them.
#[frb]
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum FlipReport {
    Starting {
        target_name: String,
        from_pier_side: crate::device::PierSide,
        hour_angle: f64,
    },
    StepStarted {
        step: String,
        step_index: u8,
        total_steps: u8,
    },
    StepCompleted {
        step: String,
        duration_secs: Option<f64>,
    },
    StepFailed {
        step: String,
        error: String,
    },
    /// The whole flip, 0-100.
    Progress {
        percent: u8,
    },
    /// An attempt failed and the next is scheduled; `attempt` is the one that
    /// failed, from 1.
    RetryScheduled {
        attempt: u8,
        max_attempts: u8,
        delay_secs: f64,
    },
    Completed {
        new_pier_side: crate::device::PierSide,
        duration_secs: f64,
    },
    /// The flip failed after all retries.
    Failed {
        error: String,
        action_taken: String,
    },
    Aborted {
        reason: String,
    },
}

impl From<&skotiq_sequencer::meridian_events::MeridianFlipEvent> for FlipReport {
    fn from(event: &skotiq_sequencer::meridian_events::MeridianFlipEvent) -> Self {
        use skotiq_sequencer::meridian_events::MeridianFlipEvent as Event;
        let step = |step: &skotiq_sequencer::meridian_events::FlipStep| format!("{step:?}");
        match event {
            Event::Starting {
                target_name,
                from_pier_side,
                hour_angle,
            } => Self::Starting {
                target_name: target_name.clone(),
                from_pier_side: *from_pier_side,
                hour_angle: *hour_angle,
            },
            Event::StepStarted {
                step: s,
                step_index,
                total_steps,
            } => Self::StepStarted {
                step: step(s),
                step_index: *step_index,
                total_steps: *total_steps,
            },
            Event::StepCompleted {
                step: s,
                duration_secs,
            } => Self::StepCompleted {
                step: step(s),
                duration_secs: *duration_secs,
            },
            Event::StepFailed { step: s, error } => Self::StepFailed {
                step: step(s),
                error: error.clone(),
            },
            Event::Progress { percent } => Self::Progress { percent: *percent },
            Event::RetryScheduled {
                attempt,
                max_attempts,
                delay_secs,
            } => Self::RetryScheduled {
                attempt: *attempt,
                max_attempts: *max_attempts,
                delay_secs: *delay_secs,
            },
            Event::Completed {
                new_pier_side,
                duration_secs,
            } => Self::Completed {
                new_pier_side: *new_pier_side,
                duration_secs: *duration_secs,
            },
            Event::Failed {
                error,
                action_taken,
            } => Self::Failed {
                error: error.clone(),
                action_taken: action_taken.clone(),
            },
            Event::Aborted { reason } => Self::Aborted {
                reason: reason.clone(),
            },
        }
    }
}

#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum SequencerEvent {
    Started {
        sequence_name: String,
        /// The plan only takes calibration frames (darks, bias, flats) and
        /// otherwise only cools, warms, parks or homes; dawn safing leaves
        /// such a run alone.
        #[serde(default)]
        calibration_only: bool,
    },
    Paused {
        /// Why the run paused, when the executor knows.
        #[serde(default)]
        pause_cause: Option<SequencerPauseCause>,
        /// The words that go with the cause (see [`SequencerPauseCause`]).
        #[serde(default)]
        pause_detail: Option<String>,
    },
    Resumed,
    /// What the run's end is doing or did, in words its surfaces show: the
    /// plate solves the end waits for, the guiding it stopped. The run's
    /// outcome is its terminal event.
    RunEnding {
        note: String,
    },
    /// A manual action started or stopped holding the paused run. While one
    /// holds it, only the action's own release resumes or skips it.
    ActionHold {
        held: bool,
    },
    Stopped {
        /// The run this terminal belongs to, when the publisher knows it.
        /// Episode identity for the dashboard's stop fold: without it a
        /// bare terminal and a neighboring press are indistinguishable.
        sequence_run_id: Option<i64>,
    },
    Completed,
    /// The run ended in FAILURE. Terminal, and the counterpart of
    /// [`SequencerEvent::Completed`] / [`SequencerEvent::Stopped`].
    ///
    /// This is what drives Dart's `_onTerminalEvent`; `SequencerEvent::Error` is
    /// handled there as a non-terminal mid-run error, so a failure delivered as
    /// `Error` never finalizes the run — `sequence_runs.status` stays `'running'`
    /// with a null `ended_at`, the imaging session stays active, and the next
    /// start is refused with `active_session_exists`.
    Failed {
        error: String,
    },
    NodeStarted {
        node_id: String,
        /// The node's name: the one the operator gave it, else its id.
        node_name: String,
        /// The node's type as a saved sequence spells it (`TakeExposure`,
        /// `CenterTarget`, ...); `None` for a node the run's plan does not
        /// hold.
        node_type: Option<String>,
        /// What an exposure node's frames are (`Light`, `Dark`, ... as the
        /// FITS `IMAGETYP` spells it); `None` for any other node.
        frame_type: Option<String>,
    },
    NodeCompleted {
        node_id: String,
        /// Completion status: "success", "failed", "canceled", or "skipped"
        status: String,
    },
    Progress {
        current: u32,
        total: u32,
    },
    TargetChanged {
        target_name: String,
        /// Right Ascension in hours (0-24), if available from the target header
        ra: Option<f64>,
        /// Declination in degrees (-90 to +90), if available from the target header
        dec: Option<f64>,
    },
    TargetCompleted {
        target_name: String,
    },
    ExposureStarted {
        frame: u32,
        total: u32,
        filter: Option<String>,
        duration_secs: f64,
    },
    ExposureCompleted {
        frame: u32,
        total: u32,
        duration_secs: f64,
    },
    /// Something went wrong, or is worth knowing, short of the run's end.
    /// `kind` says what it means for the run; nothing downstream should work
    /// that out from the severity or the text.
    Error {
        message: String,
        kind: SequencerErrorKind,
        /// Set on the warning line of a happening its decision row announces.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        notice: Option<SequencerNotice>,
    },
    /// A meridian flip finished. Mirrors
    /// `ExecutorEvent::MeridianFlipOutcome`.
    ///
    /// The flip is the most dangerous operation the app runs unattended, so its
    /// verdict rides the wire as this typed variant — consumed by the Dart
    /// run-stats layer, which counts the flip and surfaces a failed post-flip
    /// recenter rather than sniffing either out of a log string.
    MeridianFlipOutcome {
        outcome: FlipOutcome,
        /// Target the flip was performed for.
        target_name: String,
        /// Pier side reported after the flip (`East` / `West` / `Unknown`).
        new_pier_side: String,
        /// Wall-clock seconds for the whole flip, retries included.
        duration_secs: f64,
        /// Attempts made; `> 1` means the flip was DEGRADED.
        attempts: u32,
        /// One `"<step>: <error>"` per failed attempt, oldest first.
        failed_steps: Vec<String>,
        /// Terminal error. `None` on a clean success.
        error: Option<String>,
        /// Failure action executed (`"PauseAndAlert"` / `"AbortAndPark"`).
        action_taken: Option<String>,
    },
    /// A trigger watchdog fired during sequence execution
    TriggerFired {
        /// Unique trigger identifier
        trigger_id: String,
        /// Human-readable trigger name
        trigger_name: String,
        action: SequencerTriggerAction,
        /// Why a park under this trigger ends the night; `None` when it does
        /// not end the night.
        night_end: Option<SequencerNightEnd>,
    },
    /// A step's progress (cooling, autofocus, slewing, a frame of a burst).
    /// A frame verdict, scheduler decision, integration budget, adapted
    /// exposure, plugin payload or photometry result is also its own typed
    /// event below, which is what readers of that fact subscribe to.
    InstructionProgress {
        /// Node ID for mapping progress to the correct tree node
        node_id: String,
        /// Name of the instruction (e.g., "Cool Camera", "Autofocus")
        instruction: String,
        /// Progress percentage (0.0 to 100.0)
        progress_percent: f64,
        /// The step's words, as the run's line and the node row show them.
        detail: String,
        /// What the step reports, by kind.
        report: InstructionProgressDetail,
    },
    /// One dither the run performed: by a node, or by the Dither Interval
    /// trigger when `node_id` is `None`.
    DitherPerformed {
        node_id: Option<String>,
    },
    /// What the frame watch measured of a saved light frame, or a confirmed
    /// obstruction it met: `kind` is `FrameAssessed` or `HorizonObstruction`,
    /// and `payload_json` is that report's fields.
    FrameWatchReport {
        kind: String,
        payload_json: String,
    },

    /// A Smart Exposure plan finished early because its bound DepthLock
    /// goal was achieved. Mirrors `ExecutorEvent::DepthGoalCompleted`; the
    /// numbers are the evidence the verdict rested on, so the run history
    /// can explain the transition without the goal store.
    DepthGoalCompleted {
        node_id: String,
        filter_name: String,
        goal_id: String,
        revision: u64,
        evidence_frames: u32,
        confirmation_frames: u32,
        score: f64,
        threshold: f64,
    },
    /// Image Grading: a frame passed every configured
    /// quality threshold and was saved to the normal output folder.
    /// Mirrors `ProgressDetail::FrameAccepted`.
    FrameAccepted {
        node_id: String,
        /// 1-based frame index within the current TakeExposure burst.
        frame: u32,
        total: u32,
        hfr: Option<f64>,
        eccentricity: Option<f64>,
        star_count: Option<u32>,
        /// Running count of accepted frames for the whole run.
        accepted_total: u32,
        /// Running count of rejected frames for the whole run.
        rejected_total: u32,
        /// on-disk save path of the accepted frame, so
        /// the thumbnail strip can render an inline preview of
        /// accepted frames the same way it already does for rejected
        /// frames via `FrameRejected.reject_path`. `None` for legacy /
        /// non-grading emit sites that did not thread the path through.
        save_path: Option<String>,
        /// Per-frame capture truth, taken from the `FrameContext` the FITS
        /// writer stamped this frame's header from. Dart persists it straight
        /// into `captured_images`, which is why the row and the file agree:
        /// both are written from one struct rather than two independent
        /// reconstructions of the same exposure.
        capture: FrameCaptureMetadata,
    },
    /// Image Grading: a frame failed at least one
    /// quality threshold and was routed to the reject folder. Mirrors
    /// `ProgressDetail::FrameRejected`. A streak of rejects never pauses
    /// the run; this event surfaces the metrics so the
    /// dashboard can render them without parsing.
    FrameRejected {
        node_id: String,
        frame: u32,
        total: u32,
        reason: String,
        hfr: Option<f64>,
        eccentricity: Option<f64>,
        star_count: Option<u32>,
        reject_path: String,
        /// Running consecutive-rejects counter. When this reaches the
        /// configured `max_consecutive_rejects`, the operator is notified
        /// once for the streak; the run carries on.
        consecutive_rejects: u32,
        accepted_total: u32,
        rejected_total: u32,
        // Frame-Failure Forensics ----------------------------
        /// Classified cause label (wire-stable snake_case string from
        /// `LikelyCause::label()`). `None` when the classifier was not
        /// consulted or could not pick a single best guess. Dart maps
        /// this back to its `LikelyCause` enum via
        /// `LikelyCauseExt.fromLabel`.
        likely_cause_label: Option<String>,
        /// Human-readable evidence bullets the dashboard surfaces in
        /// the Forensics panel and Frame Detail dialog. Empty list
        /// when no telemetry was available.
        evidence: Vec<String>,
        /// Sky brightness reading at capture time (mag/arcsec²).
        sky_brightness_at_capture: Option<f64>,
        /// Cloud cover percentage (0-100) at capture time.
        cloud_cover_at_capture: Option<f64>,
        /// Wind speed at capture time (km/h). `None` when no weather
        /// feed is wired through to the sequencer.
        wind_at_capture: Option<f64>,
        /// Guide RMS (arc-seconds) sampled at capture time.
        guide_rms_at_capture: Option<f64>,
        /// Sensor temperature (°C) at capture time.
        sensor_temp_at_capture: Option<f64>,
        /// Per-frame capture truth — see [`SequencerEvent::FrameAccepted`].
        /// A rejected frame is still on disk and still gets a row, so it is
        /// stamped from the same struct.
        capture: FrameCaptureMetadata,
    },
    /// TargetScheduler decision. Mirrors
    /// `ProgressDetail::Scheduler`. The score table is exposed as a
    /// flat `Vec<SchedulerScoreEntry>` so FRB doesn't have to bridge
    /// the internal `SchedulerScoreSummary` type.
    SchedulerDecision {
        node_id: String,
        /// 1-based decision counter for this scheduler instance.
        decision_counter: u32,
        /// `None` when no target cleared `min_score_to_run`.
        picked_target_id: Option<String>,
        picked_target_name: Option<String>,
        /// Picked target's total score (0..=100). `None` when nothing
        /// was picked.
        picked_score: Option<f64>,
        /// Flat score table (runnable first, then by descending total).
        scores: Vec<SchedulerScoreEntry>,
    },
    /// per-target integration budget tick.
    /// Mirrors `ProgressDetail::IntegrationBudget`.
    IntegrationBudget {
        /// The TargetHeader node id this budget belongs to.
        target_id: String,
        /// Filter the credit was applied to (`""` for no-filter cameras).
        filter: String,
        completed_secs: f64,
        budget_secs: f64,
        fraction: f64,
        budget_met: bool,
    },
    /// sky-brightness adaptive exposure decision.
    /// Mirrors `ProgressDetail::ExposureAdjusted`. Emitted before every
    /// exposure burst whenever the adapter was consulted (regardless of
    /// whether the duration actually changed), so the Run Dashboard can
    /// surface live sky brightness + the most recent nominal/adapted
    /// pair and the user understands why the camera is running longer
    /// (or shorter) than configured.
    ExposureAdjusted {
        node_id: String,
        /// Adapted (effective) exposure duration in seconds.
        adapted_secs: f64,
        /// User-configured nominal duration in seconds.
        nominal_secs: f64,
        /// Live sky brightness used in the decision (mag/arcsec²). `None`
        /// when the adapter fell back due to missing telemetry.
        sky_brightness_mag: Option<f64>,
        /// Filter being captured through. `None` for monochrome / no
        /// filter wheel rigs.
        filter: Option<String>,
        /// The reason's wire word, as
        /// `test_fixtures/wire_words/adaptive_exposure_reasons.json` lists them.
        reason: String,
        /// The burst is taken at its planned length.
        unchanged: bool,
    },

    /// Science: per-frame photometry payload from the
    /// `SciencePhotometryInstruction`. Mirrors
    /// `ProgressDetail::PhotometryFrame`. The event log shows it; the science
    /// service measures the saved frames itself.
    PhotometryFrame {
        /// Node ID for mapping progress to the correct tree node.
        node_id: String,
        /// Resolved target designation (e.g. `"V* DY Peg"`).
        target_designation: String,
        /// Reference / comparison star designations used for differential
        /// photometry. Empty when differential photometry is disabled.
        reference_stars: Vec<String>,
        /// 1-based frame index within the current photometry burst.
        frame: u32,
        total: u32,
        filter: String,
        exposure_secs: f64,
        /// Airmass at exposure midpoint. `None` when no WCS / pointing was
        /// available to compute it.
        airmass: Option<f64>,
        /// Measured stellar FWHM (arc-seconds). `None` when the frame yielded
        /// no usable star measurement.
        fwhm_arcsec: Option<f64>,
        /// Signal-to-noise ratio of the target aperture. `None` when not
        /// measured.
        snr: Option<f64>,
        /// Modified Julian Date at exposure midpoint (FITS `MJD-OBS`).
        mjd_obs: f64,
        /// Unix epoch seconds at exposure start.
        frame_start_unix: f64,
        /// True when the frame passed every quality gate
        /// (`PhotometryFrameVerdict::Pass`).
        accepted: bool,
        /// Rejection reason when `accepted == false`
        /// (`PhotometryFrameVerdict::Reject { reason }`); `None` when accepted.
        reject_reason: Option<String>,
        /// True when live reduction was performed for this frame.
        reduce_live: bool,
        /// True when differential photometry was applied for this frame.
        apply_differential: bool,
    },
    /// Science: cadence-violation event emitted whenever the inter-frame
    /// start-to-start gap exceeds the configured ceiling. Mirrors
    /// `ProgressDetail::PhotometryCadenceBroken`. The event log shows it; it
    /// does not end the burst.
    PhotometryCadenceBroken {
        /// Node ID for mapping progress to the correct tree node.
        node_id: String,
        /// 1-based frame index whose start broke the cadence.
        frame: u32,
        total: u32,
        /// Observed start-to-start gap (seconds).
        gap_secs: f64,
        /// Configured maximum allowed gap (seconds).
        max_gap_secs: f64,
        /// Cumulative cadence breaks for the current node run.
        cadence_breaks: u32,
    },
    /// Science: end-of-burst summary for the photometry node. Mirrors
    /// `ProgressDetail::PhotometrySummary`.
    PhotometrySummary {
        /// Node ID for mapping progress to the correct tree node.
        node_id: String,
        target_designation: String,
        filter: String,
        /// Number of frames captured during the burst (accepted + rejected).
        frames_captured: u32,
        /// Total cadence breaks observed during the burst.
        cadence_breaks: u32,
        /// Last rejection reason seen during the burst; `None` when no frame
        /// was rejected.
        last_reject_reason: Option<String>,
    },

    /// A recovery ladder started, moved on, ended recovered (or handed the
    /// mount to the meridian flip), or gave up. Its wire types are
    /// `RecoveryStarted`, `RecoveryProgress`, `RecoveryCompleted` and
    /// `RecoveryGaveUp`, one per stage.
    Recovery {
        stage: RecoveryStage,
        snapshot: RecoverySnapshot,
    },

    // plugin sequence nodes (Rust dispatch)
    //
    // The Rust executor reaches a `NodeType::PluginNode`, registers a
    // pending oneshot for the node id, and emits PluginNodeRequested.
    // The Dart `SequenceExecutor` consumes this event, dispatches to
    // `PluginNodeExecutor.run`, then calls `api_sequencer_plugin_node_finished`
    // to push the verdict back into Rust via
    // `ExecutorCommand::PluginNodeFinished`. The Rust instruction node
    // unblocks with Success or Failure.
    /// the executor is waiting for the Dart side to
    /// dispatch a plugin node and reply with the verdict.
    PluginNodeRequested {
        /// Executor-side node identifier. The reply MUST echo this.
        node_id: String,
        /// Names this visit of the node. The reply MUST echo this.
        request_id: String,
        /// Stable plugin identifier (e.g. `com.example.pushover`).
        plugin_id: String,
        /// Stable per-plugin node type identifier (e.g. `pushover.notify`).
        node_type_id: String,
        /// Opaque JSON payload the plugin author authored on the Dart
        /// side. Rust forwards verbatim.
        config_json: String,
        /// Optional human-readable label. `None` => UI uses
        /// `node_type_id`.
        display_name: Option<String>,
        /// Effective timeout (seconds) the Rust side will wait. Dart
        /// MUST honor this; a longer run on the Dart side will be
        /// timed out by Rust first and surfaced as a failure.
        timeout_secs: u32,
    },
    /// live plugin-node progress payload. Mirrors
    /// `ProgressDetail::PluginNode`. The JSON detail is serialized as a
    /// string at the bridge boundary because FRB does not transport
    /// `serde_json::Value` directly; Dart parses it with
    /// `jsonDecode(detail_json)`.
    PluginNodeProgress {
        node_id: String,
        plugin_id: String,
        node_type_id: String,
        /// Stringified plugin-authored payload. Empty string when the
        /// plugin emitted no payload.
        detail_json: String,
    },

    // Replay Debug: typed decision payload
    /// Replay Debug — a structured decision emitted by the
    /// sequencer (scheduler pick, trigger fire, recovery transition,
    /// frame verdict, adaptive swap, plugin invocation, manual operator
    /// action, or system event). Subscribers persist these to the
    /// `sequence_decisions` Drift table and the Replay screen scrubs
    /// chronologically through them.
    ///
    /// `details_json` is the JSON-stringified payload — FRB does not
    /// bridge `serde_json::Value` directly, so the Dart side does
    /// `jsonDecode(details_json)` to recover the structured map.
    ///
    /// `category` is the stable wire key (`scheduler_pick`,
    /// `trigger_fired`, etc.) — see
    /// `skotiq_sequencer::DecisionCategory::wire_key`.
    DecisionLogged {
        /// ISO-8601 UTC timestamp when the decision was made.
        timestamp_iso: String,
        /// Stable wire key for the underlying DecisionCategory variant.
        category: String,
        /// One-line human-readable summary.
        summary: String,
        /// JSON-stringified opaque details payload.
        details_json: String,
        /// Optional associated node id (scheduler / target / exposure
        /// node).
        #[serde(default, skip_serializing_if = "Option::is_none")]
        node_id: Option<String>,
        /// `sequence_runs.id` this decision belongs to, if the executor
        /// has been stamped with one.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        sequence_run_id: Option<i64>,
        /// Set on the row of a happening the operator is told about once.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        notice: Option<SequencerNotice>,
        /// Set on the rows that record a run's stop.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        stop: Option<SequencerStop>,
    },
}

/// flat scheduler score row exposed across FRB. Mirrors
/// `skotiq_sequencer::node::logic::target_scheduler::SchedulerScoreSummary`
/// but lives in the bridge crate so we don't have to expose the sequencer
/// type to FRB. The Dart side consumes this directly in the run-dashboard
/// scheduler panel.
/// What a running step reports: one kind per `skotiq_sequencer::ProgressDetail`
/// kind. A kind whose fields are a fact of their own carries none here; they
/// travel as that fact's own [`SequencerEvent`].
#[frb]
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum InstructionProgressDetail {
    /// Only the step's words, which the event's `detail` carries.
    Generic,
    /// Exposure burst progress. `frame` is 1-based.
    Exposure {
        frame: u32,
        total: u32,
        duration_secs: f64,
    },
    /// The filter the wheel is on, once a step has put it there.
    Filter { name: String, position: Option<i32> },
    /// A target waits to start: for its start condition, or, when
    /// `altitude_deg` and `floor_deg` are set, to clear the site's altitude
    /// floor in its direction.
    TargetWaiting {
        target: String,
        condition: String,
        altitude_deg: Option<f64>,
        floor_deg: Option<f64>,
    },
    /// The next exposure is held for a meridian flip that would cut it short.
    /// `fires_in_secs` is negative for a flip that is already due.
    FlipHold {
        exposure_secs: f64,
        fires_in_secs: f64,
        hour_angle_hours: f64,
        threshold_min: f64,
    },
    /// A Center step. `attempt` is 0 on the step's opening and closing
    /// reports; the solved position is set on the report of a solve.
    Center {
        attempt: u32,
        max_attempts: u32,
        last_separation_arcsec: Option<f64>,
        solved_ra_hours: Option<f64>,
        solved_dec_degrees: Option<f64>,
    },
    /// An autofocus sweep at its latest measured point. `step` is 1-based.
    Autofocus {
        step: u32,
        total_steps: u32,
        current_hfr: Option<f64>,
        star_count: Option<u32>,
    },
    /// A cool or warm step. A field is `None` on a report that did not read it.
    Thermal {
        current_temp_c: Option<f64>,
        target_temp_c: Option<f64>,
        cooler_power_percent: Option<f64>,
    },
    /// A flip attempt failed and the next one is scheduled.
    MeridianFlipRetry {
        failed_attempt: u32,
        max_attempts: u32,
        retry_in_secs: f64,
    },
    /// A Smart Exposure step. `plan_index` counts from 0; `frame_in_plan` is
    /// the frames done of `total_frames` for `current_filter`.
    SmartExposure {
        current_filter: String,
        plan_index: u32,
        total_plans: u32,
        frame_in_plan: u32,
        total_frames: u32,
    },
    /// The adaptive exposure decision a burst starts with; also sent as
    /// [`SequencerEvent::ExposureAdjusted`].
    ExposureAdjusted {
        adapted_secs: f64,
        nominal_secs: f64,
        sky_brightness_mag: Option<f64>,
        filter: Option<String>,
        /// The reason's wire word, as
        /// `test_fixtures/wire_words/adaptive_exposure_reasons.json` lists them.
        reason: String,
        unchanged: bool,
    },
    /// A step of a running meridian flip.
    MeridianFlip { report: FlipReport },
    /// A polar alignment step's status: what the rig is doing, since when
    /// (milliseconds since the Unix epoch) and how long that is meant to
    /// take, so the step's timers tick.
    PolarAlignment {
        activity: Option<crate::event::imaging::PolarAlignActivity>,
        since_unix_ms: i64,
        duration_secs: Option<f64>,
        /// The measurement point (1-3), 0 before the first and while
        /// adjusting.
        point: i32,
        /// The adjustment frame, from 1; 0 while measuring.
        iteration: u32,
    },
    /// See [`SequencerEvent::FrameAccepted`].
    FrameAccepted,
    /// See [`SequencerEvent::FrameRejected`].
    FrameRejected,
    /// See [`SequencerEvent::SchedulerDecision`].
    Scheduler,
    /// See [`SequencerEvent::IntegrationBudget`].
    IntegrationBudget,
    /// See [`SequencerEvent::PluginNodeProgress`].
    PluginNode,
    /// See [`SequencerEvent::PhotometryFrame`].
    PhotometryFrame,
    /// See [`SequencerEvent::PhotometryCadenceBroken`].
    PhotometryCadenceBroken,
    /// See [`SequencerEvent::PhotometrySummary`].
    PhotometrySummary,
}

/// Where a recovery ladder is.
#[frb]
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum RecoveryStage {
    /// The run just turned `Recovering`.
    Started,
    /// An attempt started or ended, or the phase changed, inside the ladder.
    Progress,
    /// The ladder recovered the run, or handed the mount to the meridian
    /// flip (the snapshot's phase is then `Waiting`).
    Completed,
    /// The ladder ran out of attempts or time, or the operator aborted it.
    GaveUp { aborted_by_user: bool },
}

/// A recovery ladder as it stands: the sequencer's `RecoveryContext` with its
/// times as RFC 3339 text.
#[frb]
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RecoverySnapshot {
    pub started_at_iso: String,
    /// The `RecoveryCause` variant name (`GuideStarLost`, `SlewFailed`, ...).
    pub cause_kind: String,
    /// The label of a `Custom` cause; `None` for every other cause.
    pub cause_custom_label: Option<String>,
    pub last_attempt_at_iso: Option<String>,
    /// 1-based; 0 before the first attempt.
    pub attempt_count: u32,
    pub max_attempts: u32,
    pub retry_interval_secs: f64,
    pub max_duration_secs: f64,
    /// The `RecoveryPhase` wire word (`Waiting`, `Attempting`, `Recovered`,
    /// `GaveUp`).
    pub phase: String,
    pub last_error: Option<String>,
}

#[frb]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SchedulerScoreEntry {
    pub target_id: String,
    pub target_name: String,
    /// Total score (0..=100) the scheduler computed.
    pub total_score: f64,
    /// True when the target was eligible to run (cleared
    /// `min_score_to_run` and any altitude / window gates).
    pub runnable: bool,
    /// Human-readable reason, populated when `runnable == false`
    /// (e.g. "below altitude limit", "before start window").
    pub reason: Option<String>,
}

/// Per-frame capture truth carried across FRB on the frame events. Mirrors
/// `skotiq_sequencer::scheduling::FrameCaptureMetadata` field for field,
/// living in the bridge crate for the same reason [`SchedulerScoreEntry`] does.
///
/// Every one of these values is already in the FITS header the sequencer wrote
/// for the same exposure. Shipping them on the event is what lets Dart write
/// the `captured_images` row from the header's own source instead of
/// reconstructing a second, thinner version of the frame from the sequence
/// tree — the reconstruction that left rows with NULL gain, offset, sensor
/// temperature, pointing, focuser position and rotator angle.
#[frb]
#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
pub struct FrameCaptureMetadata {
    pub gain: Option<i32>,
    /// `gain` is an ISO speed (a DSLR or mirrorless frame).
    #[serde(default)]
    pub gain_is_iso: bool,
    pub offset: Option<i32>,
    pub sensor_temp_c: Option<f64>,
    pub cooler_power_percent: Option<f64>,
    /// Mount right ascension in HOURS, matching `captured_images.mount_ra`.
    /// The FITS `RA` card is degrees; do not copy this into a degrees-valued
    /// field without multiplying by 15.
    pub mount_ra_hours: Option<f64>,
    pub mount_dec_degrees: Option<f64>,
    pub mount_altitude_deg: Option<f64>,
    pub mount_azimuth_deg: Option<f64>,
    /// `"East"` / `"West"`, or `None` when no mount answered.
    pub pier_side: Option<String>,
    pub focuser_position: Option<i32>,
    pub focuser_temperature_c: Option<f64>,
    pub rotator_angle_deg: Option<f64>,
    /// The guide RMS the guider showed when the frame was saved, per axis and
    /// total, in guide-camera pixels: the frame's `guiding_rms_*` columns.
    #[serde(default)]
    pub guide_rms_ra_px: Option<f64>,
    #[serde(default)]
    pub guide_rms_dec_px: Option<f64>,
    #[serde(default)]
    pub guide_rms_total_px: Option<f64>,
    pub exposure_secs: f64,
    pub bin_x: u32,
    pub bin_y: u32,
    /// "Light" / "Dark" / "Flat" / "Bias" — the FITS `IMAGETYP` string.
    pub frame_type: String,
    pub target_id: Option<String>,
}

impl From<&skotiq_sequencer::scheduling::FrameCaptureMetadata> for FrameCaptureMetadata {
    fn from(m: &skotiq_sequencer::scheduling::FrameCaptureMetadata) -> Self {
        Self {
            gain: m.gain,
            gain_is_iso: m.gain_is_iso,
            offset: m.offset,
            sensor_temp_c: m.sensor_temp_c,
            cooler_power_percent: m.cooler_power_percent,
            mount_ra_hours: m.mount_ra_hours,
            mount_dec_degrees: m.mount_dec_degrees,
            mount_altitude_deg: m.mount_altitude_deg,
            mount_azimuth_deg: m.mount_azimuth_deg,
            pier_side: m.pier_side.clone(),
            focuser_position: m.focuser_position,
            focuser_temperature_c: m.focuser_temperature_c,
            rotator_angle_deg: m.rotator_angle_deg,
            guide_rms_ra_px: m.guide_rms.map(|rms| rms.ra),
            guide_rms_dec_px: m.guide_rms.map(|rms| rms.dec),
            guide_rms_total_px: m.guide_rms.map(|rms| rms.total),
            exposure_secs: m.exposure_secs,
            bin_x: m.bin_x,
            bin_y: m.bin_y,
            frame_type: m.frame_type.clone(),
            target_id: m.target_id.clone(),
        }
    }
}

#[cfg(test)]
mod flip_report_tests {
    use super::FlipReport;
    use skotiq_sequencer::meridian_events::{FlipStep, MeridianFlipEvent};

    #[test]
    fn a_flip_step_is_named_as_the_flip_executor_spells_it() {
        let report = FlipReport::from(&MeridianFlipEvent::StepStarted {
            step: FlipStep::PlateSolvingAndCentering,
            step_index: 5,
            total_steps: 9,
        });
        let FlipReport::StepStarted { step, .. } = report else {
            panic!("a step start, got {report:?}");
        };
        let spelled = serde_json::to_value(FlipStep::PlateSolvingAndCentering).unwrap();
        assert_eq!(spelled, step.as_str());
    }
}
