//! A camera or mount lost while a run is under way: the run writes a
//! checkpoint and pauses, and lifts that pause itself once its camera and
//! mount are connected again. The device layer reconnects the device; the
//! app only tells the operator what happened.

use super::*;

/// What the run did about a lost device.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct DeviceLossOutcome {
    /// Why the checkpoint written for the loss was not saved.
    pub checkpoint_error: Option<String>,
    /// Why the run could not be paused.
    pub pause_error: Option<String>,
}

/// What a loss of a `device_type` device does to a run in `state`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LossStep {
    /// Not a device the run pauses for, or no run under way.
    Nothing,
    /// The run is paused already and nothing holds it: its pause stays
    /// whoever placed it, and only the checkpoint is written.
    Checkpoint,
    /// Checkpoint, then pause. A paused run a manual action holds is paused
    /// again so this pause outlives the hold.
    CheckpointAndPause,
}

/// A lost camera or mount pauses the run; other devices have their own
/// recovery inside the run.
fn pauses_the_run(device_type: &str) -> bool {
    device_type.eq_ignore_ascii_case("camera") || device_type.eq_ignore_ascii_case("mount")
}

fn loss_step(device_type: &str, state: ExecutorState, held_by_action: bool) -> LossStep {
    if !pauses_the_run(device_type) || !state.is_under_way() {
        LossStep::Nothing
    } else if state == ExecutorState::Paused && !held_by_action {
        LossStep::Checkpoint
    } else {
        LossStep::CheckpointAndPause
    }
}

impl SequenceExecutor {
    /// A `device_type` device was lost (`"camera"`, `"mount"`, ...). A run
    /// under way gets a checkpoint, and is paused with the origin
    /// `"<device_type> disconnected"` unless it is paused already with no
    /// manual action holding it.
    pub async fn on_device_lost(&self, device_type: &str) -> DeviceLossOutcome {
        let run_state = &self.shared.run_state;
        let step = loss_step(device_type, run_state.get(), run_state.held_by_action());
        let mut outcome = DeviceLossOutcome::default();
        if step == LossStep::Nothing {
            return outcome;
        }
        if let Err(error) = self.save_checkpoint().await {
            tracing::error!("No checkpoint saved after the {device_type} was lost: {error}");
            outcome.checkpoint_error = Some(error);
        }
        if step == LossStep::CheckpointAndPause {
            match self
                .handle()
                .pause_from(Some(format!("{device_type} disconnected")))
                .await
            {
                Ok(()) => run_state.note_device_loss_pause(),
                Err(error) => {
                    tracing::warn!(
                        "The run was not paused after the {device_type} was lost: {error}"
                    );
                    outcome.pause_error = Some(error);
                }
            }
        }
        outcome
    }

    /// A `device_type` device is connected again. When the run is paused for
    /// a lost camera or mount and this is one of those, returns the run's
    /// camera and mount ids, every one of which must be connected before the
    /// pause is lifted. None when there is nothing to lift.
    pub fn device_loss_pause_waits_on(&self, device_type: &str) -> Option<Vec<String>> {
        if !pauses_the_run(device_type) || !self.shared.run_state.paused_for_device_loss() {
            return None;
        }
        let rig = &self.run.as_ref()?.rig;
        Some(
            [&rig.camera_id, &rig.mount_id]
                .into_iter()
                .flatten()
                .filter(|id| !id.is_empty())
                .cloned()
                .collect(),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_camera_or_mount_lost_under_a_run_touches_it() {
        for state in [
            ExecutorState::Idle,
            ExecutorState::Stopping,
            ExecutorState::Completed,
            ExecutorState::Failed,
            ExecutorState::Cancelled,
        ] {
            assert_eq!(
                loss_step("camera", state, false),
                LossStep::Nothing,
                "{state:?}"
            );
        }
        for device in ["focuser", "filterwheel", "guider", "rotator"] {
            assert_eq!(
                loss_step(device, ExecutorState::Running, false),
                LossStep::Nothing
            );
        }
    }

    #[test]
    fn a_running_or_recovering_run_is_checkpointed_and_paused() {
        for device in ["camera", "mount", "Camera"] {
            for state in [ExecutorState::Running, ExecutorState::Recovering] {
                assert_eq!(
                    loss_step(device, state, false),
                    LossStep::CheckpointAndPause,
                    "{device} {state:?}"
                );
            }
        }
    }

    #[test]
    fn a_paused_run_keeps_its_pause_unless_a_manual_action_holds_it() {
        assert_eq!(
            loss_step("camera", ExecutorState::Paused, false),
            LossStep::Checkpoint
        );
        assert_eq!(
            loss_step("camera", ExecutorState::Paused, true),
            LossStep::CheckpointAndPause
        );
    }
}
