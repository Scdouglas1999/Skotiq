//! Device moves the operator commands by hand (a jog, a GoTo, homing, a
//! focuser, rotator or filter move) are let in by the executor first
//! ([`skotiq_sequencer::ExecutorHandle::admit_operator_command`]): refused
//! while a run drives the rig, and holding a paused run for the move.

use crate::error::{ErrorKind, SkotiqError};
use skotiq_sequencer::{ManualHold, ManualRefusal, OperatorCommand};
use std::future::Future;
use std::time::Duration;

/// Let `command` in, or the refusal the app shows.
pub(crate) async fn admit(command: OperatorCommand) -> Result<ManualHold, SkotiqError> {
    skotiq_sequencer::executor_handle()
        .admit_operator_command(command)
        .await
        .map_err(|refusal| match refusal {
            ManualRefusal::RunUnderWay(reason) => {
                SkotiqError::refused(ErrorKind::ExecutorNotIdle, reason)
            }
            ManualRefusal::Busy => {
                SkotiqError::refused(ErrorKind::Busy, "Another operation is under way.")
            }
        })
}

/// How often a held focuser move is read for the end of its travel.
pub(crate) const FOCUSER_IDLE_POLL: Duration = Duration::from_millis(500);

/// Keep `hold` on the paused run until the device stops moving: a driver
/// accepts a move long before the device arrives. `is_moving` is read at
/// once and then every `poll`; the hold ends when it answers not moving,
/// when it fails, when the run ends, or after `limit`. A hold that holds
/// nothing is let go at once.
pub(crate) fn hold_until_idle<F, Fut, E>(
    hold: ManualHold,
    mut is_moving: F,
    poll: Duration,
    limit: Duration,
) where
    F: FnMut() -> Fut + Send + 'static,
    Fut: Future<Output = Result<bool, E>> + Send,
    E: std::fmt::Display,
{
    if !hold.holds_the_run() {
        return;
    }
    tokio::spawn(async move {
        let deadline = tokio::time::Instant::now() + limit;
        while hold.run_under_way() {
            match is_moving().await {
                Ok(true) => {}
                Ok(false) => break,
                Err(error) => {
                    tracing::warn!("Could not read whether the device is moving ({error}); the run is no longer held for it");
                    break;
                }
            }
            if tokio::time::Instant::now() >= deadline {
                tracing::warn!(
                    "The device still reads as moving after {}s; the run is no longer held for it",
                    limit.as_secs()
                );
                break;
            }
            tokio::time::sleep(poll).await;
        }
        drop(hold);
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use skotiq_sequencer::{
        DelayConfig, ExecutorState, NodeDefinition, NodeType, SequenceDefinition, SequenceExecutor,
    };
    use std::sync::atomic::{AtomicU32, Ordering};
    use std::sync::Arc;

    async fn wait_for(executor: &SequenceExecutor, state: ExecutorState) {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
        while executor.get_state().await != state {
            assert!(tokio::time::Instant::now() < deadline, "never {state:?}");
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    }

    async fn paused_run() -> SequenceExecutor {
        let mut sequence = SequenceDefinition::new("Long wait".to_string());
        sequence.nodes.push(NodeDefinition {
            id: "wait".to_string(),
            name: "Wait".to_string(),
            node_type: NodeType::Delay(DelayConfig { seconds: 120.0 }),
            enabled: true,
            children: vec![],
        });
        sequence.root_node_id = Some("wait".to_string());
        let mut executor = SequenceExecutor::new();
        executor.set_device_ops(Arc::new(skotiq_sequencer::device_ops::NullDeviceOps));
        executor.load_sequence(sequence).expect("sequence loads");
        executor.start().await.expect("run starts");
        wait_for(&executor, ExecutorState::Running).await;
        executor.handle().pause_from(None).await.expect("pauses");
        wait_for(&executor, ExecutorState::Paused).await;
        executor
    }

    /// A paused run held for a focuser move stays held while the focuser
    /// reads as moving, not only until the driver accepted the move.
    #[tokio::test]
    async fn a_paused_run_stays_held_until_the_focuser_stops() {
        let mut executor = paused_run().await;
        let handle = executor.handle();
        let hold = handle
            .admit_operator_command(OperatorCommand::FocuserMove)
            .await
            .expect("a paused run lets the move in");
        let reads = Arc::new(AtomicU32::new(0));
        let counted = reads.clone();
        hold_until_idle(
            hold,
            move || {
                let counted = counted.clone();
                async move { Ok::<_, String>(counted.fetch_add(1, Ordering::SeqCst) < 3) }
            },
            Duration::from_millis(20),
            Duration::from_secs(30),
        );
        assert!(
            handle.held_by_action(),
            "released when the move was accepted"
        );
        assert_eq!(
            handle.resume().await,
            Err(skotiq_sequencer::RunCommandError::HeldByAction)
        );

        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        while handle.held_by_action() {
            assert!(tokio::time::Instant::now() < deadline, "never released");
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(
            reads.load(Ordering::SeqCst),
            4,
            "released at the first idle read"
        );
        assert_eq!(executor.get_state().await, ExecutorState::Paused);
        executor.stop().await.expect("stops");
    }

    /// The app holds a paused run around its own command and lets go when
    /// the driver accepted the move; the run stays held until the focuser
    /// stops all the same.
    #[tokio::test]
    async fn a_run_the_app_held_stays_held_until_the_focuser_stops() {
        let mut executor = paused_run().await;
        let handle = executor.handle();
        handle
            .hold_for_action("manual focuser move")
            .await
            .expect("the app's hold");
        let hold = handle
            .admit_operator_command(OperatorCommand::FocuserMove)
            .await
            .expect("let in");
        let reads = Arc::new(AtomicU32::new(0));
        let counted = reads.clone();
        hold_until_idle(
            hold,
            move || {
                let counted = counted.clone();
                async move { Ok::<_, String>(counted.fetch_add(1, Ordering::SeqCst) < 3) }
            },
            Duration::from_millis(20),
            Duration::from_secs(30),
        );
        assert!(handle.release_action_hold("manual focuser move"));
        assert!(
            handle.held_by_action(),
            "let go when the app's command returned"
        );

        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        while handle.held_by_action() {
            assert!(tokio::time::Instant::now() < deadline, "never released");
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(reads.load(Ordering::SeqCst), 4);
        executor.stop().await.expect("stops");
    }

    /// A focuser that cannot say whether it moves does not keep the run held.
    #[tokio::test]
    async fn an_unreadable_focuser_lets_the_run_go() {
        let mut executor = paused_run().await;
        let handle = executor.handle();
        let hold = handle
            .admit_operator_command(OperatorCommand::FocuserMove)
            .await
            .expect("let in");
        hold_until_idle(
            hold,
            || async { Err::<bool, _>("no answer") },
            Duration::from_millis(20),
            Duration::from_secs(30),
        );
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        while handle.held_by_action() {
            assert!(tokio::time::Instant::now() < deadline, "never released");
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        executor.stop().await.expect("stops");
    }
}
