//! The run's state cell: the executor state, the progress snapshot the status
//! API reads, and the event stream they are announced on.
//!
//! The state is stored once, inside the progress snapshot, and only this
//! module writes it or builds [`ExecutorEvent::StateChanged`]. Everything
//! else asks for a transition.

use super::{ExecutorEvent, ExecutorState, SequenceProgress};
use parking_lot::{Mutex, RwLock};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tokio::sync::broadcast;

#[derive(Clone)]
pub(crate) struct RunCell {
    inner: Arc<Inner>,
}

struct Inner {
    /// `progress.state` is the executor state.
    progress: RwLock<SequenceProgress>,
    events: broadcast::Sender<ExecutorEvent>,
    /// The operator's own Stop ended the run in flight. Read by the one rule
    /// on how a run ends ([`super::start::night_end::run_owed_end_steps`]).
    stopped_by_operator: AtomicBool,
    /// The manual action's hold on the run, while one holds it. See
    /// [`RunCell::take_action_hold`].
    action_hold: Mutex<Option<ActionHold>>,
    /// The cause of the pause that last turned the run paused.
    pause_cause: Mutex<Option<PauseCause>>,
    /// The status line the current pause wrote. A resume takes it down
    /// while it is still the line; a line written since is kept.
    pause_banner: Mutex<Option<String>>,
    /// The run is paused because its camera or mount was lost, and that pause
    /// is the one to lift when they are back. Cleared once the run leaves
    /// `Paused`: a later pause is someone else's.
    device_loss_pause: AtomicBool,
    /// Why the run ended itself as failed (an exposure trigger set to end
    /// the run fired). Read by the run's verdict.
    ended_failed: Mutex<Option<String>>,
}

struct ActionHold {
    holder: String,
    /// The hold's own pause is what paused the run: it was under way and
    /// not paused when the hold's pause reached it.
    paused_by_hold: bool,
    /// Why the run was paused again while the hold lasted: weather, a
    /// safety or device pause, a trigger, the operator. That pause outlives
    /// the hold.
    paused_over: Option<String>,
    /// The holder the hold passes to when `holder` releases it, so the run
    /// is not let go between them (a device move still under way after the
    /// command that sent it returned).
    next: Option<String>,
}

/// What a hold's release leaves behind.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HoldReleased {
    /// The hold paused the run.
    pub paused_by_hold: bool,
    /// Another pause took the run over while the hold lasted; the run stays
    /// paused under it.
    pub still_paused: Option<String>,
}

/// A manual action of another holder holds the run.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeldByAction;

/// Why a run paused: who asked, or what inside the run paused it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PauseCause {
    /// A person asked: a pause command with no origin, or `"operator"`.
    Operator,
    /// Another part of the app asked and named why ("weather turned
    /// unsafe", "Camera disconnected").
    Requested(String),
    /// A run trigger with a pause action fired, or `repeated`ly fired past
    /// the firings it is allowed.
    Trigger {
        trigger_name: String,
        repeated: bool,
    },
    /// The run paused itself and says why in its own words (a mount fault,
    /// a tracking-limit hold).
    Run(String),
    /// The run paused itself and gives no words (a recovery's pause).
    Unstated,
    /// A manual action's hold.
    ManualAction,
}

impl PauseCause {
    /// The cause of a pause command, as the app names its origin.
    pub fn from_origin(origin: Option<&str>) -> Self {
        match origin {
            None | Some("operator") => Self::Operator,
            Some(origin) => Self::Requested(origin.to_string()),
        }
    }

    /// The run's status message for the pause, when it has one.
    fn banner(&self) -> Option<String> {
        match self {
            Self::Trigger {
                trigger_name,
                repeated,
            } => Some(if *repeated {
                format!("Paused: {trigger_name} kept firing")
            } else {
                format!("Paused: {trigger_name} fired")
            }),
            Self::Operator => Some("Paused by request".to_string()),
            Self::Run(message) => Some(message.clone()),
            Self::Requested(_) | Self::Unstated | Self::ManualAction => None,
        }
    }

    /// What paused the run, in the words a refused resume gives ("The run
    /// is still paused: ...").
    fn paused_by(&self) -> String {
        match self {
            Self::Operator => "it was paused by request".to_string(),
            Self::Requested(origin) | Self::Run(origin) => origin.clone(),
            Self::Trigger {
                trigger_name,
                repeated: false,
            } => format!("the {trigger_name} trigger fired"),
            Self::Trigger {
                trigger_name,
                repeated: true,
            } => format!("the {trigger_name} trigger kept firing"),
            Self::Unstated | Self::ManualAction => "a run trigger paused it".to_string(),
        }
    }
}

/// A state that has been stored and not yet announced. Sites that publish
/// other events between the two (a terminal state is announced last) hold
/// this until the `StateChanged` is due.
#[must_use = "a stored state has to be announced"]
pub(crate) struct Unannounced {
    events: broadcast::Sender<ExecutorEvent>,
    state: ExecutorState,
}

impl Unannounced {
    pub(crate) fn announce(self) {
        let _ = self.events.send(ExecutorEvent::StateChanged(self.state));
    }
}

impl RunCell {
    pub(crate) fn new(events: broadcast::Sender<ExecutorEvent>) -> Self {
        Self {
            inner: Arc::new(Inner {
                progress: RwLock::new(SequenceProgress::default()),
                events,
                stopped_by_operator: AtomicBool::new(false),
                action_hold: Mutex::new(None),
                pause_cause: Mutex::new(None),
                pause_banner: Mutex::new(None),
                device_loss_pause: AtomicBool::new(false),
                ended_failed: Mutex::new(None),
            }),
        }
    }

    /// A cell already in `state`, for a task driven without an executor.
    #[cfg(test)]
    pub(crate) fn starting_in(
        events: broadcast::Sender<ExecutorEvent>,
        state: ExecutorState,
    ) -> Self {
        let cell = Self::new(events);
        cell.force(state);
        cell
    }

    /// Put the cell in `state` without announcing it.
    #[cfg(test)]
    pub(crate) fn force(&self, state: ExecutorState) {
        self.inner.progress.write().state = state;
    }

    pub(crate) fn get(&self) -> ExecutorState {
        self.inner.progress.read().state
    }

    /// Whether a run is under way or stopping: started and not yet at its
    /// end.
    pub(crate) fn run_in_flight(&self) -> bool {
        self.get().is_in_flight()
    }

    /// The progress snapshot, state included.
    pub(crate) fn progress(&self) -> SequenceProgress {
        self.inner.progress.read().clone()
    }

    pub(crate) fn read_progress<R>(&self, read: impl FnOnce(&SequenceProgress) -> R) -> R {
        read(&self.inner.progress.read())
    }

    /// Edit the progress snapshot. The state is not part of what an edit may
    /// change: whatever `edit` writes to `state` is discarded.
    pub(crate) fn update_progress<R>(&self, edit: impl FnOnce(&mut SequenceProgress) -> R) -> R {
        let mut progress = self.inner.progress.write();
        let state = progress.state;
        let result = edit(&mut progress);
        progress.state = state;
        result
    }

    pub(crate) fn set_message(&self, message: impl Into<String>) {
        self.inner.progress.write().message = Some(message.into());
    }

    /// Store `state` with the progress edits that belong to it, without
    /// announcing it yet.
    pub(crate) fn store(
        &self,
        state: ExecutorState,
        edit: impl FnOnce(&mut SequenceProgress),
    ) -> Unannounced {
        let left = {
            let mut progress = self.inner.progress.write();
            edit(&mut progress);
            let left = progress.state;
            progress.state = state;
            left
        };
        self.changed(left, state);
        if !state.is_under_way() {
            self.end_action_hold();
        }
        Unannounced {
            events: self.inner.events.clone(),
            state,
        }
    }

    /// Turn the run `Paused`, with `reason` as its status message when
    /// given. A run that is already paused takes the new reason and returns
    /// nothing to announce: one pause is announced once, however many of the
    /// things that can hold a run ask for it.
    pub(crate) fn pause(&self, cause: PauseCause) -> Option<Unannounced> {
        let mut progress = self.inner.progress.write();
        if let Some(reason) = cause.banner() {
            progress.message = Some(reason.clone());
            *self.inner.pause_banner.lock() = Some(reason);
        }
        if progress.state == ExecutorState::Paused {
            return None;
        }
        progress.state = ExecutorState::Paused;
        *self.inner.pause_cause.lock() = Some(cause);
        Some(Unannounced {
            events: self.inner.events.clone(),
            state: ExecutorState::Paused,
        })
    }

    pub(crate) fn transition(&self, state: ExecutorState) {
        self.store(state, |_| {}).announce();
    }

    /// Write `message` as the status line of a pause, so a resume takes it
    /// down with the pause.
    pub(crate) fn set_pause_message(&self, message: String) {
        let mut progress = self.inner.progress.write();
        progress.message = Some(message.clone());
        *self.inner.pause_banner.lock() = Some(message);
    }

    /// Turn a paused run `Running` again. The pause's status line goes with
    /// it, or it would read as the state of a run that is imaging; a line
    /// written after the pause is the run's own and stays.
    pub(crate) fn resume(&self) {
        let banner = self.inner.pause_banner.lock().take();
        self.store(ExecutorState::Running, |progress| {
            if banner.is_some() && progress.message == banner {
                progress.message = None;
            }
        })
        .announce();
    }

    pub(crate) fn transition_with_message(&self, state: ExecutorState, message: impl Into<String>) {
        let message = message.into();
        self.store(state, |progress| progress.message = Some(message))
            .announce();
    }

    /// Move `from` -> `to` with `message`, only if the state still is `from`
    /// and `allowed` holds, checked and stored under one lock. Returns
    /// whether it moved.
    pub(crate) fn transition_from(
        &self,
        from: ExecutorState,
        to: ExecutorState,
        message: &str,
        allowed: impl FnOnce() -> bool,
    ) -> bool {
        {
            let mut progress = self.inner.progress.write();
            if progress.state != from || !allowed() {
                return false;
            }
            progress.state = to;
            progress.message = Some(message.to_string());
        }
        self.changed(from, to);
        if !to.is_under_way() {
            self.end_action_hold();
        }
        let _ = self.inner.events.send(ExecutorEvent::StateChanged(to));
        true
    }

    /// Turn a run that is under way `Stopping`, announced once however many
    /// stop requests arrive. A run already at its end keeps its state.
    pub(crate) fn begin_stopping(&self) {
        {
            let mut progress = self.inner.progress.write();
            if !progress.state.is_under_way() {
                return;
            }
            progress.state = ExecutorState::Stopping;
        }
        self.inner.device_loss_pause.store(false, Ordering::Release);
        self.end_action_hold();
        let _ = self
            .inner
            .events
            .send(ExecutorEvent::StateChanged(ExecutorState::Stopping));
    }

    /// [`Self::begin_stopping`] for the operator's own Stop, which is
    /// remembered for the run's end: after it the rig is the operator's. A
    /// run that already ended, or is already stopping for another reason,
    /// keeps the end it had.
    pub(crate) fn begin_operator_stop(&self) {
        {
            let progress = self.inner.progress.read();
            if progress.state.is_under_way() {
                self.inner
                    .stopped_by_operator
                    .store(true, Ordering::Release);
            }
        }
        self.begin_stopping();
    }

    /// Whether the operator's own Stop ended this run.
    pub(crate) fn stopped_by_operator(&self) -> bool {
        self.inner.stopped_by_operator.load(Ordering::Acquire)
    }

    /// Why the run ended itself as failed, when it did.
    pub(crate) fn ended_failed(&self) -> Option<String> {
        self.inner.ended_failed.lock().clone()
    }

    /// A new run starts with no stop recorded and no hold.
    pub(crate) fn clear_stop(&self) {
        self.inner
            .stopped_by_operator
            .store(false, Ordering::Release);
        *self.inner.ended_failed.lock() = None;
        self.end_action_hold();
    }

    /// Hold the run for a manual action of `holder`. While it lasts only the
    /// holder's release lets the run go on: a resume or skip from anywhere
    /// else is refused. Taking a hold the holder already has changes nothing;
    /// one another holder has is refused.
    pub(crate) fn take_action_hold(&self, holder: &str) -> Result<(), HeldByAction> {
        {
            let mut hold = self.inner.action_hold.lock();
            match hold.as_ref() {
                Some(current) if current.holder == holder => return Ok(()),
                Some(_) => return Err(HeldByAction),
                None => {
                    *hold = Some(ActionHold {
                        holder: holder.to_string(),
                        paused_by_hold: false,
                        paused_over: None,
                        next: None,
                    })
                }
            }
        }
        self.emit(ExecutorEvent::ActionHoldChanged { held: true });
        Ok(())
    }

    /// Queue `holder` to take the hold over when its current holder
    /// releases it. False when nothing holds the run, `holder` holds it, or
    /// another holder is already queued.
    pub(crate) fn queue_action_hold(&self, holder: &str) -> bool {
        match self.inner.action_hold.lock().as_mut() {
            Some(current) if current.holder != holder && current.next.is_none() => {
                current.next = Some(holder.to_string());
                true
            }
            _ => false,
        }
    }

    /// `holder` no longer waits to take the hold over.
    pub(crate) fn unqueue_action_hold(&self, holder: &str) {
        if let Some(current) = self.inner.action_hold.lock().as_mut() {
            if current.next.as_deref() == Some(holder) {
                current.next = None;
            }
        }
    }

    /// End `holder`'s hold. The run is left as it is: still paused until
    /// someone resumes it. None when `holder` did not hold it. A holder
    /// queued behind it takes the hold over, and the release then reads as a
    /// hold that did not pause the run, so it is owed no resume.
    pub(crate) fn release_action_hold(&self, holder: &str) -> Option<HoldReleased> {
        let released = {
            let mut hold = self.inner.action_hold.lock();
            if hold.as_ref().map(|h| h.holder.as_str()) != Some(holder) {
                return None;
            }
            let released = hold.take()?;
            if let Some(next) = released.next.clone() {
                *hold = Some(ActionHold {
                    holder: next,
                    paused_by_hold: released.paused_by_hold,
                    paused_over: released.paused_over.clone(),
                    next: None,
                });
                return Some(HoldReleased {
                    paused_by_hold: false,
                    still_paused: released.paused_over,
                });
            }
            released
        };
        self.emit(ExecutorEvent::ActionHoldChanged { held: false });
        Some(HoldReleased {
            paused_by_hold: released.paused_by_hold,
            still_paused: released.paused_over,
        })
    }

    /// A pause other than the hold's own reached the run while a hold lasts:
    /// it outlives the hold, so the release does not resume the run.
    pub(crate) fn note_pause_over_hold(&self, origin: &str) {
        if let Some(hold) = self.inner.action_hold.lock().as_mut() {
            hold.paused_over = Some(origin.to_string());
        }
    }

    /// The hold's own pause turned the run paused.
    fn note_hold_paused_run(&self) {
        if let Some(hold) = self.inner.action_hold.lock().as_mut() {
            hold.paused_by_hold = true;
        }
    }

    /// The pause asked for a lost camera or mount is the run's pause to lift
    /// when they are back, for as long as the run stays paused.
    pub(crate) fn note_device_loss_pause(&self) {
        self.inner.device_loss_pause.store(true, Ordering::Release);
    }

    /// Whether the run is paused for a lost camera or mount (see
    /// [`Self::note_device_loss_pause`]).
    pub(crate) fn paused_for_device_loss(&self) -> bool {
        self.get() == ExecutorState::Paused && self.inner.device_loss_pause.load(Ordering::Acquire)
    }

    /// The state moved from `left` to `entered`.
    fn changed(&self, left: ExecutorState, entered: ExecutorState) {
        if left != entered && entered != ExecutorState::Paused {
            self.inner.device_loss_pause.store(false, Ordering::Release);
        }
    }

    /// The cause of the pause that last turned the run paused.
    pub(crate) fn pause_cause(&self) -> Option<PauseCause> {
        self.inner.pause_cause.lock().clone()
    }

    /// Whether a manual action holds the run.
    pub(crate) fn held_by_action(&self) -> bool {
        self.inner.action_hold.lock().is_some()
    }

    /// The run ended or is ending: nothing holds it any more.
    fn end_action_hold(&self) {
        if self.inner.action_hold.lock().take().is_some() {
            self.emit(ExecutorEvent::ActionHoldChanged { held: false });
        }
    }

    /// Back to `Idle` with an empty snapshot, unannounced: the executor is
    /// being recycled, not run.
    pub(crate) fn reset(&self) {
        *self.inner.progress.write() = SequenceProgress::default();
        self.inner.device_loss_pause.store(false, Ordering::Release);
        self.clear_stop();
    }

    pub(crate) fn emit(&self, event: ExecutorEvent) {
        let _ = self.inner.events.send(event);
    }

    pub(crate) fn events(&self) -> &broadcast::Sender<ExecutorEvent> {
        &self.inner.events
    }

    pub(crate) fn subscribe(&self) -> broadcast::Receiver<ExecutorEvent> {
        self.inner.events.subscribe()
    }
}

/// What a run task may change about the run itself: its state, its pause and
/// its cancellation.
#[derive(Clone)]
pub(crate) struct RunControl {
    pub state: RunCell,
    pub is_canceled: Arc<AtomicBool>,
    pub is_paused: Arc<AtomicBool>,
}

impl RunControl {
    /// Pause the run from inside it (a trigger, a recovery), with `reason`
    /// as the status banner when given.
    pub(crate) fn pause(&self, reason: Option<String>) {
        self.pause_for(reason.map_or(PauseCause::Unstated, PauseCause::Run));
    }

    /// Pause the run on a command from outside it; `origin` names who asked.
    pub(crate) fn pause_from(&self, origin: Option<&str>) {
        self.pause_for(PauseCause::from_origin(origin));
    }

    /// Pause the run for `cause`, which gives the status banner and, while a
    /// manual action holds the run, what outlives the hold.
    pub(crate) fn pause_for(&self, cause: PauseCause) {
        self.state.note_pause_over_hold(&cause.paused_by());
        self.pause_run(cause);
    }

    /// The pause a manual action's hold makes for itself. The hold records
    /// whether this pause is what paused the run.
    pub(crate) fn pause_for_action(&self) {
        self.is_paused.store(true, Ordering::Relaxed);
        if let Some(paused) = self.state.pause(PauseCause::ManualAction) {
            self.state.note_hold_paused_run();
            paused.announce();
        }
    }

    fn pause_run(&self, cause: PauseCause) {
        self.is_paused.store(true, Ordering::Relaxed);
        if let Some(paused) = self.state.pause(cause) {
            paused.announce();
        }
    }

    /// End the run from inside it as failed, for `reason`: the node tree is
    /// canceled and the run's verdict is a failure that gives `reason`.
    pub(crate) fn end_run_failed(&self, reason: String) {
        self.state.inner.ended_failed.lock().get_or_insert(reason);
        self.is_canceled.store(true, Ordering::Relaxed);
    }

    /// Freeze the node tree without the rest of a pause.
    pub(crate) fn hold_node_tree(&self) {
        self.is_paused.store(true, Ordering::Relaxed);
    }

    pub(crate) fn is_canceled(&self) -> bool {
        self.is_canceled.load(Ordering::Relaxed)
    }

    pub(crate) fn send(&self, event: ExecutorEvent) {
        self.state.emit(event);
    }

    pub(crate) fn error(&self, message: String) {
        self.send(ExecutorEvent::Error { message });
    }

    pub(crate) fn warning(&self, message: String) {
        self.send(ExecutorEvent::Warning { message });
    }

    /// A step had a problem and the run carries on.
    pub(crate) fn step_problem(&self, message: String) {
        self.send(ExecutorEvent::StepProblem { message });
    }

    /// Why the run is paused for the operator. The pause is a separate call.
    pub(crate) fn held(&self, message: String) {
        self.send(ExecutorEvent::RunHeld { message });
    }

    /// What the run's end is doing or did ([`ExecutorEvent::RunEnding`]).
    pub(crate) fn ending(&self, note: String) {
        self.send(ExecutorEvent::RunEnding { note });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cell() -> (RunCell, broadcast::Receiver<ExecutorEvent>) {
        let (tx, rx) = broadcast::channel(16);
        (RunCell::new(tx), rx)
    }

    #[test]
    fn a_transition_is_what_progress_reports_and_is_announced_once() {
        let (state, mut events) = cell();
        state.transition(ExecutorState::Stopping);

        assert_eq!(state.get(), ExecutorState::Stopping);
        assert_eq!(state.progress().state, ExecutorState::Stopping);
        assert!(matches!(
            events.try_recv(),
            Ok(ExecutorEvent::StateChanged(ExecutorState::Stopping))
        ));
        assert!(events.try_recv().is_err());
    }

    #[test]
    fn a_progress_edit_cannot_change_the_state() {
        let (state, _events) = cell();
        state.transition(ExecutorState::Running);
        state.update_progress(|progress| {
            progress.state = ExecutorState::Failed;
            progress.completed_exposures = 3;
        });

        assert_eq!(state.get(), ExecutorState::Running);
        assert_eq!(state.progress().completed_exposures, 3);
    }

    #[test]
    fn a_stored_state_is_announced_when_the_caller_says() {
        let (state, mut events) = cell();
        let pending = state.store(ExecutorState::Failed, |progress| {
            progress.message = Some("why".into());
        });
        state.emit(ExecutorEvent::SequenceFailed {
            error: "why".into(),
        });
        pending.announce();

        assert_eq!(state.progress().message.as_deref(), Some("why"));
        assert!(matches!(
            events.try_recv(),
            Ok(ExecutorEvent::SequenceFailed { .. })
        ));
        assert!(matches!(
            events.try_recv(),
            Ok(ExecutorEvent::StateChanged(ExecutorState::Failed))
        ));
    }

    fn control(state: RunCell) -> RunControl {
        RunControl {
            state,
            is_canceled: Arc::new(AtomicBool::new(false)),
            is_paused: Arc::new(AtomicBool::new(false)),
        }
    }

    fn state_changes(events: &mut broadcast::Receiver<ExecutorEvent>) -> Vec<ExecutorState> {
        let mut out = Vec::new();
        while let Ok(event) = events.try_recv() {
            if let ExecutorEvent::StateChanged(state) = event {
                out.push(state);
            }
        }
        out
    }

    /// A runaway that ends in a lost position holds the run twice, and a
    /// trigger can pause a run the operator already paused.
    #[test]
    fn pausing_a_paused_run_takes_the_new_reason_and_announces_nothing() {
        let (state, mut events) = cell();
        state.transition(ExecutorState::Running);
        let run = control(state.clone());

        run.pause(Some("Paused: the mount moved on its own".into()));
        run.pause(None);
        run.pause(Some("Paused: the mount lost its position".into()));

        assert_eq!(
            state_changes(&mut events),
            vec![ExecutorState::Running, ExecutorState::Paused]
        );
        assert_eq!(state.get(), ExecutorState::Paused);
        assert!(run.is_paused.load(Ordering::Relaxed));
        assert_eq!(
            state.progress().message.as_deref(),
            Some("Paused: the mount lost its position")
        );
    }

    /// An operator's pause says so, and the cause of the pause that turned
    /// the run paused is what the app is told.
    #[test]
    fn an_operator_pause_says_paused_by_request() {
        let (state, _events) = cell();
        state.transition(ExecutorState::Running);
        let run = control(state.clone());

        run.pause_from(None);

        assert_eq!(
            state.progress().message.as_deref(),
            Some("Paused by request")
        );
        assert_eq!(state.pause_cause(), Some(PauseCause::Operator));
    }

    /// A pause that outlives a manual action's hold is named plainly in the
    /// resume's refusal: "The run is still paused: the Guide Star Lost
    /// trigger fired", not "...: Paused: Guide Star Lost fired".
    #[test]
    fn a_pause_over_a_hold_names_its_cause_in_plain_words() {
        for (cause, words) in [
            (
                PauseCause::Trigger {
                    trigger_name: "Guide Star Lost".into(),
                    repeated: false,
                },
                "the Guide Star Lost trigger fired",
            ),
            (
                PauseCause::Trigger {
                    trigger_name: "HFR Degraded".into(),
                    repeated: true,
                },
                "the HFR Degraded trigger kept firing",
            ),
            (PauseCause::Operator, "it was paused by request"),
        ] {
            let (state, _events) = cell();
            state.transition(ExecutorState::Running);
            state.take_action_hold("phone").expect("hold");
            let run = control(state.clone());
            run.pause_for_action();

            run.pause_for(cause);

            assert_eq!(
                state
                    .release_action_hold("phone")
                    .and_then(|r| r.still_paused),
                Some(words.to_string())
            );
        }
    }

    #[test]
    fn a_pause_after_a_resume_is_announced_again() {
        let (state, mut events) = cell();
        let run = control(state.clone());
        run.pause(None);
        state.transition(ExecutorState::Running);
        run.pause(None);

        assert_eq!(
            state_changes(&mut events),
            vec![
                ExecutorState::Paused,
                ExecutorState::Running,
                ExecutorState::Paused
            ]
        );
    }

    fn hold_changes(events: &mut broadcast::Receiver<ExecutorEvent>) -> Vec<bool> {
        let mut out = Vec::new();
        while let Ok(event) = events.try_recv() {
            if let ExecutorEvent::ActionHoldChanged { held } = event {
                out.push(held);
            }
        }
        out
    }

    #[test]
    fn a_hold_is_the_holders_until_it_releases_it() {
        let (state, mut events) = cell();
        state.transition(ExecutorState::Paused);

        assert_eq!(state.take_action_hold("phone"), Ok(()));
        assert_eq!(state.take_action_hold("phone"), Ok(()));
        assert_eq!(state.take_action_hold("host"), Err(HeldByAction));
        assert!(state.held_by_action());
        assert!(state.release_action_hold("host").is_none());
        assert!(state.held_by_action());
        assert!(state.release_action_hold("phone").is_some());

        assert!(!state.held_by_action());
        assert_eq!(hold_changes(&mut events), vec![true, false]);
    }

    #[test]
    fn a_hold_ends_with_the_run() {
        for end in [
            ExecutorState::Stopping,
            ExecutorState::Completed,
            ExecutorState::Failed,
            ExecutorState::Canceled,
            ExecutorState::Idle,
        ] {
            let (state, mut events) = cell();
            state.transition(ExecutorState::Paused);
            state.take_action_hold("host").unwrap();
            state.transition(end);
            assert!(!state.held_by_action(), "{end:?}");
            assert_eq!(hold_changes(&mut events), vec![true, false], "{end:?}");
        }

        let (state, _events) = cell();
        state.transition(ExecutorState::Paused);
        state.take_action_hold("host").unwrap();
        state.begin_operator_stop();
        assert!(!state.held_by_action());

        let (state, _events) = cell();
        state.transition(ExecutorState::Paused);
        state.take_action_hold("host").unwrap();
        state.reset();
        assert!(!state.held_by_action());
    }

    #[test]
    fn a_hold_lasts_through_the_pause_it_makes_and_a_recovery() {
        let (state, _events) = cell();
        state.transition(ExecutorState::Running);
        state.take_action_hold("host").unwrap();
        let run = control(state.clone());
        run.pause_for_action();
        state.transition(ExecutorState::Recovering);
        state.transition(ExecutorState::Paused);
        assert!(state.held_by_action());
    }

    /// The hold knows whether its own pause is what paused the run.
    #[test]
    fn a_hold_records_whether_its_pause_paused_the_run() {
        for (at_hold, paused_by_hold) in [
            (ExecutorState::Running, true),
            (ExecutorState::Recovering, true),
            (ExecutorState::Paused, false),
        ] {
            let (state, _events) = cell();
            state.transition(at_hold);
            state.take_action_hold("host").unwrap();
            control(state.clone()).pause_for_action();
            assert_eq!(state.get(), ExecutorState::Paused, "{at_hold:?}");
            assert_eq!(
                state.release_action_hold("host"),
                Some(HoldReleased {
                    paused_by_hold,
                    still_paused: None,
                }),
                "{at_hold:?}"
            );
        }
    }

    #[test]
    fn a_conditional_transition_only_moves_from_the_named_state() {
        let (state, mut events) = cell();
        state.transition(ExecutorState::Paused);
        let _ = events.try_recv();

        assert!(!state.transition_from(
            ExecutorState::Recovering,
            ExecutorState::Running,
            "resumed",
            || true
        ));
        assert_eq!(state.get(), ExecutorState::Paused);
        assert!(events.try_recv().is_err());
    }
}
