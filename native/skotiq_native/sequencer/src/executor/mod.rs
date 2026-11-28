//! Sequence execution engine.
//!
//! This module owns the [`SequenceExecutor`] struct, its constructor, the
//! policy constants and the free-standing helpers the run tasks share.
//!
//! Submodules:
//!   * [`run_state`]    — the run-state cell: state, progress, events.
//!   * [`lifecycle`]    — operator pause/resume/stop/skip/recovery-button.
//!   * [`recovery`]     — recovery state-machine snapshot accessors.
//!   * [`setup`]        — pre-start `set_*` wiring and post-run `reset`.
//!   * [`loading`]      — sequence load + read-only totals/order walks.
//!   * [`run_config`]   — the operator's settings and the one path that
//!     changes them.
//!   * [`runtime_config`] — the settings surface the app pushes through.
//!   * [`checkpoint`]   — crash-recovery save/load/resume surface.
//!   * [`decision`]     — structured-decision logging surface.
//!   * [`start`]        — the run supervisor and its tasks.

mod checkpoint;
mod checkpoint_writer;
mod decision;
mod lifecycle;
mod loading;
mod recovery;
mod run_config;
mod run_site;
mod run_state;
mod runtime_config;
mod setup;

use crate::device_ops::SharedDeviceOps;
use crate::node::instructions::autofocus::autofocus_detail;
use crate::node::{
    CloudMotionSnapshot, ExecutionContext, Node, ProgressDetail, ProgressUpdate, RuntimeNode,
};
#[cfg(test)]
use crate::triggers::{camera_driving_trigger_action, claim_camera_for_trigger_action};
use crate::triggers::{
    ParkSetting, StandardTrigger, Trigger, TriggerCameraClaim, TriggerManager, TriggerOrigin,
    TriggerState,
};
use crate::{
    NodeDefinition, NodeId, NodeStatus, NodeType, RecoveryAction, SafetyFailMode,
    SequenceDefinition, TriggerType,
};
use futures::FutureExt;
use parking_lot::RwLock as StdRwLock;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::panic::AssertUnwindSafe;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tokio::sync::{broadcast, mpsc, oneshot, watch, RwLock};

pub use crate::triggers::{trigger_recovery_cause, OBSTRUCTION_TRIGGER_ID};
const DEFAULT_SAFETY_CHECK_INTERVAL_SECS: u64 = 30;

/// Summary line of the decision row written when an autofocus does not
/// converge and the run carries on at the pre-autofocus position: a trigger's
/// refocus, an Autofocus node, a recovery node's refocus, an exposure trigger's
/// refocus and the post-flip refocus all write it. The app raises its
/// "Autofocus failed — continuing" notification from the row's
/// [`crate::decision::RunNotice::AutofocusContinued`].
pub const AUTOFOCUS_TRIGGER_CONTINUED_SUMMARY: &str =
    "Autofocus failed — continuing with last-good focus";

/// Summary line of the decision row written when a trigger-fired autofocus
/// stopped guiding for its sweep and could not prove guiding running again, so
/// the run is held for the operator instead of exposing unguided.
pub const AUTOFOCUS_TRIGGER_UNGUIDED_HOLD_SUMMARY: &str =
    "Autofocus left the guider stopped — run held, no unguided frames";

/// Default staleness window for the Dart weather verdict. The app re-sends its
/// verdict every minute and on every change, so six minutes is several missed
/// sends, not one late one.
const DEFAULT_WEATHER_VERDICT_STALENESS_SECS: u64 = 360;

/// Default for how long the sky must read safe before a weather hold ends: the
/// app's "required safe duration" until it pushes its own.
pub const DEFAULT_WEATHER_RESUME_AFTER_SAFE_SECS: u64 = 300;

pub use crate::recovery::{
    GUIDE_STAR_RECHECK_SECS, TRACKING_RECHECK_MAX_SECS, TRACKING_RECHECK_SECS,
    WEATHER_HOLD_CHECK_SECS, WEATHER_HOLD_NOMINAL_SPAN_SECS,
};

/// A weather hold at least this long recenters on the target before imaging
/// again: guided or not, an unguided mount drifts over that time.
pub const WEATHER_HOLD_RECENTER_AFTER_SECS: f64 = 15.0 * 60.0;

mod failure_cause;
mod flip_request;
mod monitoring;
mod mount_fault;
mod preflight;
mod recovery_ops;
mod start;
pub use start::StartError;
mod trigger_context;
mod types;

use crate::instructions::RunRig;
use checkpoint_writer::{CheckpointSources, CheckpointWriter};
pub use lifecycle::{HoldEnd, RunCommandError, RunStopping, StopOrigin};
pub use monitoring::*;
pub(crate) use preflight::*;
pub(crate) use recovery_ops::*;
pub use run_config::{
    ArchiveFormat, CameraFileSaving, FrameFormat, RunConfig, RunConfigStore,
    DEFAULT_CENTERING_TOLERANCE_ARCSEC,
};
use run_config::{RunStaging, SkyFeed};
pub use run_site::RunSite;
pub use run_state::PauseCause;
pub(crate) use run_state::{RunCell, RunControl};
use trigger_context::*;
pub use types::*;

/// The sequence executor manages running a sequence
pub struct SequenceExecutor {
    sequence: Option<SequenceDefinition>,
    /// The executor state, the progress snapshot and the event stream.
    run_state: RunCell,
    commands: RunCommands,
    /// Turns true when the spawned run has ended: instruction cancellation
    /// cleanup (including camera exposure abort), the stopping phase and
    /// terminal event emission are finished. Every stop request waits on it
    /// before a stop is confirmed.
    run_completion_rx: Option<watch::Receiver<bool>>,
    is_cancelled: Arc<AtomicBool>,
    root_node: Option<Box<dyn Node>>,
    /// Device operations handler - None indicates no device ops have been configured.
    /// Device ops MUST be set via set_device_ops() before starting a sequence.
    device_ops: Option<SharedDeviceOps>,
    devices: Arc<StdRwLock<AssignedDevices>>,
    /// Base save path for images
    pub save_path: Option<std::path::PathBuf>,
    /// Trigger manager for monitoring conditions
    trigger_manager: Arc<RwLock<TriggerManager>>,
    /// Checkpoint manager for crash recovery.
    /// stored behind an `Arc` so the streaming-checkpoint task
    /// (spawned inside `start()`) shares the SAME instance — including its
    /// `info_cache` — instead of constructing a second
    /// `CheckpointManager::new(checkpoint_dir)` that bypasses the cache and
    /// causes UI staleness on `has_recoverable_checkpoint`.
    checkpoint_manager: Option<Arc<crate::checkpoint::CheckpointManager>>,
    /// The run in flight, or the last one, until another sequence is loaded.
    run: Option<Arc<start::Run>>,
    /// DepthLock verdict source handed to every run's `ExecutionContext`.
    /// Installed by the host via [`Self::set_depth_goal_ops`]; `None` keeps
    /// bound plans count-bounded.
    depth_goal_ops: Option<crate::depth_goal::SharedDepthGoalOps>,
    current_checkpoint: Option<crate::checkpoint::SessionCheckpoint>,
    /// `resume_from_checkpoint` prepared the loaded sequence to resume, and
    /// the next `start()` is that resume. Loading another sequence cancels
    /// it; `start()` consumes it.
    resume_prepared: bool,
    /// The operator's settings, shared with the run's tasks.
    settings: RunConfigStore,
    /// What the next start consumes.
    staging: RunStaging,
    /// The live sky readings the app feeds in.
    sky: SkyFeed,
    /// The defect map the host loaded for the connected camera, shared with
    /// each run's contexts. `None` means no correction.
    defect_map_apply: Arc<RwLock<Option<DefectMapApplyState>>>,
    /// Recovery Mode — shared atomic flags that let the operator
    /// punch through the wait timer ("Try Now") or exit the loop ("Abort")
    /// without blocking on a mutex. Cloned into the spawned executor task
    /// so the recovery-loop driver sees the same atomic the public
    /// `recovery_try_now()` / `recovery_abort()` methods write.
    recovery_signals: Arc<crate::recovery::RecoverySignals>,
    /// Recovery Mode — most recent in-flight `RecoveryContext`.
    /// `None` whenever the executor is not in `Recovering`. Cloned for
    /// the `ExecutorEvent::Recovery*` events so the dashboard banner sees
    /// the same snapshot the executor sees.
    current_recovery: Arc<StdRwLock<Option<crate::recovery::RecoveryContext>>>,
    /// Recovery Mode — log of every completed recovery loop so the
    /// post-session report can render attempts/cause/duration/outcome.
    /// Trimmed at construction-time so a marathon run with hundreds of
    /// recoveries (something is very wrong then…) doesn't blow up memory.
    recovery_history: Arc<StdRwLock<Vec<crate::recovery::RecoveryHistoryEntry>>>,
    /// Replay Debug — structured decision broadcast channel. Every
    /// scheduler pick, trigger firing, recovery transition, frame verdict,
    /// adaptive swap, plugin invocation, manual operator action, and
    /// system event flows through this sender. The bridge layer
    /// subscribes via [`SequenceExecutor::subscribe_decisions`] and routes
    /// the events to the `SequencerEvent::DecisionLogged` typed payload
    /// + the `sequence_decisions` persistence table.
    decision_tx: crate::decision::DecisionSender,
    /// Replay Debug — the currently-active `sequence_runs.id` (set
    /// from the bridge via [`SequenceExecutor::set_active_sequence_run_id`]
    /// after the Dart side inserts the row). Stamped into every emitted
    /// `DecisionEvent` so the replay screen can filter by run without
    /// joining on a wall-clock window.
    active_sequence_run_id: Arc<StdRwLock<Option<i64>>>,
    /// The adaptive-swap accounting the dashboard reads, shared with each
    /// run's context.
    shared_adaptive_swap_state: Arc<RwLock<crate::node::context::AdaptiveSwapRuntimeState>>,
}

impl SequenceExecutor {
    pub fn new() -> Self {
        let (event_tx, _) = broadcast::channel(256);
        let (decision_tx, _) =
            broadcast::channel(crate::decision::DEFAULT_DECISION_CHANNEL_CAPACITY);
        let mut trigger_manager = TriggerManager::new();
        // Seed the standard safety triggers (HFR, weather, altitude limit, meridian
        // flip, etc.) at construction so a sequence loaded without an explicit
        // trigger config — e.g. headless API runs or first-launch users — still has
        // a baseline of unattended-imaging protections.
        trigger_manager.create_standard_triggers();

        Self {
            sequence: None,
            run_state: RunCell::new(event_tx),
            commands: RunCommands::default(),
            run_completion_rx: None,
            is_cancelled: Arc::new(AtomicBool::new(false)),
            root_node: None,
            device_ops: None,
            devices: Arc::default(),
            save_path: None,
            trigger_manager: Arc::new(RwLock::new(trigger_manager)),
            checkpoint_manager: None,
            run: None,
            depth_goal_ops: None,
            current_checkpoint: None,
            resume_prepared: false,
            settings: RunConfigStore::default(),
            staging: RunStaging::default(),
            sky: SkyFeed::new(),
            defect_map_apply: Arc::new(RwLock::new(None)),
            recovery_signals: Arc::new(crate::recovery::RecoverySignals::new()),
            current_recovery: Arc::new(StdRwLock::new(None)),
            recovery_history: Arc::new(StdRwLock::new(Vec::new())),
            decision_tx,
            active_sequence_run_id: Arc::new(StdRwLock::new(None)),
            shared_adaptive_swap_state: Arc::new(RwLock::new(
                crate::node::context::AdaptiveSwapRuntimeState::default(),
            )),
        }
    }

    async fn prepare_sequence_recovery_triggers(&self) -> Result<HashMap<String, NodeId>, String> {
        let Some(sequence) = &self.sequence else {
            return Ok(HashMap::new());
        };

        let specs = sequence_recovery_trigger_specs(sequence);
        let mut custom_branches = HashMap::new();
        let mut manager = self.trigger_manager.write().await;

        let stale_ids: Vec<String> = manager
            .triggers()
            .iter()
            .filter(|trigger| trigger.origin().is_recovery_node())
            .map(|trigger| trigger.id.clone())
            .collect();
        for trigger_id in stale_ids {
            manager.remove_trigger(&trigger_id);
        }

        for spec in specs {
            if let Some(node_id) = &spec.custom_branch_node_id {
                custom_branches.insert(spec.trigger_id.clone(), node_id.clone());
            }

            manager.add_trigger(Trigger::for_recovery_node(
                &spec.node_id,
                spec.trigger_name,
                spec.trigger_type,
                spec.recovery_action,
            ));
        }

        Ok(custom_branches)
    }

    pub async fn get_state(&self) -> ExecutorState {
        self.run_state.get()
    }

    pub fn handle(&self) -> ExecutorHandle {
        ExecutorHandle {
            run_state: self.run_state.clone(),
            settings: self.settings.clone(),
            trigger_manager: self.trigger_manager.clone(),
            commands: self.commands.clone(),
            decision_tx: self.decision_tx.clone(),
            active_sequence_run_id: self.active_sequence_run_id.clone(),
            devices: self.devices.clone(),
            sky: self.sky.clone(),
            defect_map_apply: self.defect_map_apply.clone(),
            recovery_signals: self.recovery_signals.clone(),
            current_recovery: self.current_recovery.clone(),
            recovery_history: self.recovery_history.clone(),
            shared_adaptive_swap_state: self.shared_adaptive_swap_state.clone(),
        }
    }

    /// The devices the next run drives.
    pub fn devices(&self) -> AssignedDevices {
        self.devices.read().clone()
    }

    pub fn get_progress(&self) -> SequenceProgress {
        self.run_state.progress()
    }

    /// The name of the loaded plan.
    pub fn sequence_name(&self) -> Option<&str> {
        self.sequence
            .as_ref()
            .map(|sequence| sequence.name.as_str())
    }

    /// Whether the loaded plan only takes calibration frames, the rule that
    /// keeps the light-frame triggers off its run.
    pub fn runs_calibration_only(&self) -> bool {
        self.sequence
            .as_ref()
            .is_some_and(start::calibration_run::is_calibration_only)
    }

    /// Write the sequence's totals into the progress snapshot. Indeterminate
    /// totals (unbounded loops, an engaged integration budget) have no finite
    /// ETA, so they read as zero with no estimate.
    fn publish_totals(&self, sequence: &SequenceDefinition) {
        let (total_exposures, total_integration, indeterminate) = self.calculate_totals(sequence);
        self.run_state.update_progress(|progress| {
            if indeterminate {
                progress.total_exposures = 0;
                progress.total_integration_secs = 0.0;
                progress.estimated_remaining_secs = None;
            } else {
                progress.total_exposures = total_exposures;
                progress.total_integration_secs = total_integration;
            }
        });
    }
}

impl Default for SequenceExecutor {
    fn default() -> Self {
        Self::new()
    }
}

/// The parts of an executor that callers outside a run read and change
/// without holding the executor: the run's state, progress and events, the
/// operator's settings and commands to the run (pause, skip, recovery), the
/// sky feed, the defect map and the recovery record. Each has its own lock, so
/// none of them waits behind a start, a stop or each other. The executor itself
/// is taken for what it owns: the loaded sequence, the run, its wiring and its
/// checkpoint.
#[derive(Clone)]
pub struct ExecutorHandle {
    run_state: RunCell,
    settings: RunConfigStore,
    trigger_manager: Arc<RwLock<TriggerManager>>,
    commands: RunCommands,
    decision_tx: crate::decision::DecisionSender,
    active_sequence_run_id: Arc<StdRwLock<Option<i64>>>,
    devices: Arc<StdRwLock<AssignedDevices>>,
    sky: SkyFeed,
    defect_map_apply: Arc<RwLock<Option<DefectMapApplyState>>>,
    recovery_signals: Arc<crate::recovery::RecoverySignals>,
    current_recovery: Arc<StdRwLock<Option<crate::recovery::RecoveryContext>>>,
    recovery_history: Arc<StdRwLock<Vec<crate::recovery::RecoveryHistoryEntry>>>,
    shared_adaptive_swap_state: Arc<RwLock<crate::node::context::AdaptiveSwapRuntimeState>>,
}

/// The devices the host assigned to the executor's runs, by role: the
/// canonical `driver:vendor:id` strings device dispatch uses. The executor and
/// its handle share them, so a reader outside a run (the motion guard's
/// recovery frame) never waits for the executor.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct AssignedDevices {
    pub camera_id: Option<String>,
    pub mount_id: Option<String>,
    pub focuser_id: Option<String>,
    pub filterwheel_id: Option<String>,
    pub rotator_id: Option<String>,
    pub dome_id: Option<String>,
    pub cover_calibrator_id: Option<String>,
}

/// The command channel of the run in progress, `None` between runs. The
/// executor and its handle share it, so a run can be told something without
/// taking the executor.
#[derive(Clone, Default)]
pub(crate) struct RunCommands(Arc<StdRwLock<Option<mpsc::Sender<ExecutorCommand>>>>);

impl RunCommands {
    pub(crate) fn sender(&self) -> Option<mpsc::Sender<ExecutorCommand>> {
        self.0.read().clone()
    }

    pub(crate) fn set(&self, sender: Option<mpsc::Sender<ExecutorCommand>>) {
        *self.0.write() = sender;
    }

    pub(crate) fn take(&self) -> Option<mpsc::Sender<ExecutorCommand>> {
        self.0.write().take()
    }
}

impl ExecutorHandle {
    pub fn state(&self) -> ExecutorState {
        self.run_state.get()
    }

    /// The devices the executor's runs drive.
    pub fn devices(&self) -> AssignedDevices {
        self.devices.read().clone()
    }

    pub fn progress(&self) -> SequenceProgress {
        self.run_state.progress()
    }

    /// The current operator settings.
    pub fn run_config(&self) -> RunConfig {
        self.settings.snapshot()
    }

    /// Replace the operator settings. Each section that differs from the
    /// current value takes effect and is announced once; equal sections do
    /// nothing. A value that fails [`RunConfig::validate`] changes nothing
    /// and is refused with the reason.
    pub async fn apply_run_config(&self, config: RunConfig) -> Result<(), String> {
        self.settings
            .apply(config, &self.trigger_manager, &self.run_state)
            .await
    }

    /// Change some of the operator settings, on the terms of
    /// [`Self::apply_run_config`].
    pub async fn update_run_config(&self, edit: impl FnOnce(&mut RunConfig)) -> Result<(), String> {
        self.settings
            .update(&self.trigger_manager, &self.run_state, edit)
            .await
    }
}

struct GlobalExecutor {
    executor: Arc<RwLock<SequenceExecutor>>,
    handle: ExecutorHandle,
}

static EXECUTOR: std::sync::OnceLock<GlobalExecutor> = std::sync::OnceLock::new();

fn global_executor() -> &'static GlobalExecutor {
    EXECUTOR.get_or_init(|| {
        let executor = SequenceExecutor::new();
        let handle = executor.handle();
        GlobalExecutor {
            executor: Arc::new(RwLock::new(executor)),
            handle,
        }
    })
}

/// The process's executor. Take it for write only to change what the
/// executor itself holds (the loaded sequence, the run, its wiring), and only
/// briefly; read status and change settings through [`executor_handle`].
pub fn get_executor() -> &'static Arc<RwLock<SequenceExecutor>> {
    &global_executor().executor
}

/// The handle of the process's executor.
pub fn executor_handle() -> &'static ExecutorHandle {
    &global_executor().handle
}

/// What a trigger-fired autofocus failure costs the run, and therefore what the
/// run is allowed to do next.
///
/// Both variants arrive as the same `NodeStatus::Failure`; only the result's
/// [`crate::instructions::Setback::GuidingNotRestored`] separates them.
/// Collapsing them is what let a live run keep exposing 180 s lights after its
/// own log had said `CRITICAL CLEANUP FAILURE: guider accepted resume but did
/// not report guiding` — three frames, all trailed past the grader's limit, all
/// rejected, zero accepted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum AutofocusTriggerFailureCost {
    /// The curve fit missed. The focuser is back where it started and the next
    /// frames are at worst slightly soft — cullable in the morning, and cheaper
    /// than spending the rest of a clear night stopped.
    SoftFramesOnly,
    /// The sweep stopped the guider and could not prove it running again. Every
    /// subsequent light is taken on an unguided mount, so every subsequent
    /// light trails. Nothing about waiting fixes this, and no further frame is
    /// worth taking until a human or a guider restart resolves it.
    EveryFrameUnguided,
}

/// Classify a failed trigger-fired autofocus. The setback is stamped by the
/// autofocus cleanup itself, which is the only code that knows it stopped the
/// guider and did not get it back.
pub(crate) fn autofocus_trigger_failure_cost(
    result: &crate::instructions::InstructionResult,
) -> AutofocusTriggerFailureCost {
    if result.setback == Some(crate::instructions::Setback::GuidingNotRestored) {
        AutofocusTriggerFailureCost::EveryFrameUnguided
    } else {
        AutofocusTriggerFailureCost::SoftFramesOnly
    }
}

/// What the run records and tells the operator when a TRIGGER-fired autofocus
/// stopped the guider and could not restart it.
pub(crate) struct AutofocusUnguidedHold {
    /// Replay row (`SystemEvent`) naming why the run stopped taking frames.
    pub(crate) decision: crate::decision::DecisionEvent,
    /// One-line notice for the run's error feed / push.
    pub(crate) operator_message: String,
}

/// Build the hold record for a trigger autofocus that left the guider stopped.
///
/// Wording rule: say what the run DID (stopped taking frames), what it did NOT
/// do (touch the mount), and what clears it (a human, or restarting the
/// guider). The message the owner actually saw for this failure was `Change
/// Filter failed: Operation cancelled`, which named neither the cause nor the
/// consequence.
pub(crate) fn autofocus_trigger_unguided_hold(
    trigger_id: &str,
    trigger_name: &str,
    reason: &str,
    position_after: Option<i32>,
) -> AutofocusUnguidedHold {
    let decision = crate::decision::DecisionEvent::new(
        crate::decision::DecisionCategory::SystemEvent,
        AUTOFOCUS_TRIGGER_UNGUIDED_HOLD_SUMMARY.to_string(),
        serde_json::json!({
            "trigger_id": trigger_id,
            "trigger_name": trigger_name,
            "reason": reason,
            "focuser_position_after": position_after,
            "held_for_operator": true,
        }),
    );

    let operator_message = format!(
        "Autofocus trigger '{trigger_name}' stopped guiding for its sweep and could not get it \
         back ({reason}). The run is PAUSED before the next frame — an unguided light trails and \
         would only be rejected. Nothing has been moved or closed. Restart guiding and press \
         Resume."
    );

    AutofocusUnguidedHold {
        decision,
        operator_message,
    }
}

/// What the run records and tells the operator about a happening it carries
/// on through: an autofocus that did not converge, a quality problem.
pub(crate) struct ContinuedHappening {
    /// Replay row (`SystemEvent`) the app raises the notification from; it
    /// carries the notice.
    pub(crate) decision: crate::decision::DecisionEvent,
    /// One-line notice for the run's warnings.
    pub(crate) operator_message: String,
    notice: crate::decision::RunNotice,
}

/// The run's warning line for a continued happening, marked with the notice its
/// decision row carries so the app lists it without telling it a second time.
pub(crate) struct NoticeLine {
    notice: crate::decision::RunNotice,
    pub(crate) message: String,
}

impl NoticeLine {
    pub(crate) fn into_event(self) -> ExecutorEvent {
        ExecutorEvent::NoticedWarning {
            notice: self.notice,
            message: self.message,
        }
    }
}

impl ContinuedHappening {
    fn new(
        notice: crate::decision::RunNotice,
        decision: crate::decision::DecisionEvent,
        operator_message: String,
    ) -> Self {
        Self {
            decision: decision.with_notice(notice.clone()),
            operator_message,
            notice,
        }
    }

    /// The decision row and the warning line, to be sent where the run sends
    /// each.
    pub(crate) fn split(self) -> (crate::decision::DecisionEvent, NoticeLine) {
        (
            self.decision,
            NoticeLine {
                notice: self.notice,
                message: self.operator_message,
            },
        )
    }
}

/// The continuation record for any autofocus that did not converge while the
/// run carries on. `source` names it in the operator's notice ("Autofocus
/// 'Refocus'", "Post-flip autofocus"), and the fields of `context` are added to
/// the decision row's details.
pub(crate) fn autofocus_failure_continuation(
    source: &str,
    context: serde_json::Value,
    reason: &str,
    position_before: Option<i32>,
    position_after: Option<i32>,
    origin_restored: Option<bool>,
) -> ContinuedHappening {
    let mut details = serde_json::json!({
        "source": source,
        "reason": reason,
        "focuser_position_before": position_before,
        "focuser_position_after": position_after,
        "pre_autofocus_position_restored": origin_restored,
    });
    if let (Some(details), serde_json::Value::Object(context)) = (details.as_object_mut(), context)
    {
        details.extend(context);
    }
    let decision = crate::decision::DecisionEvent::new(
        crate::decision::DecisionCategory::SystemEvent,
        AUTOFOCUS_TRIGGER_CONTINUED_SUMMARY.to_string(),
        details,
    );

    let at_position = position_after
        .map(|p| format!("position {p}"))
        .unwrap_or_else(|| "an unreadable position".to_string());
    let operator_message = match origin_restored {
        Some(false) => format!(
            "{source} did not converge ({reason}) and the focuser could NOT be returned to its \
             pre-autofocus position — it is at {at_position}. Imaging continues, but check \
             focus before trusting these frames."
        ),
        Some(true) => format!(
            "{source} did not converge ({reason}). The focuser was returned to {at_position} \
             and imaging continues on the last-good focus."
        ),
        None => format!(
            "{source} did not converge ({reason}). The focuser is at {at_position} and imaging \
             continues on the last-good focus."
        ),
    };

    ContinuedHappening::new(
        crate::decision::RunNotice::AutofocusContinued,
        decision,
        operator_message,
    )
}

/// Summary of the decision row written when a run has a target and no
/// observing site.
pub const NO_OBSERVING_SITE_SUMMARY: &str =
    "No observing site — the altitude floor and the meridian flip are off";

/// The notice for a run that has a target and no observing site: nothing can
/// say how high the target stands or when it crosses the meridian, so the run
/// does not hold it to the altitude floor and does not flip the mount.
pub(crate) fn no_observing_site_continuation() -> ContinuedHappening {
    let source = "No observing site";
    let problem = "the altitude floor and the meridian flip are off for this run, because \
                   neither can be worked out without the site. Set the site in Settings > \
                   Location; the run takes it at once.";
    ContinuedHappening::new(
        crate::decision::RunNotice::ProblemNoticed {
            source: source.to_string(),
            problem: problem.to_string(),
        },
        crate::decision::DecisionEvent::new(
            crate::decision::DecisionCategory::SystemEvent,
            NO_OBSERVING_SITE_SUMMARY.to_string(),
            serde_json::json!({ "source": source, "problem": problem }),
        ),
        format!("{source}: {problem}"),
    )
}

/// Summary of the decision row written when the software judged something bad
/// — guiding, pointing or settling — and the run carried on because the
/// operator has not asked it to stop for that. The app raises its "Problem
/// noticed — the run continues" notification from the row's
/// [`crate::decision::RunNotice::ProblemNoticed`].
pub const QUALITY_PROBLEM_CONTINUED_SUMMARY: &str = "Problem noticed — the run continues";

/// How the run's Warning for such a problem ends.
pub const QUALITY_PROBLEM_CONTINUES_NOTE: &str = "The run continues. To have problems like this \
     stop the run instead, turn on Stop the run for quality problems in Settings > Sequencer.";

/// The continuation record for a quality problem the run carries on through
/// (see [`crate::triggers::TriggerState::stops_on_quality_problems`]). `source`
/// names what noticed it ("Center 'M31'", "Post-flip recenter"), `problem`
/// says what it found, and the fields of `context` are added to the decision
/// row's details.
pub(crate) fn quality_problem_continuation(
    source: &str,
    problem: &str,
    context: serde_json::Value,
) -> ContinuedHappening {
    let mut details = serde_json::json!({
        "source": source,
        "problem": problem,
    });
    if let (Some(details), serde_json::Value::Object(context)) = (details.as_object_mut(), context)
    {
        details.extend(context);
    }
    ContinuedHappening::new(
        crate::decision::RunNotice::ProblemNoticed {
            source: source.to_string(),
            problem: problem.to_string(),
        },
        crate::decision::DecisionEvent::new(
            crate::decision::DecisionCategory::SystemEvent,
            QUALITY_PROBLEM_CONTINUED_SUMMARY.to_string(),
            details,
        ),
        format!("{source}: {problem} {QUALITY_PROBLEM_CONTINUES_NOTE}"),
    )
}

#[cfg(test)]
pub(crate) mod scenario_sim_tests;

#[cfg(test)]
mod night_end_sim_tests;

#[cfg(test)]
mod tests;
