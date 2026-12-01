//! What a lost camera or mount does to the run, by the state the run is in:
//! every run under way gets a checkpoint, and the run lifts only the pause it
//! placed for the loss.

use super::action_hold_tests::wait_for;
use super::*;
use crate::device_ops::NullDeviceOps;
use crate::{DelayConfig, NodeType, SequenceDefinition};

struct LossRig {
    executor: SequenceExecutor,
    dir: std::path::PathBuf,
}

impl LossRig {
    /// When the run's checkpoint was last written. The run writes one as it
    /// starts and every 30 s after.
    fn checkpoint_written_at(&self) -> Option<std::time::SystemTime> {
        std::fs::read_dir(self.dir.join("checkpoint"))
            .ok()?
            .filter_map(|entry| entry.ok()?.metadata().ok()?.modified().ok())
            .max()
    }

    /// The run's start-up checkpoint is on disk, and the clock has moved past
    /// it, so a later write shows.
    async fn settled(&self) -> Option<std::time::SystemTime> {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while self.checkpoint_written_at().is_none() {
            assert!(
                std::time::Instant::now() < deadline,
                "no start-up checkpoint"
            );
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        self.checkpoint_written_at()
    }
}

impl Drop for LossRig {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

fn long_wait() -> SequenceDefinition {
    let mut sequence = SequenceDefinition::new("Long wait".to_string());
    sequence.nodes.push(crate::NodeDefinition {
        id: "wait".to_string(),
        name: "Wait".to_string(),
        node_type: NodeType::Delay(DelayConfig { seconds: 120.0 }),
        enabled: true,
        children: vec![],
    });
    sequence.root_node_id = Some("wait".to_string());
    sequence
}

/// A run with a camera and a mount, checkpointing into a scratch folder.
async fn running_rig() -> LossRig {
    let dir = std::env::temp_dir().join(format!("sk-device-loss-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut executor = SequenceExecutor::new();
    executor.set_checkpoint_dir(dir.join("checkpoint"));
    executor.set_device_ops(Arc::new(NullDeviceOps));
    executor.set_devices(AssignedDevices {
        camera_id: Some("sim_camera_1".to_string()),
        mount_id: Some("sim_mount_1".to_string()),
        ..AssignedDevices::default()
    });
    executor.load_sequence(long_wait()).expect("sequence loads");
    executor.start().await.expect("run starts");
    wait_for(&executor, ExecutorState::Running).await;
    LossRig { executor, dir }
}

fn the_runs_devices() -> Option<Vec<String>> {
    Some(vec!["sim_camera_1".to_string(), "sim_mount_1".to_string()])
}

#[tokio::test]
async fn a_running_run_is_checkpointed_paused_and_waits_on_its_camera_and_mount() {
    let mut rig = running_rig().await;
    let before = rig.settled().await;
    let executor = &rig.executor;

    let outcome = executor.on_device_lost("camera").await;

    assert_eq!(outcome, DeviceLossOutcome::default());
    assert!(
        rig.checkpoint_written_at() > before,
        "a checkpoint was written"
    );
    wait_for(executor, ExecutorState::Paused).await;
    assert_eq!(
        executor.handle().pause_cause(),
        Some(PauseCause::Requested("camera disconnected".to_string()))
    );
    assert_eq!(
        executor.device_loss_pause_waits_on("camera"),
        the_runs_devices()
    );
    assert_eq!(
        executor.device_loss_pause_waits_on("mount"),
        the_runs_devices()
    );
    assert_eq!(executor.device_loss_pause_waits_on("focuser"), None);
    rig.executor.stop().await.ok();
}

#[tokio::test]
async fn a_run_the_operator_paused_is_checkpointed_and_keeps_its_pause() {
    let mut rig = running_rig().await;
    let executor = &rig.executor;
    executor.handle().pause_from(None).await.unwrap();
    wait_for(executor, ExecutorState::Paused).await;
    let before = rig.settled().await;

    let outcome = rig.executor.on_device_lost("mount").await;

    let executor = &rig.executor;
    assert_eq!(outcome, DeviceLossOutcome::default());
    assert!(
        rig.checkpoint_written_at() > before,
        "a checkpoint was written"
    );
    assert_eq!(executor.handle().pause_cause(), Some(PauseCause::Operator));
    assert_eq!(executor.device_loss_pause_waits_on("mount"), None);
    rig.executor.stop().await.ok();
}

#[tokio::test]
async fn a_run_a_manual_action_holds_is_paused_under_the_loss_too() {
    let mut rig = running_rig().await;
    let executor = &rig.executor;
    executor.handle().hold_for_action("host").await.unwrap();
    wait_for(executor, ExecutorState::Paused).await;

    executor.on_device_lost("camera").await;
    tokio::time::sleep(std::time::Duration::from_millis(200)).await;

    assert_eq!(
        executor.handle().end_action_hold("host"),
        Err(RunCommandError::StillPaused(
            "camera disconnected".to_string()
        ))
    );
    assert_eq!(
        executor.device_loss_pause_waits_on("camera"),
        the_runs_devices()
    );
    rig.executor.stop().await.ok();
}

#[tokio::test]
async fn the_loss_pause_is_not_the_runs_to_lift_after_the_operator_resumed_and_paused_again() {
    let mut rig = running_rig().await;
    let executor = &rig.executor;
    executor.on_device_lost("camera").await;
    wait_for(executor, ExecutorState::Paused).await;

    executor.handle().resume().await.unwrap();
    wait_for(executor, ExecutorState::Running).await;
    executor.handle().pause_from(None).await.unwrap();
    wait_for(executor, ExecutorState::Paused).await;

    assert_eq!(executor.device_loss_pause_waits_on("camera"), None);
    rig.executor.stop().await.ok();
}

#[tokio::test]
async fn a_run_not_under_way_and_other_devices_are_left_alone() {
    let dir = std::env::temp_dir().join(format!("sk-device-loss-{}", uuid::Uuid::new_v4()));
    let mut idle = SequenceExecutor::new();
    idle.set_checkpoint_dir(dir.join("checkpoint"));
    idle.load_sequence(long_wait()).expect("sequence loads");
    assert_eq!(
        idle.on_device_lost("camera").await,
        DeviceLossOutcome::default()
    );
    assert!(
        !dir.join("checkpoint").exists(),
        "no checkpoint for an idle executor"
    );
    let _ = std::fs::remove_dir_all(&dir);

    let mut rig = running_rig().await;
    let before = rig.settled().await;
    let executor = &rig.executor;
    executor.on_device_lost("focuser").await;
    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
    assert_eq!(executor.get_state().await, ExecutorState::Running);
    assert_eq!(
        rig.checkpoint_written_at(),
        before,
        "no checkpoint for a focuser"
    );
    rig.executor.stop().await.ok();
}

#[tokio::test]
async fn a_checkpoint_that_fails_is_told_and_the_run_is_paused_anyway() {
    let mut executor = SequenceExecutor::new();
    executor.set_device_ops(Arc::new(NullDeviceOps));
    executor.load_sequence(long_wait()).expect("sequence loads");
    executor.start().await.expect("run starts");
    wait_for(&executor, ExecutorState::Running).await;

    let outcome = executor.on_device_lost("camera").await;

    assert!(outcome.checkpoint_error.is_some(), "{outcome:?}");
    assert_eq!(outcome.pause_error, None);
    wait_for(&executor, ExecutorState::Paused).await;
    assert_eq!(executor.device_loss_pause_waits_on("camera"), Some(vec![]));
    executor.stop().await.ok();
}
