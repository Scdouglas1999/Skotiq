use crate::util::one_shot::{refused, OneShot, OneShotTask};
use skotiq_sequencer::{AdmissionClass, ManualAction};
use std::time::Duration;

/// Three-point and all-sky polar alignment: one run at a time, sharing one
/// stop path. A stop waits 6 s for the run to end on its cancel token, then
/// aborts it and waits 4 s more.
pub(crate) static POLAR_RUN: OneShotTask = OneShotTask::new(
    AdmissionClass::Polar,
    Duration::from_secs(6),
    Duration::from_secs(4),
);

/// Admit a new run, or say why not.
pub(crate) async fn try_admit_polar_run() -> Result<OneShot, crate::error::SkotiqError> {
    OneShot::admit(ManualAction::PolarAlignment, POLAR_RUN.cancel())
        .await
        .map_err(|refusal| {
            refused(refusal, || {
                crate::error::SkotiqError::operation_failed(
                    "Polar alignment already running".to_string(),
                )
            })
        })
}
