//! Control of the sequence run that callers inside the bridge share with the
//! app's FFI functions.

use crate::error::SkotiqError;

/// Whether a run is going: running, paused or recovering.
pub(crate) fn run_is_active() -> bool {
    matches!(
        skotiq_sequencer::executor_handle().state(),
        skotiq_sequencer::ExecutorState::Running
            | skotiq_sequencer::ExecutorState::Paused
            | skotiq_sequencer::ExecutorState::Recovering
    )
}

/// Resume a paused run. The event bridge announces the resume when the run
/// turns Running.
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
    Ok(())
}

#[cfg(test)]
pub(crate) mod tests {
    use crate::event::bus::EventPayload;
    use crate::event::sequencer::SequencerEvent;
    use crate::state::get_state;

    /// Load a long wait and start it, with the process's event bridges up as
    /// the host runs them.
    pub(crate) async fn start_long_wait() {
        let mut sequence = skotiq_sequencer::SequenceDefinition::new("Long wait".to_string());
        sequence.nodes.push(skotiq_sequencer::NodeDefinition {
            id: "wait".to_string(),
            name: "Wait".to_string(),
            node_type: skotiq_sequencer::NodeType::Delay(skotiq_sequencer::DelayConfig {
                seconds: 120.0,
            }),
            enabled: true,
            children: vec![],
        });
        sequence.root_node_id = Some("wait".to_string());
        {
            let mut executor = skotiq_sequencer::get_executor().write().await;
            executor.set_device_ops(std::sync::Arc::new(
                skotiq_sequencer::device_ops::NullDeviceOps,
            ));
            executor.load_sequence(sequence).expect("sequence loads");
        }
        crate::api::sequencer::event_bridge::start_sequencer_event_bridges()
            .expect("the event bridges start");
        crate::api::sequencer::lifecycle::api_sequencer_start()
            .await
            .expect("run starts");
    }

    /// The `Resumed` events the bus carries until it has been quiet for a
    /// moment.
    async fn resumes_after(
        events: &mut tokio::sync::broadcast::Receiver<crate::event::bus::SkotiqEvent>,
    ) -> usize {
        let mut resumed = 0;
        while let Ok(Ok(event)) =
            tokio::time::timeout(std::time::Duration::from_millis(500), events.recv()).await
        {
            if matches!(
                event.payload,
                EventPayload::Sequencer(SequencerEvent::Resumed)
            ) {
                resumed += 1;
            }
        }
        resumed
    }

    /// A resume is announced when the run turns from paused to running, once,
    /// and a resume that leaves the run as it was announces nothing: the
    /// executor answers a resume of a run that is not paused (or one a
    /// recovery still freezes) without resuming it.
    #[tokio::test]
    async fn a_resume_is_announced_only_when_the_run_resumes() {
        let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
        start_long_wait().await;
        let mut events = get_state().event_bus.subscribe();

        super::resume()
            .await
            .expect("the executor takes the resume");
        let unpaused = resumes_after(&mut events).await;

        crate::api::sequencer::lifecycle::api_sequencer_pause(None)
            .await
            .expect("run pauses");
        super::resume().await.expect("run resumes");
        let resumed = resumes_after(&mut events).await;

        crate::api::sequencer::lifecycle::api_sequencer_stop(None)
            .await
            .expect("run stops");
        assert_eq!(
            (unpaused, resumed),
            (0, 1),
            "a run that was not paused is not resumed; a paused one is, once"
        );
    }
}
