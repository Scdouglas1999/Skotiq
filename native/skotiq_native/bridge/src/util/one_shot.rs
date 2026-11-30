//! One-shot operations the operator starts outside a run: autofocus,
//! backlash calibration, centering, three-point and all-sky polar alignment.
//!
//! Each is let in by the executor ([`skotiq_sequencer::ExecutorHandle::admit_manual`]),
//! arms its own cancel token only once admitted, runs its instruction in a
//! context that reports through the one-shot event bridge, and lets go of
//! its admission when it ends. One that runs in the background is stopped
//! through [`OneShotTask::stop`], which returns only once the task has ended.

use crate::state::get_state;
use crate::unified_device_ops::create_unified_device_ops;
use skotiq_sequencer::instructions::{InstructionContext, RunRig, RunShared};
use skotiq_sequencer::{Admission, AdmissionClass, ManualAction, ManualAdmission, ManualRefusal};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Duration;
use tokio::sync::{Mutex, MutexGuard};
use tokio::task::JoinHandle;

/// The cancel request of one kind of one-shot operation.
pub(crate) struct OneShotCancel {
    token: OnceLock<Arc<AtomicBool>>,
}

impl OneShotCancel {
    pub(crate) const fn new() -> Self {
        Self {
            token: OnceLock::new(),
        }
    }

    pub(crate) fn token(&self) -> &Arc<AtomicBool> {
        self.token.get_or_init(|| Arc::new(AtomicBool::new(false)))
    }

    /// Ask the operation under way to stop.
    pub(crate) fn request(&self) {
        self.token().store(true, Ordering::Relaxed);
    }
}

/// An admitted one-shot operation; it holds its admission until dropped.
pub(crate) struct OneShot {
    admission: ManualAdmission,
    cancel: Arc<AtomicBool>,
}

impl OneShot {
    /// Let `action` in, then clear its cancel token. A refused start leaves
    /// the token alone, so it cannot clear a stop asked of the operation
    /// already under way.
    pub(crate) async fn admit(
        action: ManualAction,
        cancel: &OneShotCancel,
    ) -> Result<Self, ManualRefusal> {
        let admission = skotiq_sequencer::executor_handle()
            .admit_manual(action)
            .await?;
        let cancel = cancel.token().clone();
        cancel.store(false, Ordering::Relaxed);
        Ok(Self { admission, cancel })
    }

    /// The context the operation's instruction runs in: the app's devices,
    /// the executor's admission record, `rig` set by the caller, and its
    /// events published through the one-shot event bridge.
    pub(crate) fn context(&self, rig: impl FnOnce(&mut RunRig)) -> InstructionContext {
        let mut run = RunShared::new(create_unified_device_ops());
        run.admissions = skotiq_sequencer::executor_handle().admissions();
        rig(&mut run.rig);
        run.event_tx = Some(super::executor_event_bridge::spawn_executor_event_bridge(
            get_state().clone(),
        ));
        InstructionContext::new(run, self.cancel.clone())
    }

    /// The class admission, for an instruction that takes it by value; the
    /// rest of the admission stays with the returned hold until it drops.
    pub(crate) fn split(self) -> (Admission, skotiq_sequencer::ManualHold) {
        self.admission.split()
    }
}

/// The error a refused one-shot start returns: `busy` when another
/// operation of its kind is under way, the run's reason when the run drives
/// the rig.
pub(crate) fn refused(
    refusal: ManualRefusal,
    busy: impl FnOnce() -> crate::error::SkotiqError,
) -> crate::error::SkotiqError {
    match refusal {
        ManualRefusal::Busy => busy(),
        ManualRefusal::RunUnderWay(reason) => {
            crate::error::SkotiqError::refused(crate::error::ErrorKind::ExecutorNotIdle, reason)
        }
    }
}

/// How [`OneShotTask::stop`] ended.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum StopEnd {
    /// Nothing of the kind was under way.
    NotRunning,
    /// The task ended.
    Stopped,
}

/// A kind of one-shot operation that runs in the background, one task at a
/// time.
pub(crate) struct OneShotTask {
    class: AdmissionClass,
    cancel: OneShotCancel,
    task: Mutex<Option<JoinHandle<()>>>,
    /// Held from admission until the task is stored, and by a stop, so a
    /// stop never finds an admitted operation without its task.
    control: Mutex<()>,
    clean_grace: Duration,
    abort_grace: Duration,
}

impl OneShotTask {
    /// `clean_grace` is how long a stop waits for the task to end on its
    /// cancel token before it aborts it; `abort_grace` how long it then waits
    /// for the aborted task to end.
    pub(crate) const fn new(
        class: AdmissionClass,
        clean_grace: Duration,
        abort_grace: Duration,
    ) -> Self {
        Self {
            class,
            cancel: OneShotCancel::new(),
            task: Mutex::const_new(None),
            control: Mutex::const_new(()),
            clean_grace,
            abort_grace,
        }
    }

    pub(crate) fn cancel(&self) -> &OneShotCancel {
        &self.cancel
    }

    pub(crate) async fn control(&self) -> MutexGuard<'_, ()> {
        self.control.lock().await
    }

    /// Whether an operation of the kind holds its admission.
    pub(crate) fn is_running(&self) -> bool {
        skotiq_sequencer::executor_handle()
            .admissions()
            .is_held(self.class)
    }

    /// Keep `handle` for the stop path, in place of a finished task's.
    pub(crate) async fn store(&self, handle: JoinHandle<()>) {
        *self.task.lock().await = Some(handle);
    }

    /// Stop the operation under way and return once its task has ended.
    /// Asks it to stop through its cancel token, then aborts it after the
    /// clean grace. When the end cannot be confirmed the task is kept, its
    /// admission stays held so nothing new starts, and the stop fails.
    pub(crate) async fn stop(&self, label: &str) -> Result<StopEnd, crate::error::SkotiqError> {
        let _control = self.control().await;
        if !self.is_running() {
            return Ok(StopEnd::NotRunning);
        }
        self.cancel.request();
        tracing::info!("Stopping {label}; awaiting task termination");

        let handle = { self.task.lock().await.take() };
        if let Some(mut handle) = handle {
            let abort = handle.abort_handle();
            let ended = match tokio::time::timeout(self.clean_grace, &mut handle).await {
                Ok(_) => true,
                Err(_) => {
                    tracing::warn!(
                        "{label} did not stop cooperatively in {}s; aborting task",
                        self.clean_grace.as_secs()
                    );
                    abort.abort();
                    tokio::time::timeout(self.abort_grace, &mut handle)
                        .await
                        .is_ok()
                }
            };
            if !ended {
                *self.task.lock().await = Some(handle);
                return Err(crate::error::SkotiqError::operation_failed(format!(
                    "{label} stop timed out; task is still terminating"
                )));
            }
        }
        Ok(StopEnd::Stopped)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::{ErrorKind, SkotiqError};

    #[test]
    fn a_start_the_run_refuses_carries_the_runs_reason() {
        let busy = || SkotiqError::device_busy("focuser", "autofocus");
        let error = refused(
            ManualRefusal::RunUnderWay("A sequence is running.".to_string()),
            busy,
        );
        assert_eq!(error.kind, ErrorKind::ExecutorNotIdle);
        assert_eq!(error.message, "A sequence is running.");
        assert_eq!(refused(ManualRefusal::Busy, busy).kind, ErrorKind::Busy);
    }
}
