//! The run's observing site comes from the host's one store (the device
//! layer's `get_observer_location`), read again at each step and monitor
//! tick: an edit applies from the next one, a clear keeps the last site the
//! run had, and a restored run takes its checkpoint's site until the store's
//! site is edited.

use super::*;
use crate::executor::scenario_sim_tests::ScriptedDeviceOps;

const NEW_YORK: (f64, f64) = (40.71, -74.01);
const SYDNEY: (f64, f64) = (-33.87, 151.21);

/// 22:00 in New York and the next afternoon in Sydney: far from either
/// site's dawn, so the dawn trigger never ends the run mid-test.
const NIGHT: &str = "2026-11-30T03:00:00Z";

/// A target at the celestial pole (its altitude is the site's latitude)
/// with one long wait under it, so the 1 Hz monitor gets many ticks.
fn pole_target() -> SequenceDefinition {
    let mut sequence = SequenceDefinition::new("Site".to_string());
    sequence.nodes.push(crate::NodeDefinition {
        id: "target".to_string(),
        name: "Target".to_string(),
        node_type: crate::NodeType::TargetHeader(crate::TargetHeaderConfig {
            target_name: "North celestial pole".to_string(),
            ra_hours: 0.712,
            dec_degrees: 90.0,
            ..crate::TargetHeaderConfig::default()
        }),
        enabled: true,
        children: vec!["wait".to_string()],
    });
    sequence.nodes.push(crate::NodeDefinition {
        id: "wait".to_string(),
        name: "Wait".to_string(),
        node_type: crate::NodeType::Delay(crate::DelayConfig { seconds: 30.0 }),
        enabled: true,
        children: vec![],
    });
    sequence.root_node_id = Some("target".to_string());
    sequence
}

async fn executor_at(ops: Arc<ScriptedDeviceOps>) -> SequenceExecutor {
    let mut executor = SequenceExecutor::new();
    executor.set_device_ops(ops);
    executor.set_clock(crate::scheduling::MockClock::at(NIGHT));
    // The poll phase is what these tests read; the action triggers would
    // steer the run mid-assertion.
    let mut manager = executor.shared.trigger_manager.write().await;
    for id in ["altitude_limit", "meridian_flip", "hfr_degraded"] {
        manager.remove_trigger(id);
    }
    drop(manager);
    executor
}

async fn trigger_state(executor: &SequenceExecutor) -> TriggerState {
    let manager = executor.shared.trigger_manager.read().await;
    let state = manager.state();
    let guard = state.read().await;
    guard.clone()
}

async fn wait_for(
    executor: &SequenceExecutor,
    what: &str,
    predicate: impl Fn(&TriggerState) -> bool,
) -> TriggerState {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(15);
    loop {
        let snapshot = trigger_state(executor).await;
        if predicate(&snapshot) {
            return snapshot;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "timed out waiting for {what}"
        );
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
}

fn site_of(state: &TriggerState) -> Option<(f64, f64)> {
    state
        .settings
        .observer_latitude
        .zip(state.settings.observer_longitude)
}

fn at(state: &TriggerState, site: (f64, f64)) -> bool {
    site_of(state) == Some(site)
        && state.telemetry.dawn_time.is_some()
        && state
            .target
            .current_altitude
            .is_some_and(|altitude| (altitude - site.0).abs() < 0.5)
}

/// An edit of the host's site, with no run-settings push, reaches the
/// monitor's flip/horizon/dawn inputs from its next tick.
#[tokio::test]
async fn an_edited_site_reaches_the_trigger_math_from_the_next_tick() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    *ops.observer_location.lock().unwrap() = Some(NEW_YORK);
    let mut executor = executor_at(ops.clone()).await;
    executor
        .load_sequence(pole_target())
        .expect("sequence loads");
    executor.start().await.expect("run starts");

    let first = wait_for(&executor, "the New York site", |s| at(s, NEW_YORK)).await;

    *ops.observer_location.lock().unwrap() = Some(SYDNEY);
    let second = wait_for(&executor, "the edited Sydney site", |s| at(s, SYDNEY)).await;
    executor.stop().await.ok();

    assert_ne!(
        second.telemetry.dawn_time, first.telemetry.dawn_time,
        "dawn is recomputed for the edited site"
    );
}

/// A site cleared mid-run leaves the run on the last site it had (the
/// edited one, not the one it started with) until the run ends.
#[tokio::test]
async fn a_cleared_site_keeps_the_last_site_the_run_had() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    *ops.observer_location.lock().unwrap() = Some(NEW_YORK);
    let mut executor = executor_at(ops.clone()).await;
    executor
        .load_sequence(pole_target())
        .expect("sequence loads");
    executor.start().await.expect("run starts");

    wait_for(&executor, "the New York site", |s| at(s, NEW_YORK)).await;
    *ops.observer_location.lock().unwrap() = Some(SYDNEY);
    wait_for(&executor, "the edited Sydney site", |s| at(s, SYDNEY)).await;

    *ops.observer_location.lock().unwrap() = None;
    // Several monitor ticks.
    tokio::time::sleep(std::time::Duration::from_millis(2_500)).await;
    let after_clear = trigger_state(&executor).await;
    executor.stop().await.ok();

    assert!(
        at(&after_clear, SYDNEY),
        "the run keeps its last site after a clear, got {:?}",
        site_of(&after_clear)
    );
}

/// A checkpoint as earlier releases wrote it: the run's site in its own
/// fields and in the trigger-state snapshot.
fn old_checkpoint_at(sequence: &SequenceDefinition, site: (f64, f64)) -> serde_json::Value {
    let mut checkpoint = crate::checkpoint::SessionCheckpoint::new(sequence.clone());
    checkpoint.is_active = true;
    checkpoint.executor_state = ExecutorState::Running;
    let mut json = serde_json::to_value(&checkpoint).expect("checkpoint serializes");
    json["latitude"] = serde_json::json!(site.0);
    json["longitude"] = serde_json::json!(site.1);
    let mut trigger_state =
        serde_json::to_value(crate::checkpoint::TriggerStateSnapshot::from_state(
            &TriggerState::new(),
            crate::SafetyFailMode::default(),
            std::collections::HashMap::new(),
        ))
        .expect("trigger state serializes");
    trigger_state["observer_latitude"] = serde_json::json!(site.0);
    trigger_state["observer_longitude"] = serde_json::json!(site.1);
    json["trigger_state"] = trigger_state;
    json
}

async fn restored_executor(
    store: Option<(f64, f64)>,
) -> (SequenceExecutor, Arc<ScriptedDeviceOps>, std::path::PathBuf) {
    let sequence = pole_target();
    let dir = std::env::temp_dir().join(format!("sk-site-restore-{}", uuid::Uuid::new_v4()));
    let checkpoint_dir = dir.join("checkpoint");
    std::fs::create_dir_all(&checkpoint_dir).unwrap();
    std::fs::write(
        checkpoint_dir.join("skotiq_session.checkpoint"),
        serde_json::to_string_pretty(&old_checkpoint_at(&sequence, NEW_YORK)).unwrap(),
    )
    .unwrap();

    let ops = Arc::new(ScriptedDeviceOps::new());
    *ops.observer_location.lock().unwrap() = store;
    let mut executor = executor_at(ops.clone()).await;
    executor.set_checkpoint_dir(&checkpoint_dir);
    executor
        .resume_from_checkpoint()
        .await
        .expect("the checkpoint loads");
    executor.start().await.expect("run starts");
    (executor, ops, dir)
}

/// A restored run takes the site its checkpoint recorded, whatever the host's
/// store holds or lacks, with the sky worked out for it.
#[tokio::test]
async fn a_restored_run_takes_its_checkpoints_site() {
    for store in [Some(SYDNEY), None] {
        let (mut executor, _ops, dir) = restored_executor(store).await;
        let restored = wait_for(&executor, "a site on the restored run", |s| {
            site_of(s).is_some() && s.target.current_altitude.is_some()
        })
        .await;
        executor.stop().await.ok();
        let _ = std::fs::remove_dir_all(&dir);

        assert!(
            at(&restored, NEW_YORK),
            "store {store:?}: the restored run reads its checkpoint's site, got {:?}",
            site_of(&restored)
        );
    }
}

/// An edit of the host's site after the restore applies from the next tick,
/// as it does on any run.
#[tokio::test]
async fn a_site_edited_after_a_restore_applies() {
    let (mut executor, ops, dir) = restored_executor(Some(SYDNEY)).await;
    wait_for(&executor, "the checkpoint's site", |s| at(s, NEW_YORK)).await;

    *ops.observer_location.lock().unwrap() = Some((46.0, 7.0));
    wait_for(&executor, "the edited site", |s| at(s, (46.0, 7.0))).await;
    executor.stop().await.ok();
    let _ = std::fs::remove_dir_all(&dir);
}

/// A checkpoint records the site the run has, for a restore to take.
#[tokio::test]
async fn a_checkpoint_records_the_runs_site() {
    let (mut executor, ops, dir) = restored_executor(Some(SYDNEY)).await;
    *ops.observer_location.lock().unwrap() = Some((46.0, 7.0));
    wait_for(&executor, "the edited site", |s| at(s, (46.0, 7.0))).await;
    executor
        .save_checkpoint()
        .await
        .expect("checkpoint written");
    let written: serde_json::Value = serde_json::from_str(
        &std::fs::read_to_string(dir.join("checkpoint").join("skotiq_session.checkpoint")).unwrap(),
    )
    .unwrap();
    executor.stop().await.ok();
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(
        (written["latitude"].as_f64(), written["longitude"].as_f64()),
        (Some(46.0), Some(7.0))
    );
}
