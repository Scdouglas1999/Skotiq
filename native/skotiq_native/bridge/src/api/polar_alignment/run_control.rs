use crate::util::one_shot::{refused, OneShot, OneShotTask};
use skotiq_sequencer::{AdmissionClass, ManualAction};
use std::sync::atomic::{AtomicU64, Ordering as PolarOrdering};
use std::time::Duration;

/// Three-point and all-sky polar alignment: one run at a time, sharing one
/// stop path. A stop waits 6 s for the run to end on its cancel token, then
/// aborts it and waits 4 s more.
pub(crate) static POLAR_RUN: OneShotTask = OneShotTask::new(
    AdmissionClass::Polar,
    Duration::from_secs(6),
    Duration::from_secs(4),
);

/// Bumped when a run is admitted. A task that finds a newer generation
/// exits without emitting over the newer run's status.
pub(crate) static POLAR_ALIGN_GENERATION: AtomicU64 = AtomicU64::new(0);

pub(crate) fn get_polar_align_cancel() -> &'static std::sync::atomic::AtomicBool {
    POLAR_RUN.cancel().token()
}

pub(crate) fn polar_generation() -> &'static AtomicU64 {
    &POLAR_ALIGN_GENERATION
}

/// An admitted polar alignment run and its generation.
pub(crate) struct PolarRun {
    pub(crate) generation: u64,
    run: OneShot,
}

impl PolarRun {
    pub(crate) fn context(
        &self,
        rig: impl FnOnce(&mut skotiq_sequencer::instructions::RunRig),
    ) -> skotiq_sequencer::InstructionContext {
        self.run.context(rig)
    }
}

/// Admit a new run, or say why not.
pub(crate) async fn try_admit_polar_run() -> Result<PolarRun, crate::error::SkotiqError> {
    let run = OneShot::admit(ManualAction::PolarAlignment, POLAR_RUN.cancel())
        .await
        .map_err(|refusal| {
            refused(refusal, || {
                crate::error::SkotiqError::operation_failed(
                    "Polar alignment already running".to_string(),
                )
            })
        })?;
    Ok(PolarRun {
        generation: polar_generation().fetch_add(1, PolarOrdering::Relaxed) + 1,
        run,
    })
}

/// Outcome of a per-iteration stop check inside a running alignment task.
pub(crate) enum PolarLoopControl {
    /// Keep running — this task still owns the run and no cancel is pending.
    Continue,
    /// A newer run has taken the generation; exit without emitting over its
    /// status.
    Superseded,
    /// The user cancelled this run; exit and emit an idle status.
    Cancelled,
}

/// Combined generation + cancellation checkpoint. Prefer this over a bare
/// cancel-flag read inside alignment loops so a superseded task bails without
/// emitting over a newer run.
pub(crate) fn polar_loop_control(generation: u64) -> PolarLoopControl {
    if polar_generation().load(PolarOrdering::Relaxed) != generation {
        PolarLoopControl::Superseded
    } else if get_polar_align_cancel().load(PolarOrdering::Relaxed) {
        PolarLoopControl::Cancelled
    } else {
        PolarLoopControl::Continue
    }
}
