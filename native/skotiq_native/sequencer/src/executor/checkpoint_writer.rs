//! The one writer of a run's checkpoint file.
//!
//! The writer holds handles to everything a checkpoint records and composes
//! the whole document from them each time it saves, so no save has to read
//! the file back to keep a part somebody else wrote.

use super::{ExecutorState, RunCell, RunConfigStore, RunRig};
use crate::checkpoint::{
    CheckpointManager, RunEnd, RunRecords, SessionCheckpoint, TriggerStateSnapshot,
};
use crate::node::resume::ResumeRecord;
use crate::scheduling::integration_budget::BudgetRegistry;
use crate::triggers::TriggerManager;
use crate::{NodeId, NodeStatus, SequenceDefinition};
use std::collections::HashMap;
use std::sync::Arc;
use tokio::sync::RwLock;

/// Where a checkpoint's contents come from.
pub(crate) struct CheckpointSources {
    pub run_state: RunCell,
    pub sequence: SequenceDefinition,
    /// Tree-walk position of every node. Node ids are operator-chosen
    /// strings, so their own ordering says nothing about run order.
    pub execution_order: HashMap<NodeId, usize>,
    pub rig: RunRig,
    pub settings: RunConfigStore,
    pub trigger_manager: Arc<RwLock<TriggerManager>>,
    pub budget_registry: BudgetRegistry,
    pub nodes: crate::node::context::NodeStates,
    pub resume: ResumeRecord,
    /// The app's records of the run, as they stood when the run started:
    /// the app clears its stamp before the run's last write.
    pub records: RunRecords,
}

pub(crate) struct CheckpointWriter {
    manager: Arc<CheckpointManager>,
    sources: CheckpointSources,
    /// The document as last written; what the end of the run amends.
    written: parking_lot::Mutex<Option<SessionCheckpoint>>,
}

impl CheckpointWriter {
    pub(crate) fn new(manager: Arc<CheckpointManager>, sources: CheckpointSources) -> Self {
        Self {
            manager,
            sources,
            written: parking_lot::Mutex::new(None),
        }
    }

    async fn compose(&self) -> SessionCheckpoint {
        let sources = &self.sources;
        let progress = sources.run_state.progress();
        let state = progress.state;

        let mut checkpoint = SessionCheckpoint::new(sources.sequence.clone());
        checkpoint.set_records(sources.records);
        checkpoint.current_node = progress.current_node_id.clone();
        checkpoint.executor_state = state;
        checkpoint.completed_exposures = progress.completed_exposures;
        checkpoint.completed_integration_secs = progress.completed_integration_secs;
        // A run in recovery is still in flight: a crash there resumes too.
        checkpoint.is_active = state.is_under_way();
        let resume = sources.resume.snapshot();
        let mut node_statuses = progress.node_statuses;
        node_statuses.retain(|id, _| !resume.from_earlier_pass.contains(id));
        checkpoint.last_completed_node = node_statuses
            .iter()
            .filter(|(_, status)| matches!(status, NodeStatus::Success))
            .filter_map(|(id, _)| sources.execution_order.get(id).map(|order| (id, *order)))
            .max_by_key(|(_, order)| *order)
            .map(|(id, _)| id.clone());
        checkpoint.node_statuses = node_statuses;

        let rig = &sources.rig;
        checkpoint.set_devices(&rig.devices());
        checkpoint.set_save_path(rig.save_path.clone());
        let config = sources.settings.snapshot();
        checkpoint.altitude_floor = config.altitude_floor;

        let trigger_state = sources.trigger_manager.read().await.state();
        {
            let trigger_state = trigger_state.read().await;
            checkpoint.latitude = trigger_state.settings.observer_latitude;
            checkpoint.longitude = trigger_state.settings.observer_longitude;
            checkpoint.set_trigger_state(TriggerStateSnapshot::from_state(
                &trigger_state,
                config.safety_fail_mode,
                config.filter_focus_offsets,
            ));
        }

        checkpoint.loop_iterations = resume.loop_passes_finished;
        checkpoint.exposure_frames_taken = resume.frames.in_pass;
        checkpoint.exposure_frames_done = resume.frames.in_plan;
        checkpoint.loop_integration_secs = resume.frames.loop_integration;
        checkpoint.budget_states = sources.budget_registry.snapshot().await;
        checkpoint.smart_exposure_states = sources.nodes.smart_exposure.read().await.clone();
        checkpoint.science_photometry_states = sources.nodes.photometry.read().await.clone();
        checkpoint
    }

    /// Write the run as it stands now.
    pub(crate) async fn save(&self) -> Result<(), String> {
        let checkpoint = self.compose().await;
        self.manager.save(&checkpoint)?;
        tracing::debug!(
            "Checkpoint saved ({} exposures, {:.1}s integration)",
            checkpoint.completed_exposures,
            checkpoint.completed_integration_secs
        );
        *self.written.lock() = Some(checkpoint);
        Ok(())
    }

    /// Record how a run that keeps its checkpoint ended, with where it got
    /// to: the steps it finished, its loop passes and the frames of a burst
    /// it stopped in, as they stand now, and the progress it reached. The
    /// checkpoint stays resumable, as it was last saved while the run was
    /// live.
    pub(crate) async fn record_run_end(
        &self,
        end: RunEnd,
        completed_exposures: u32,
        completed_integration_secs: f64,
    ) -> Result<(), String> {
        let live = self
            .written
            .lock()
            .as_ref()
            .map(|written| (written.executor_state, written.is_active));
        let Some((executor_state, is_active)) = live else {
            return self.manager.record_run_end(
                end,
                completed_exposures,
                completed_integration_secs,
            );
        };
        let mut checkpoint = self.compose().await;
        checkpoint.executor_state = executor_state;
        checkpoint.is_active = is_active;
        checkpoint.ended = Some(end);
        checkpoint.completed_exposures = completed_exposures;
        checkpoint.completed_integration_secs = completed_integration_secs;
        self.manager.save(&checkpoint)?;
        *self.written.lock() = Some(checkpoint);
        Ok(())
    }

    /// The run finished: keep the file for the session report, no longer
    /// resumable.
    pub(crate) fn mark_completed(&self) -> Result<(), String> {
        self.amend(
            |checkpoint| {
                checkpoint.is_active = false;
                checkpoint.executor_state = ExecutorState::Completed;
            },
            CheckpointManager::mark_completed,
        )
    }

    /// The file was removed; there is nothing left to amend.
    pub(crate) fn forget(&self) {
        *self.written.lock() = None;
    }

    /// Change the document last written and write it again. A run that ended
    /// before its first save has written nothing; what is on disk then is an
    /// earlier run's file, which `on_disk` amends as it always has.
    fn amend(
        &self,
        edit: impl FnOnce(&mut SessionCheckpoint),
        on_disk: impl FnOnce(&CheckpointManager) -> Result<(), String>,
    ) -> Result<(), String> {
        let mut written = self.written.lock();
        match written.as_mut() {
            Some(checkpoint) => {
                edit(checkpoint);
                self.manager.save(checkpoint)
            }
            None => on_disk(&self.manager),
        }
    }
}
