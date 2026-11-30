//! Control of the sequence run that callers inside the bridge share with the
//! app's FFI functions.

use crate::error::SkotiqError;
use crate::event::bus::{EventPayload, SkotiqEvent};
use crate::event::equipment::{EventCategory, EventSeverity};
use crate::event::sequencer::SequencerEvent;
use crate::state::get_state;

/// Whether a run is going: running, paused or recovering.
pub(crate) fn run_is_active() -> bool {
    matches!(
        skotiq_sequencer::executor_handle().state(),
        skotiq_sequencer::ExecutorState::Running
            | skotiq_sequencer::ExecutorState::Paused
            | skotiq_sequencer::ExecutorState::Recovering
    )
}

/// Resume a paused run and announce it.
///
/// A run held for a mount fault resumes only once the mount is recovered: its
/// first act would be a slew, and the mount is not where it says.
pub(crate) async fn resume() -> Result<(), SkotiqError> {
    if let Some(reason) = crate::device_manager::motion_guard::any_block_reason() {
        return Err(SkotiqError::operation_failed(reason));
    }

    skotiq_sequencer::executor_handle()
        .resume()
        .await
        .map_err(|e| match e {
            skotiq_sequencer::RunCommandError::Failed(reason) => {
                SkotiqError::operation_failed(format!("Failed to resume sequence: {reason}"))
            }
            refused => crate::api::sequencer::lifecycle::run_command_refused(refused),
        })?;

    get_state().publish_event(SkotiqEvent::new(
        EventSeverity::Info,
        EventCategory::Sequencer,
        EventPayload::Sequencer(SequencerEvent::Resumed),
    ));
    Ok(())
}
