//! Operator-driven lifecycle commands on the [`SequenceExecutor`].
//!
//! Each public entry here is the single canonical way the bridge / UI tells
//! a running executor to change state mid-flight (pause, resume, stop, skip,
//! jump to a specific node, reply to a plugin node, drive the recovery loop
//! manually). Every method follows the same pattern:
//!
//!   1. Forward the operator intent over the command channel
//!      (`ExecutorCommand::…`) so the spawned executor task picks it up on
//!      its next iteration.
//!   2. Mirror the action onto the structured-decision log via
//!      [`SequenceExecutor::emit_manual_intervention`] so the post-session
//!      Replay screen can render an audit trail of operator actions.
//!
//! What is deliberately NOT here:
//!   * The operator's settings: one [`RunConfig`], changed through
//!     [`super::ExecutorHandle::apply_run_config`] rather than by driving the
//!     executor task.
//!   * Recovery state-machine accessors (`current_recovery`,
//!     `recovery_history`) — those live in `recovery.rs`. The operator
//!     `recovery_try_now` / `recovery_abort` *commands* live here because
//!     they are lifecycle gestures (drive the loop), not state reads.

use super::run_state::HoldReleased;
use super::{ExecutorCommand, ExecutorHandle, ExecutorState, SequenceExecutor};
use crate::admission::{Admission, AdmissionClass, AdmissionRecord};
use crate::decision::{DecisionCategory, DecisionEvent, RunStop};

/// Why a command to the run was not carried out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RunCommandError {
    /// A manual action holds the run paused, and the command was not its
    /// release.
    HeldByAction,
    /// The hold was released, and another pause that took the run over
    /// while it lasted keeps it paused; the text names that pause.
    StillPaused(String),
    /// The command could not be made; the text says why.
    Failed(String),
}

impl std::fmt::Display for RunCommandError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::HeldByAction => {
                f.write_str("A manual action holds the run paused until it finishes.")
            }
            Self::StillPaused(origin) => write!(f, "The run is still paused: {origin}."),
            Self::Failed(reason) => f.write_str(reason),
        }
    }
}

impl std::error::Error for RunCommandError {}

/// What the end of a manual action's hold leaves the caller to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HoldEnd {
    /// The hold paused the run and nothing else did: resume it.
    Resume,
    /// The run is left as it is: the hold found it paused, it is no longer
    /// paused, or the holder held nothing.
    LeavePaused,
}

/// A one-shot operation the operator starts outside the run's plan.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ManualAction {
    Autofocus,
    BacklashCalibration,
    Centering,
    /// Three-point or all-sky polar alignment.
    PolarAlignment,
}

impl ManualAction {
    /// The operations this one may not overlap.
    pub fn class(self) -> AdmissionClass {
        match self {
            Self::Autofocus | Self::BacklashCalibration => AdmissionClass::Focus,
            Self::Centering => AdmissionClass::Centering,
            Self::PolarAlignment => AdmissionClass::Polar,
        }
    }

    fn label(self) -> &'static str {
        match self {
            Self::Autofocus => "autofocus",
            Self::BacklashCalibration => "backlash calibration",
            Self::Centering => "centering",
            Self::PolarAlignment => "polar alignment",
        }
    }

    /// The holder name of the action hold a manual operation takes on a
    /// paused run.
    fn holder(self) -> String {
        format!("manual {}", self.label())
    }
}

/// A device move the operator commands by hand, outside the run's plan.
/// Stops, parks, aborts, tracking, syncs and guide pulses are not among
/// them: those are never refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OperatorCommand {
    /// Moving a mount axis at a rate (a nudge).
    Jog,
    /// A GoTo to coordinates.
    Slew,
    /// Sending the mount to its home position.
    Home,
    FocuserMove,
    RotatorMove,
    FilterChange,
}

impl OperatorCommand {
    /// What the operator is doing, as the end of "Pause it to … by hand."
    fn doing(self) -> &'static str {
        match self {
            Self::Jog => "jog the mount",
            Self::Slew => "slew the mount",
            Self::Home => "home the mount",
            Self::FocuserMove => "move the focuser",
            Self::RotatorMove => "turn the rotator",
            Self::FilterChange => "change the filter",
        }
    }

    fn holder(self) -> String {
        format!("manual {}", self.doing())
    }
}

/// Why a manual operation was not let in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ManualRefusal {
    /// Another operation of its class is under way.
    Busy,
    /// The run is driving the rig; the text says why and what to do.
    RunUnderWay(String),
}

/// A manual operation let in: it runs while this is held.
#[must_use = "the operation is admitted only while this is held"]
#[derive(Debug)]
pub struct ManualAdmission {
    admission: Admission,
    hold: ManualHold,
}

impl ManualAdmission {
    /// The class admission, for an instruction that takes it by value; the
    /// rest of the admission stays with the returned [`ManualHold`].
    pub fn split(self) -> (Admission, ManualHold) {
        (self.admission, self.hold)
    }
}

/// The action hold a manual operation took on a paused run, released (the
/// run left paused) when this drops.
#[must_use = "the hold is released as soon as this is dropped"]
pub struct ManualHold {
    taken: Option<(ExecutorHandle, String)>,
}

impl ManualHold {
    /// Whether this holds the run.
    pub fn holds_the_run(&self) -> bool {
        self.taken.is_some()
    }

    /// Whether the run this holds is still under way; a hold on a run that
    /// ended holds nothing.
    pub fn run_under_way(&self) -> bool {
        self.taken
            .as_ref()
            .is_some_and(|(handle, _)| handle.shared.run_state.get().is_under_way())
    }
}

impl std::fmt::Debug for ManualHold {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ManualHold")
            .field("holder", &self.taken.as_ref().map(|(_, holder)| holder))
            .finish()
    }
}

impl Drop for ManualHold {
    fn drop(&mut self) {
        if let Some((handle, holder)) = self.taken.take() {
            handle.shared.run_state.unqueue_action_hold(&holder);
            handle.release_action_hold(&holder);
        }
    }
}

/// Who asked a run to stop.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StopOrigin {
    /// A human.
    Operator,
    /// The autopilot, on an unattended re-plan.
    Scheduler,
    /// Any other named part of the system (a failed-launch rollback, say): a
    /// stop nobody commanded.
    System(String),
}

impl StopOrigin {
    /// Read the origin as the app sends it: nothing or `"operator"` is a
    /// human, `"scheduler"` the autopilot, any other name a system stop.
    pub fn from_wire(origin: Option<&str>) -> Self {
        match origin {
            None | Some("operator") => Self::Operator,
            Some("scheduler") => Self::Scheduler,
            Some(other) => Self::System(other.to_string()),
        }
    }

    fn wire_name(&self) -> &str {
        match self {
            Self::Operator => "operator",
            Self::Scheduler => "scheduler",
            Self::System(name) => name,
        }
    }

    fn decision_summary(&self) -> &'static str {
        match self {
            Self::Operator => "Operator: stop",
            Self::Scheduler => "Autopilot: stop",
            Self::System(_) => "System: stop",
        }
    }

    fn run_stop(&self) -> RunStop {
        match self {
            Self::Operator => RunStop::Operator,
            Self::Scheduler => RunStop::Autopilot,
            Self::System(name) => RunStop::System {
                origin: name.clone(),
            },
        }
    }
}
use crate::NodeId;
use std::sync::atomic::Ordering;
use tokio::sync::{mpsc, watch};

/// A run asked to stop, to wait for until it has ended.
#[must_use = "a stop is confirmed only once the run has ended"]
pub struct RunStopping {
    /// `None` when no run was ever started.
    completion: Option<watch::Receiver<bool>>,
    /// The run's command channel, held open until the run has ended. A closed
    /// channel ends the run's command handler, and the run then stops polling
    /// its trigger monitor while a dawn park's shutdown steps are still
    /// running in it.
    commands: Option<mpsc::Sender<ExecutorCommand>>,
}

impl RunStopping {
    /// Wait until the run has ended, its hardware canceled and its rig put
    /// away as its stopping phase requires.
    pub async fn finished(self) -> Result<(), String> {
        let _commands = self.commands;
        match self.completion {
            Some(mut completion) => completion
                .wait_for(|ended| *ended)
                .await
                .map(|_| ())
                .map_err(|_| {
                    "Executor task ended without confirming hardware cancellation cleanup"
                        .to_string()
                }),
            None => Ok(()),
        }
    }
}

impl SequenceExecutor {
    /// Whether a run is under way: started and not yet at its end. Such a run
    /// announces its own end.
    pub fn has_run_in_flight(&self) -> bool {
        self.shared.run_state.run_in_flight()
    }

    /// Stop the sequence. Sets the shared cancellation flag *before* sending
    /// the channel command so the active instruction enters its hardware
    /// cancellation path immediately, then waits for the supervised executor
    /// task to finish that cleanup before confirming termination. Only after
    /// that acknowledgment is the run's command sender dropped.
    pub async fn stop(&mut self) -> Result<(), String> {
        self.stop_with_origin(StopOrigin::Operator).await
    }

    /// [`Self::stop`] with the caller's identity. The stop decision is what
    /// the dashboard's stop row claims "Stopped by request" off, and the
    /// scheduler drives this same path on unattended re-plans: an autopilot
    /// stop must not wear the operator's evidence.
    pub async fn stop_with_origin(&mut self, origin: StopOrigin) -> Result<(), String> {
        self.request_stop(origin).await.finished().await
    }

    /// Ask the run to stop and hand back its end to wait for.
    ///
    /// The run's stopping phase can take minutes: an exposure being aborted,
    /// or the plan's shutdown steps a dawn park started, which a stop does not
    /// cut short. A caller that shares the executor behind a lock waits on the
    /// returned [`RunStopping`] after releasing it, so status reads and other
    /// requests are answered meanwhile and see the run as `Stopping`.
    pub async fn request_stop(&mut self, origin: StopOrigin) -> RunStopping {
        // A stop with no run under way stops nothing, so it leaves no row.
        let stops_a_run = self.has_run_in_flight();
        self.is_cancelled.store(true, Ordering::Release);
        // The run's command handler is not listening while a trigger's
        // shutdown steps finish, so the state is turned here as well.
        if origin == StopOrigin::Operator {
            self.shared.run_state.begin_operator_stop();
        } else {
            self.shared.run_state.begin_stopping();
        }

        if let Some(tx) = self.shared.commands.sender() {
            let _ = tx.send(ExecutorCommand::Stop).await;
        }

        if stops_a_run {
            match &origin {
                // The one decision that is never silenceable: it is the only
                // evidence the stop was human rather than a safety abort.
                // It is never silenced by the decision-logging preference, or a
                // press with logging off would read the same as an unattended
                // weather abort.
                StopOrigin::Operator => {
                    let row = self
                        .handle()
                        .manual_intervention_row("stop", serde_json::json!({}))
                        .with_stop(origin.run_stop());
                    let _ = self.shared.decision_tx.send(row);
                }
                // What the system did, under the normal decision-logging gate.
                StopOrigin::Scheduler | StopOrigin::System(_) => self
                    .emit_lifecycle_system_decision(
                        origin.decision_summary(),
                        serde_json::json!({ "origin": origin.wire_name(), "action": "stop" }),
                        origin.run_stop(),
                    ),
            }
        }

        RunStopping {
            completion: self.run_completion_rx.clone(),
            commands: self.shared.commands.take(),
        }
    }

    /// Replay Debug — emit a [`crate::decision::DecisionCategory::SystemEvent`]
    /// decision from a lifecycle method. Unlike the operator's stop
    /// decision this respects the decision-logging gate: it records what
    /// the SYSTEM did, not evidence of a human action.
    fn emit_lifecycle_system_decision(
        &self,
        summary: &str,
        details: serde_json::Value,
        stop: RunStop,
    ) {
        if !self.decision_logging_enabled() {
            return;
        }
        let ev = DecisionEvent {
            timestamp: chrono::Utc::now(),
            category: DecisionCategory::SystemEvent,
            summary: summary.to_string(),
            details,
            node_id: None,
            sequence_run_id: *self.shared.active_sequence_run_id.read(),
            notice: None,
            stop: Some(stop),
        };
        let _ = self.shared.decision_tx.send(ev);
    }

    // Recovery Mode — operator-driven loop controls
}

impl ExecutorHandle {
    /// The record of the operations under way, shared with every run.
    pub fn admissions(&self) -> AdmissionRecord {
        self.shared.admissions.clone()
    }

    /// Let a manual one-shot operation in, or say why not. Every entry of
    /// a one-shot operation outside the run's plan asks here first.
    ///
    /// While the run drives the rig (running, recovering, stopping) the
    /// operation is refused with what to do instead. On a paused run it
    /// holds the run for its action, so nothing resumes the run under it;
    /// a run some other manual action already holds (Tonight's, which
    /// paused it for this operation) is left with that hold. The hold this
    /// takes is released when the operation ends, and the run stays paused.
    pub async fn admit_manual(
        &self,
        action: ManualAction,
    ) -> Result<ManualAdmission, ManualRefusal> {
        let label = action.label();
        if let Some(reason) = self.refusal_while_driving(&format!("run {label}")) {
            return Err(ManualRefusal::RunUnderWay(reason));
        }
        let admission = self
            .shared
            .admissions
            .try_admit(action.class())
            .ok_or(ManualRefusal::Busy)?;
        let hold = self.hold_paused_run(action.holder()).await;
        Ok(ManualAdmission { admission, hold })
    }

    /// Let a device move the operator commands by hand go to the device, or
    /// say why not, under the same rule as [`Self::admit_manual`]: refused
    /// while the run drives the rig, and on a paused run the run is held for
    /// the move until the returned hold drops. A run another action already
    /// holds passes to this hold when that action lets go, so the run is
    /// still held while the device moves. Commands do not block each other.
    /// The admission only decides: it stops and reverses nothing.
    pub async fn admit_operator_command(
        &self,
        command: OperatorCommand,
    ) -> Result<ManualHold, ManualRefusal> {
        if let Some(reason) = self.refusal_while_driving(command.doing()) {
            return Err(ManualRefusal::RunUnderWay(reason));
        }
        let holder = command.holder();
        if self.shared.run_state.get() == ExecutorState::Paused
            && self.shared.run_state.queue_action_hold(&holder)
        {
            return Ok(ManualHold {
                taken: Some((self.clone(), holder)),
            });
        }
        Ok(self.hold_paused_run(holder).await)
    }

    /// Why nothing may `doing` by hand now, or `None` when the run does not
    /// drive the rig.
    fn refusal_while_driving(&self, doing: &str) -> Option<String> {
        match self.shared.run_state.get() {
            ExecutorState::Running => Some(format!(
                "A sequence is running. Pause it to {doing} by hand."
            )),
            ExecutorState::Recovering => Some(format!(
                "The sequence is recovering from a problem. Wait for it to finish to {doing} by hand."
            )),
            ExecutorState::Stopping => Some(format!(
                "The sequence is stopping. Wait for it to end to {doing} by hand."
            )),
            ExecutorState::Idle
            | ExecutorState::Paused
            | ExecutorState::Cancelled
            | ExecutorState::Completed
            | ExecutorState::Failed => None,
        }
    }

    /// Hold a paused run for `holder` unless a manual action already holds
    /// it; nothing is held on a run that is not paused.
    async fn hold_paused_run(&self, holder: String) -> ManualHold {
        let mut hold = ManualHold { taken: None };
        if self.shared.run_state.get() == ExecutorState::Paused && !self.held_by_action() {
            match self.hold_for_action(&holder).await {
                Ok(()) => hold.taken = Some((self.clone(), holder)),
                Err(RunCommandError::HeldByAction) => {}
                Err(error) => {
                    tracing::warn!("A {holder} could not hold the paused run: {error}");
                    self.release_action_hold(&holder);
                }
            }
        }
        hold
    }

    /// Pause the run; `origin` names who asked (weather, a safety pause, the
    /// operator). The instruction in flight (an exposure, say) finishes
    /// first, and pausing a paused run changes nothing. A pause that reaches
    /// a run a manual action holds outlives the hold.
    pub async fn pause_from(&self, origin: Option<String>) -> Result<(), String> {
        if let Some(tx) = self.shared.commands.sender() {
            tx.send(ExecutorCommand::Pause { origin })
                .await
                .map_err(|e| e.to_string())?;
        }
        self.emit_manual_intervention("pause", serde_json::json!({}));
        Ok(())
    }

    /// Hold the run for a manual action of `holder`: a running run is paused,
    /// an already paused one stays paused, and until `holder` releases it
    /// ([`Self::release_action_hold`]) nothing else resumes or skips it. Stop
    /// is never held back, and the hold ends with the run.
    ///
    /// Refused when the run is not under way or another holder has it.
    pub async fn hold_for_action(&self, holder: &str) -> Result<(), RunCommandError> {
        let state = self.shared.run_state.get();
        if !state.is_under_way() {
            return Err(RunCommandError::Failed(format!(
                "No run to hold: the run is {}",
                state.as_wire()
            )));
        }
        self.shared
            .run_state
            .take_action_hold(holder)
            .map_err(|_| RunCommandError::HeldByAction)?;
        // Sent to a paused run too: a resume that read the state before the
        // hold was taken may have reached the run since, and the run
        // decides in command order. Pausing a paused run changes nothing.
        if let Some(tx) = self.shared.commands.sender() {
            tx.send(ExecutorCommand::PauseForAction)
                .await
                .map_err(|e| RunCommandError::Failed(e.to_string()))?;
        }
        self.emit_manual_intervention("action_hold", serde_json::json!({ "holder": holder }));
        Ok(())
    }

    /// End `holder`'s hold on the run. The run stays paused; resuming it is a
    /// separate command. Returns whether `holder` held it.
    pub fn release_action_hold(&self, holder: &str) -> bool {
        self.shared.run_state.release_action_hold(holder).is_some()
    }

    /// End `holder`'s hold at the end of its action, and say whether the
    /// run is owed a resume: only when the hold's own pause is what paused
    /// it and the run is still paused. A hold that found the run paused, or
    /// a holder that holds nothing, leaves the run as it is. Refused with
    /// [`RunCommandError::StillPaused`] when another pause took over a run
    /// the hold paused: the run stays paused under that pause.
    pub fn end_action_hold(&self, holder: &str) -> Result<HoldEnd, RunCommandError> {
        match self.shared.run_state.release_action_hold(holder) {
            Some(HoldReleased {
                paused_by_hold: true,
                still_paused: Some(origin),
            }) => Err(RunCommandError::StillPaused(origin)),
            Some(HoldReleased {
                paused_by_hold: true,
                still_paused: None,
            }) if self.shared.run_state.get() == ExecutorState::Paused => Ok(HoldEnd::Resume),
            _ => Ok(HoldEnd::LeavePaused),
        }
    }

    /// Whether a manual action holds the run.
    pub fn held_by_action(&self) -> bool {
        self.shared.run_state.held_by_action()
    }

    /// The cause of the pause that last turned the run paused.
    pub fn pause_cause(&self) -> Option<super::PauseCause> {
        self.shared.run_state.pause_cause()
    }

    /// Dart side reports the verdict of a plugin node
    /// that the executor previously dispatched via
    /// `ExecutorEvent::PluginNodeRequested`. The matching pending
    /// oneshot (registered by `PluginNodeInstruction::execute`) is
    /// resolved with the supplied verdict and the awaiting instruction
    /// future returns Success or Failure.
    ///
    /// `structured_detail_json` is optional; when present it is parsed
    /// as `serde_json::Value` and surfaced via the final
    /// `ProgressDetail::PluginNode` event. Invalid JSON is logged at
    /// warn and dropped (the verdict still applies).
    ///
    /// Returns an error if the executor is not running (no command
    /// channel) — callers MUST handle this rather than silently dropping
    /// a verdict that would otherwise time out the Rust-side oneshot.
    pub async fn plugin_node_finished(
        &self,
        node_id: NodeId,
        request_id: String,
        success: bool,
        message: Option<String>,
        structured_detail_json: Option<String>,
    ) -> Result<(), String> {
        if let Some(tx) = self.shared.commands.sender() {
            tx.send(ExecutorCommand::PluginNodeFinished {
                node_id,
                request_id,
                success,
                message,
                structured_detail_json,
            })
            .await
            .map_err(|e| e.to_string())?;
            Ok(())
        } else {
            Err("Executor is not running".to_string())
        }
    }

    /// Skip the running step: the instruction in progress (an exposure is
    /// aborted) ends as Skipped and the run continues with the next step.
    /// Refused while a manual action holds the run.
    pub async fn skip(&self) -> Result<(), RunCommandError> {
        if self.shared.run_state.held_by_action() {
            return Err(RunCommandError::HeldByAction);
        }
        if let Some(tx) = self.shared.commands.sender() {
            tx.send(ExecutorCommand::Skip)
                .await
                .map_err(|e| RunCommandError::Failed(e.to_string()))?;
        }
        self.emit_manual_intervention("skip", serde_json::json!({}));
        Ok(())
    }

    /// Operator pressed "Try Now" on the dashboard banner — punch through
    /// the wait timer and fire the next recovery attempt immediately. No-op
    /// when the executor is not in `Recovering`.
    pub async fn recovery_try_now(&self) -> Result<(), String> {
        // Direct atomic write so even an executor without an active
        // command channel still observes the request (e.g. tests).
        self.shared.recovery_signals.request_try_now();
        if let Some(tx) = self.shared.commands.sender() {
            tx.send(ExecutorCommand::RecoveryTryNow)
                .await
                .map_err(|e| e.to_string())?;
        }
        self.emit_manual_intervention("recovery_try_now", serde_json::json!({}));
        Ok(())
    }

    /// Operator pressed "Abort" on the dashboard banner — exit the recovery
    /// loop and transition the executor to `Failed`. No-op when the
    /// executor is not in `Recovering`.
    pub async fn recovery_abort(&self) -> Result<(), String> {
        self.shared.recovery_signals.request_abort();
        if let Some(tx) = self.shared.commands.sender() {
            tx.send(ExecutorCommand::RecoveryAbort)
                .await
                .map_err(|e| e.to_string())?;
        }
        self.emit_manual_intervention("recovery_abort", serde_json::json!({}));
        Ok(())
    }

    /// Jump execution to the node with the given id, marking preceding sibling
    /// nodes as Skipped. Honored on the next container's tree-walk step; the
    /// currently-running instruction (e.g. an exposure burst) continues to
    /// completion first.
    ///
    /// Errors when the executor is not running, because the request would
    /// otherwise be dropped without the caller knowing. Refused while a
    /// manual action holds the run.
    pub async fn skip_to_node(&self, node_id: NodeId) -> Result<(), RunCommandError> {
        if self.shared.run_state.held_by_action() {
            return Err(RunCommandError::HeldByAction);
        }
        let node_id_for_decision = node_id.clone();
        if let Some(tx) = self.shared.commands.sender() {
            tx.send(ExecutorCommand::SkipToNode(node_id))
                .await
                .map_err(|e| RunCommandError::Failed(e.to_string()))?;
        } else {
            return Err(RunCommandError::Failed(
                "Executor is not running".to_string(),
            ));
        }
        self.emit_manual_intervention(
            "skip_to_node",
            serde_json::json!({ "target_node_id": node_id_for_decision }),
        );
        Ok(())
    }
}
