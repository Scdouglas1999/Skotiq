//! Scenario sims for the ways a run ends at the end of the night: the plan's
//! shutdown steps after its targets must still run when a trigger ends the
//! night by cancelling the node tree.

use super::scenario_sim_tests::{
    bring_dawn_near, drain_fired_and_errors, start_run_in_guide_star_recovery, wait_for_monitor,
    wait_for_state, ScriptedDeviceOps, DAWN_OFF,
};
use crate::device_ops::SharedDeviceOps;
use crate::{
    DelayConfig, LoopCondition, LoopConfig, NodeDefinition, NodeType, SequenceDefinition,
    WarmConfig,
};
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::Duration;

fn node(id: &str, name: &str, node_type: NodeType) -> NodeDefinition {
    NodeDefinition {
        id: id.into(),
        name: name.into(),
        enabled: true,
        node_type,
        children: vec![],
    }
}

/// A plan shaped like the owner's Smart Night plans: one long imaging step,
/// then Stop Guiding, `put_away` and Warm Camera.
fn night_plan(put_away: NodeDefinition) -> SequenceDefinition {
    let steps = vec![
        node(
            "imaging",
            "Imaging",
            NodeType::Delay(DelayConfig { seconds: 600.0 }),
        ),
        node("stop-guiding", "Stop Guiding", NodeType::StopGuiding),
        put_away,
        node(
            "warm",
            "Warm camera",
            NodeType::WarmCamera(WarmConfig::default()),
        ),
    ];
    let mut root = node(
        "root",
        "Night",
        NodeType::Loop(LoopConfig {
            iterations: Some(1),
            condition: LoopCondition::Count,
            ..Default::default()
        }),
    );
    root.children = steps.iter().map(|n| n.id.clone()).collect();
    let mut sequence = SequenceDefinition::new("Night".into());
    sequence.root_node_id = Some("root".into());
    sequence.nodes = std::iter::once(root).chain(steps).collect();
    sequence
}

async fn start_night(
    mut executor: super::SequenceExecutor,
    ops: Arc<ScriptedDeviceOps>,
    plan: SequenceDefinition,
) -> super::SequenceExecutor {
    ops.cooler_idle.store(true, Ordering::SeqCst);
    executor.set_devices(crate::executor::AssignedDevices {
        camera_id: Some("cam-1".to_string()),
        mount_id: Some("mount-1".to_string()),
        ..Default::default()
    });
    executor.set_device_ops(ops as SharedDeviceOps);
    executor.load_sequence(plan).expect("sequence loads");
    executor.start().await.expect("executor starts");
    executor
}

async fn wait_until_finished(executor: &super::SequenceExecutor) -> super::ExecutorState {
    wait_for_state(executor, Duration::from_secs(20), |s| {
        matches!(
            s,
            super::ExecutorState::Cancelled
                | super::ExecutorState::Completed
                | super::ExecutorState::Failed
        )
    })
    .await
}

fn notified(calls: &[String], text: &str) -> bool {
    calls
        .iter()
        .any(|c| c.starts_with("notify:") && c.contains(text))
}

/// The dawn park ends the run and the plan's own shutdown still runs:
/// guiding stopped, the mount left parked rather than sent home from the park
/// position, and the camera warmed. Every step is told to the operator.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_park_still_runs_the_plans_shutdown_steps() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let plan = night_plan(node("home", "Home mount", NodeType::HomeMount));
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    let park = calls.iter().position(|c| c == "mount_park:mount-1");
    let warm = calls
        .iter()
        .position(|c| c == "camera_set_cooler:cam-1:false");
    assert!(park.is_some(), "dawn must park; calls={calls:?}");
    assert!(
        warm.is_some_and(|w| w > park.unwrap()),
        "the plan's Warm camera must run after the park; calls={calls:?}"
    );
    assert_eq!(
        calls.iter().filter(|c| *c == "guider_stop").count(),
        1,
        "guiding is stopped once, by the park; calls={calls:?}"
    );
    assert!(
        !calls.iter().any(|c| c.starts_with("mount_find_home")),
        "a parked mount is not sent home; calls={calls:?}"
    );
    assert!(notified(&calls, "Home mount: not run"), "calls={calls:?}");
    assert!(notified(&calls, "Warm camera: done"), "calls={calls:?}");
}

/// Nothing a checkpoint says turns the run's triggers off. A checkpoint
/// written by an older build, or edited by hand, with `"triggers_enabled":
/// false` resumes a run that still parks at dawn.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_checkpoint_that_says_triggers_are_off_still_parks_at_dawn() {
    let dir = std::env::temp_dir().join(format!(
        "skotiq_triggers_off_checkpoint_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let mut checkpoint = crate::checkpoint::SessionCheckpoint::new(night_plan(node(
        "home",
        "Home mount",
        NodeType::HomeMount,
    )));
    checkpoint.executor_state = super::ExecutorState::Running;
    checkpoint.is_active = true;
    checkpoint.camera_id = Some("cam-1".to_string());
    checkpoint.mount_id = Some("mount-1".to_string());
    let mut file = serde_json::to_value(&checkpoint).unwrap();
    file["trigger_state"] = serde_json::json!({ "triggers_enabled": false });
    std::fs::write(
        dir.join("skotiq_session.checkpoint"),
        serde_json::to_string(&file).unwrap(),
    )
    .unwrap();

    let ops = Arc::new(ScriptedDeviceOps::new());
    ops.cooler_idle.store(true, Ordering::SeqCst);
    let mut executor = super::SequenceExecutor::new();
    executor.set_checkpoint_dir(&dir);
    executor.set_device_ops(ops.clone() as SharedDeviceOps);
    executor
        .resume_from_checkpoint()
        .await
        .expect("the checkpoint resumes");
    executor.start().await.expect("executor starts");
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;
    let _ = std::fs::remove_dir_all(&dir);

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "dawn must park the resumed run; calls={calls:?}"
    );
}

/// A stop that arrives while dawn is putting the rig away is a request: the
/// executor shared behind a lock is free again at once and reads `Stopping`,
/// the plan's Warm camera is not cut short, and the stop is confirmed when it
/// is done.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stop_during_the_dawn_shutdown_does_not_hold_the_executor() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut plan = night_plan(node("park", "Park mount", NodeType::Park));
    // One ten-second ramp step from the camera's -10 C.
    let warm = plan.nodes.iter_mut().find(|n| n.id == "warm").unwrap();
    warm.node_type = NodeType::WarmCamera(WarmConfig {
        target_temp: Some(-9.7),
        ..WarmConfig::default()
    });
    let executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    // A cooler at work: Warm camera ramps instead of switching off.
    ops.cooler_idle.store(false, Ordering::SeqCst);
    wait_for_monitor(&ops).await;
    bring_dawn_near(&executor).await;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
    while !notified(&ops.calls(), "running the plan's shutdown steps") {
        assert!(tokio::time::Instant::now() < deadline, "dawn never fired");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    let executor = tokio::sync::RwLock::new(executor);
    let stopping = executor
        .write()
        .await
        .request_stop(super::StopOrigin::Operator)
        .await;
    let a_second_stop = executor
        .write()
        .await
        .request_stop(super::StopOrigin::Operator)
        .await;
    let read = tokio::time::timeout(Duration::from_secs(1), executor.read())
        .await
        .expect("the executor answers while the run stops");
    assert_eq!(read.get_state().await, super::ExecutorState::Stopping);
    drop(read);

    let mut stopping = Box::pin(stopping.finished());
    assert!(
        tokio::time::timeout(Duration::from_millis(500), &mut stopping)
            .await
            .is_err(),
        "the stop must not cut the plan's Warm camera short"
    );
    // The ramp is one ten-second step.
    tokio::time::timeout(Duration::from_secs(30), stopping)
        .await
        .unwrap_or_else(|_| {
            panic!(
                "the stop is confirmed once the shutdown steps end; calls={:?}",
                ops.calls()
            )
        })
        .expect("the run ended cleanly");
    tokio::time::timeout(Duration::from_secs(1), a_second_stop.finished())
        .await
        .expect("every stop request sees the same end")
        .expect("the run ended cleanly");

    let executor = executor.into_inner();
    assert_eq!(executor.get_state().await, super::ExecutorState::Cancelled);
    let calls = ops.calls();
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "the camera was warmed and switched off; calls={calls:?}"
    );
}

/// One target: Start Guiding when `start_guiding`, then a long wait.
fn guided_plan(start_guiding: bool) -> SequenceDefinition {
    let mut steps = Vec::new();
    if start_guiding {
        steps.push(node(
            "guide",
            "Start Guiding",
            NodeType::StartGuiding(crate::StartGuidingConfig {
                settle_timeout: 10.0,
                validate_calibration: false,
                ..Default::default()
            }),
        ));
    }
    steps.push(node(
        "imaging",
        "Imaging",
        NodeType::Delay(DelayConfig { seconds: 600.0 }),
    ));
    let mut root = node(
        "root",
        "Night",
        NodeType::Loop(LoopConfig {
            iterations: Some(1),
            condition: LoopCondition::Count,
            ..Default::default()
        }),
    );
    root.children = steps.iter().map(|n| n.id.clone()).collect();
    let mut sequence = SequenceDefinition::new("Night".into());
    sequence.root_node_id = Some("root".into());
    sequence.nodes = std::iter::once(root).chain(steps).collect();
    sequence
}

fn drain_decisions(rx: &mut crate::decision::DecisionReceiver) -> Vec<crate::DecisionEvent> {
    let mut decisions = Vec::new();
    while let Ok(decision) = rx.try_recv() {
        decisions.push(decision);
    }
    decisions
}

/// The dawn park's trigger row says the trigger parked the mount and ended
/// the run, and the run's cancellation row says only that it ended.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_dawn_park_records_the_trigger_that_stopped_the_run() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let plan = night_plan(node("park", "Park mount", NodeType::Park));
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    let mut decisions = executor.handle().subscribe_decisions();
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled);
    let stops: Vec<_> = drain_decisions(&mut decisions)
        .into_iter()
        .filter_map(|d| d.stop)
        .collect();
    assert!(
        stops.contains(&crate::RunStop::Trigger {
            trigger_id: "dawn_approaching".to_string(),
            trigger_name: "Dawn Approaching".to_string(),
        }),
        "stops={stops:?}"
    );
    assert!(
        stops.contains(&crate::RunStop::Cancelled),
        "stops={stops:?}"
    );
}

/// A stop the system asked for names the part of the system, and the run's
/// end is a cancellation, not an error.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_system_stop_records_who_stopped_the_run() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let plan = night_plan(node("park", "Park mount", NodeType::Park));
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    let mut decisions = executor.handle().subscribe_decisions();
    let mut events = executor.handle().subscribe();
    wait_for_step(&executor, "imaging").await;

    executor
        .stop_with_origin(super::StopOrigin::System("disk-watchdog".to_string()))
        .await
        .expect("the run stops");
    tokio::time::sleep(Duration::from_millis(300)).await;

    let stops: Vec<_> = drain_decisions(&mut decisions)
        .into_iter()
        .filter_map(|d| d.stop)
        .collect();
    assert_eq!(
        stops,
        vec![
            crate::RunStop::System {
                origin: "disk-watchdog".to_string()
            },
            crate::RunStop::Cancelled,
        ]
    );
    let mut cancelled = false;
    let mut errors = Vec::new();
    while let Ok(event) = events.try_recv() {
        match event {
            super::ExecutorEvent::Cancelled => cancelled = true,
            super::ExecutorEvent::Error { message } => errors.push(message),
            _ => {}
        }
    }
    assert!(cancelled, "the run's end is a cancellation");
    assert!(
        !errors.iter().any(|e| e == "Sequence cancelled"),
        "errors={errors:?}"
    );
}

async fn wait_for_step(executor: &super::SequenceExecutor, id: &str) {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
    while executor.get_progress().current_node_id.as_deref() != Some(id) {
        assert!(tokio::time::Instant::now() < deadline, "{id} never ran");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

/// The operator's Stop ends the guiding the run started.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stopped_run_stops_the_guiding_it_started() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut executor = start_night(
        super::SequenceExecutor::new(),
        ops.clone(),
        guided_plan(true),
    )
    .await;
    wait_for_step(&executor, "imaging").await;
    let before = ops.calls().iter().filter(|c| *c == "guider_stop").count();

    executor.stop().await.expect("the run stops");

    let calls = ops.calls();
    assert_eq!(executor.get_state().await, super::ExecutorState::Cancelled);
    assert_eq!(
        calls.iter().filter(|c| *c == "guider_stop").count(),
        before + 1,
        "calls={calls:?}"
    );
    assert_eq!(
        executor.get_progress().message.as_deref(),
        Some("Cancelled: Night")
    );
}

/// A run that fails after it started guiding ends that guiding, as a Stop
/// does.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_failed_run_stops_the_guiding_it_started() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut plan = guided_plan(true);
    // A flip step outside any target has no target to flip for and fails.
    for n in &mut plan.nodes {
        if n.id == "imaging" {
            *n = flip_step();
            n.id = "imaging".into();
        }
    }
    let executor = super::SequenceExecutor::new();
    let mut events = executor.handle().subscribe();
    let executor = start_night(executor, ops.clone(), plan).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();

    assert_eq!(state, super::ExecutorState::Failed, "calls={calls:?}");
    // The run's surfaces say so, not only the host's log.
    let mut told = Vec::new();
    loop {
        match events.try_recv() {
            Ok(super::ExecutorEvent::RunEnding { note }) => told.push(note),
            Ok(_) | Err(tokio::sync::broadcast::error::TryRecvError::Lagged(_)) => {}
            Err(_) => break,
        }
    }
    assert_eq!(told, ["Guiding stopped because the run failed"]);
    let started = calls
        .iter()
        .position(|c| c == "guider_start")
        .expect("the run started guiding");
    assert!(
        calls[started..].iter().any(|c| c == "guider_stop"),
        "calls={calls:?}"
    );
    assert!(
        calls.iter().any(|c| c == "guider_stop_reason:run_failed"),
        "the guider says the run failed, not that it was stopped: calls={calls:?}"
    );
}

/// Guiding the operator started before the run is not the run's: a Stop
/// leaves it guiding and the run's verdict says so.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stopped_run_leaves_guiding_it_did_not_start_and_says_so() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let executor = super::SequenceExecutor::new();
    let mut events = executor.handle().subscribe();
    let mut executor = start_night(executor, ops.clone(), guided_plan(false)).await;
    wait_for_step(&executor, "imaging").await;

    executor.stop().await.expect("the run stops");
    let mut warned = false;
    loop {
        match events.try_recv() {
            Ok(
                super::ExecutorEvent::Warning { message }
                | super::ExecutorEvent::NoticedWarning { message, .. },
            ) => {
                warned |= message.contains("started outside this run");
            }
            Ok(_) | Err(tokio::sync::broadcast::error::TryRecvError::Lagged(_)) => {}
            Err(_) => break,
        }
    }
    assert!(warned, "the run's log says the guider is still guiding");

    let calls = ops.calls();
    assert!(!calls.iter().any(|c| c == "guider_stop"), "calls={calls:?}");
    assert_eq!(
        executor.get_progress().message.as_deref(),
        Some("Cancelled: Night. The guider is still guiding: it was started outside this run.")
    );
}

/// With Park before dawn off, the plan's own Park step is what puts the mount
/// away, and the operator is told so rather than that it may still track.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_without_parking_runs_the_plans_own_park_and_warm() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let executor = super::SequenceExecutor::new();
    let mut events = executor.handle().subscribe();
    executor
        .handle()
        .update_run_config(|config| config.park_policy = DAWN_OFF)
        .await
        .unwrap();
    let plan = night_plan(node("park", "Park mount", NodeType::Park));
    let mut executor = start_night(executor, ops.clone(), plan).await;
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;
    let (_, errors) = drain_fired_and_errors(&mut events);

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(calls.iter().any(|c| c == "guider_stop"), "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "the plan's Park step must run; calls={calls:?}"
    );
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "calls={calls:?}"
    );
    assert!(
        errors
            .iter()
            .any(|m| m.contains("plan's own shutdown steps")),
        "errors={errors:?}"
    );
}

/// A weather park ends the run, so the plan's end steps still run: the
/// camera is warmed, and the mount stays parked rather than sent home.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_weather_park_still_runs_the_plans_end_steps() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let plan = night_plan(node("home", "Home mount", NodeType::HomeMount));
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_monitor(&ops).await;

    executor.handle().update_weather_verdict(Some(true)).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    executor.stop().await.expect("the run stops");

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    let park = calls.iter().position(|c| c == "mount_park:mount-1");
    let warm = calls
        .iter()
        .position(|c| c == "camera_set_cooler:cam-1:false");
    assert!(park.is_some(), "calls={calls:?}");
    assert!(
        warm.is_some_and(|w| w > park.unwrap()),
        "the plan's Warm camera must run after the park; calls={calls:?}"
    );
    assert!(
        !calls.iter().any(|c| c.starts_with("mount_find_home")),
        "a parked mount is not sent home; calls={calls:?}"
    );
}

/// A stop the system asked for (a watchdog, a failed launch) is not the
/// operator's: the plan's end steps still run.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_system_stop_still_runs_the_plans_end_steps() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let plan = night_plan(node("park", "Park mount", NodeType::Park));
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_step(&executor, "imaging").await;

    executor
        .stop_with_origin(super::StopOrigin::System("disk-watchdog".to_string()))
        .await
        .expect("the run stops");
    let calls = ops.calls();
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "the plan parks; calls={calls:?}"
    );
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "calls={calls:?}"
    );
}

/// F41: the operator's Stop sometimes parked the mount and warmed the camera
/// and sometimes did not, depending on how the step in flight ended. After
/// the operator's explicit Stop the rig is theirs: no end step runs, however
/// the step in flight ended.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_operator_stop_never_runs_the_plans_end_steps() {
    let delay = node(
        "imaging",
        "Imaging",
        NodeType::Delay(DelayConfig { seconds: 600.0 }),
    );
    let exposure = node(
        "imaging",
        "Imaging",
        NodeType::TakeExposure(crate::ExposureConfig {
            duration_secs: 30.0,
            count: 20,
            save_to: Some(std::env::temp_dir().to_string_lossy().into_owned()),
            ..Default::default()
        }),
    );
    for (imaging, camera_fails) in [(delay, false), (exposure.clone(), false), (exposure, true)] {
        let ops = Arc::new(ScriptedDeviceOps::new());
        let mut plan = night_plan(node("park", "Park mount", NodeType::Park));
        let at = plan.nodes.iter().position(|n| n.id == "imaging").unwrap();
        plan.nodes[at] = imaging;
        if camera_fails {
            // The step is in its retry loop when the operator stops.
            ops.fail_next_exposures(&["USB read failed"; 20]);
        }
        let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
        wait_for_step(&executor, "imaging").await;
        tokio::time::sleep(Duration::from_millis(500)).await;
        executor.stop().await.expect("the run stops");
        let calls = ops.calls();
        assert!(
            !calls
                .iter()
                .any(|c| c.starts_with("mount_park") || c.starts_with("camera_set_cooler")),
            "camera_fails={camera_fails} calls={calls:?}"
        );
        assert!(
            !notified(&calls, "shutdown steps"),
            "camera_fails={camera_fails} calls={calls:?}"
        );
    }
}

/// The phone check: an exposure trigger set to Abort fired only after the
/// burst's last frame though every frame was over its limit, and the run then
/// ended "Completed" and was offered the end-of-night darks. The trigger acts
/// after the frame that crossed it, and the run it ends has failed, naming
/// the trigger. The plan's end steps still run, as for any failed run.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_abort_trigger_ends_the_run_failed_at_the_frame_that_crossed_it() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut plan = night_plan(node("park", "Park mount", NodeType::Park));
    let at = plan.nodes.iter().position(|n| n.id == "imaging").unwrap();
    plan.nodes[at] = node(
        "imaging",
        "Imaging",
        NodeType::TakeExposure(crate::ExposureConfig {
            duration_secs: 0.01,
            count: 3,
            save_to: Some(std::env::temp_dir().to_string_lossy().into_owned()),
            // Every simulated frame measures 1.5-3.0 px.
            triggers: vec![crate::ExposureTrigger {
                condition: crate::TriggerCondition::HfrAbove(1.0),
                action: crate::TriggerAction::Abort,
                debounce_secs: 0.0,
            }],
            ..Default::default()
        }),
    );
    let executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();

    assert_eq!(state, super::ExecutorState::Failed, "calls={calls:?}");
    assert_eq!(ops.saved_frames().len(), 1, "calls={calls:?}");
    let message = executor
        .get_progress()
        .message
        .expect("a failed run says why it ended");
    assert!(message.contains("HFR above 1.00 px"), "{message}");
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "calls={calls:?}"
    );
}

fn target_plan(end_when: crate::scheduling::TargetTrigger) -> SequenceDefinition {
    let config: crate::TargetHeaderConfig = serde_json::from_value(serde_json::json!({
        "target_name": "NGC0891",
        "ra_hours": 2.376,
        "dec_degrees": 42.35,
        "rotation": null,
        "priority": 0,
        "min_altitude": null,
        "max_altitude": null,
    }))
    .unwrap();
    let mut target = node(
        "target",
        "Target — NGC0891",
        NodeType::TargetHeader(crate::TargetHeaderConfig {
            end_when: Some(end_when),
            ..config
        }),
    );
    target.children = vec!["imaging".into()];
    let imaging = node(
        "imaging",
        "Imaging",
        NodeType::Delay(DelayConfig { seconds: 600.0 }),
    );
    let warm = node(
        "warm",
        "Warm camera",
        NodeType::WarmCamera(WarmConfig::default()),
    );
    let mut root = node(
        "root",
        "Night",
        NodeType::Loop(LoopConfig {
            iterations: Some(1),
            condition: LoopCondition::Count,
            ..Default::default()
        }),
    );
    root.children = vec!["target".into(), "warm".into()];
    let mut sequence = SequenceDefinition::new("Night".into());
    sequence.root_node_id = Some("root".into());
    sequence.nodes = vec![root, target, imaging, warm];
    sequence
}

/// A plan whose target stops at 06:00 owns its end, so
/// the Dawn Approaching trigger stood down, and the run was paused at 05:25.
/// Paused, the target's stop time is never reached, so the run sat paused and
/// tracking until a human came. A held run cannot reach its own end: dawn
/// ends the night, parks, and runs the plan's shutdown steps.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_ends_a_paused_plan_that_owns_its_end_time() {
    use crate::scheduling::TargetTrigger;
    let ops = Arc::new(ScriptedDeviceOps::new());
    let in_two_hours = chrono::Utc::now().timestamp() + 2 * 3600;
    let plan = target_plan(TargetTrigger::TimeAfter(in_two_hours));
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_monitor(&ops).await;
    executor.handle().pause_from(None).await.expect("pause");
    let paused = wait_for_state(&executor, Duration::from_secs(5), |s| {
        s == super::ExecutorState::Paused
    })
    .await;
    assert_eq!(paused, super::ExecutorState::Paused);

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "calls={calls:?}"
    );
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "the plan's Warm camera must run; calls={calls:?}"
    );
}

/// Running, the same plan keeps its own end: dawn does not cut it short.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_leaves_a_running_plan_that_owns_its_end_time() {
    use crate::scheduling::TargetTrigger;
    let ops = Arc::new(ScriptedDeviceOps::new());
    let in_two_hours = chrono::Utc::now().timestamp() + 2 * 3600;
    let plan = target_plan(TargetTrigger::TimeAfter(in_two_hours));
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    tokio::time::sleep(Duration::from_secs(3)).await;
    let state = executor.get_state().await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Running, "calls={calls:?}");
    assert!(
        !calls.iter().any(|c| c.starts_with("mount_park")),
        "calls={calls:?}"
    );
}

/// A plan that kept last night's absolute stop time images tonight: the time
/// is moved to tonight and the operator is told, instead of the target being
/// skipped and the camera warmed at dusk.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn last_nights_stop_time_is_rolled_to_tonight_and_the_target_images() {
    use crate::scheduling::TargetTrigger;
    let ops = Arc::new(ScriptedDeviceOps::new());
    let executor = super::SequenceExecutor::new();
    let mut events = executor.handle().subscribe();
    let yesterday_morning = chrono::Utc::now().timestamp() - 15 * 3600;
    let plan = target_plan(TargetTrigger::TimeAfter(yesterday_morning));
    let mut executor = start_night(executor, ops.clone(), plan).await;
    tokio::time::sleep(Duration::from_secs(2)).await;
    let state = executor.get_state().await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    let mut warnings = Vec::new();
    let mut skipped = false;
    while let Ok(event) = events.try_recv() {
        match event {
            super::ExecutorEvent::Warning { message }
            | super::ExecutorEvent::NoticedWarning { message, .. } => warnings.push(message),
            super::ExecutorEvent::TriggerFired { trigger_id, .. }
                if trigger_id == crate::node::logic::target_header::TARGET_END_WHEN_TRIGGER_ID =>
            {
                skipped = true
            }
            _ => {}
        }
    }
    assert_eq!(state, super::ExecutorState::Running, "calls={calls:?}");
    assert!(!skipped, "the target must not be skipped");
    assert!(
        warnings
            .iter()
            .any(|m| m.contains("earlier night") && m.contains("NGC0891")),
        "warnings={warnings:?}"
    );
    assert!(
        !calls.iter().any(|c| c.starts_with("camera_set_cooler")),
        "the camera must not be warmed at dusk; calls={calls:?}"
    );
}

/// A plan whose only target's end time passed earlier tonight refuses to
/// start with a clear message: no shutdown steps run and no 0-frame run is
/// recorded as completed.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_plan_with_nothing_left_to_image_refuses_to_start() {
    use crate::scheduling::TargetTrigger;
    let ops = Arc::new(ScriptedDeviceOps::new());
    ops.cooler_idle.store(true, Ordering::SeqCst);
    let mut executor = super::SequenceExecutor::new();
    executor.set_devices(crate::executor::AssignedDevices {
        camera_id: Some("cam-1".to_string()),
        mount_id: Some("mount-1".to_string()),
        ..Default::default()
    });
    executor.set_device_ops(ops.clone() as SharedDeviceOps);
    let an_hour_ago = chrono::Utc::now().timestamp() - 3600;
    executor
        .load_sequence(target_plan(TargetTrigger::TimeAfter(an_hour_ago)))
        .expect("sequence loads");
    let refusal = executor
        .start()
        .await
        .expect_err("start is refused")
        .to_string();
    assert!(refusal.contains("Nothing to image"), "{refusal}");
    assert_eq!(executor.get_state().await, super::ExecutorState::Idle);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(ops.calls().is_empty(), "calls={:?}", ops.calls());
}

/// A run that dawn ends in the middle of a guide-star recovery takes the
/// recovery with it: the status API stops reporting one, so no banner is left
/// on screen after the night.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_during_a_recovery_ends_the_recovery_with_the_run() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut executor = start_run_in_guide_star_recovery(ops.clone(), 30.0).await;
    assert!(executor.handle().current_recovery().is_some());

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let recovery = executor.handle().current_recovery();
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(recovery.is_none(), "recovery={recovery:?}");
}

/// With end-of-night calibration to follow, the plan's Warm Camera step is
/// deferred: the camera stays at its set-point for the darks.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_park_leaves_a_deferred_warm_up_to_calibration() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut plan = night_plan(node("home", "Home mount", NodeType::HomeMount));
    for n in &mut plan.nodes {
        if let NodeType::WarmCamera(config) = &mut n.node_type {
            config.defer_to_calibration = true;
        }
    }
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "calls={calls:?}"
    );
    assert!(
        !calls.iter().any(|c| c.starts_with("camera_set_cooler")),
        "the cooler must stay at its set-point; calls={calls:?}"
    );
    assert!(
        notified(&calls, "Warm camera: not run, end-of-night calibration"),
        "calls={calls:?}"
    );
}

const SITE: (f64, f64) = (45.0, -75.0);

/// A right ascension `hours` past the meridian at [`SITE`] now.
fn ra_past_meridian(hours: f64) -> f64 {
    let lst = crate::meridian::local_sidereal_time(
        crate::meridian::julian_day(&chrono::Utc::now()),
        SITE.1,
    );
    (lst - hours).rem_euclid(24.0)
}

fn target(id: &str, ra_hours: f64, children: Vec<String>) -> NodeDefinition {
    let config: crate::TargetHeaderConfig = serde_json::from_value(serde_json::json!({
        "target_name": "M34",
        "ra_hours": ra_hours,
        "dec_degrees": 42.75,
        "rotation": null,
        "priority": 0,
        "min_altitude": null,
        "max_altitude": null,
    }))
    .unwrap();
    let mut node = node(id, "M34", NodeType::TargetHeader(config));
    node.children = children;
    node
}

fn once(id: &str, name: &str, children: Vec<String>) -> NodeDefinition {
    let mut node = node(
        id,
        name,
        NodeType::Loop(LoopConfig {
            iterations: Some(1),
            condition: LoopCondition::Count,
            ..Default::default()
        }),
    );
    node.children = children;
    node
}

fn flip_step() -> NodeDefinition {
    node(
        "flip",
        "Meridian Flip",
        NodeType::MeridianFlip(crate::MeridianFlipConfig {
            pause_guiding: false,
            auto_center: false,
            refocus_after: false,
            resume_guiding: false,
            settle_time: 0.0,
            max_retries: 0,
            retry_delays_secs: Vec::new(),
            ..Default::default()
        }),
    )
}

fn weather_watcher() -> NodeDefinition {
    node(
        "weather",
        "Weather Safety",
        NodeType::Recovery(crate::RecoveryConfig {
            trigger: Some(crate::TriggerType::WeatherUnsafe),
            recovery_action: crate::RecoveryAction::ParkAndAbort,
            max_retries: 1,
        }),
    )
}

/// The Quick-Start wizard's plan: one target holding the Sequence (imaging,
/// Warm Camera, Park Mount) with the meridian flip and a watcher after it.
fn wizard_plan(imaging_secs: f64) -> SequenceDefinition {
    let mut sequence = SequenceDefinition::new("M34 Sequence".into());
    sequence.root_node_id = Some("m34".into());
    sequence.nodes = vec![
        target(
            "m34",
            ra_past_meridian(4.0),
            vec!["sequence".into(), "flip".into(), "weather".into()],
        ),
        once(
            "sequence",
            "Sequence",
            vec!["imaging".into(), "warm".into(), "park".into()],
        ),
        node(
            "imaging",
            "Imaging",
            NodeType::Delay(DelayConfig {
                seconds: imaging_secs,
            }),
        ),
        node(
            "warm",
            "Warm Camera",
            NodeType::WarmCamera(WarmConfig::default()),
        ),
        node("park", "Park Mount", NodeType::Park),
        flip_step(),
        weather_watcher(),
    ];
    sequence
}

/// The owner's plan: the target holds imaging and then the meridian flip;
/// Park mount and Warm camera follow at the root.
fn owners_plan(imaging_secs: f64) -> SequenceDefinition {
    let mut sequence = SequenceDefinition::new("Night".into());
    sequence.root_node_id = Some("root".into());
    sequence.nodes = vec![
        once(
            "root",
            "Night",
            vec!["target".into(), "park".into(), "warm".into()],
        ),
        target(
            "target",
            ra_past_meridian(4.0),
            vec!["imaging".into(), "flip".into()],
        ),
        node(
            "imaging",
            "Smart Exposure",
            NodeType::Delay(DelayConfig {
                seconds: imaging_secs,
            }),
        ),
        flip_step(),
        node("park", "Park mount", NodeType::Park),
        node(
            "warm",
            "Warm camera",
            NodeType::WarmCamera(WarmConfig::default()),
        ),
    ];
    sequence
}

fn rig_at_site() -> Arc<ScriptedDeviceOps> {
    let ops = Arc::new(ScriptedDeviceOps::new());
    *ops.observer_location.lock().unwrap() = Some(SITE);
    // Pier side follows the flip. The run's own trigger already flipped the
    // mount for this target, west of the meridian, so it is on pier East.
    ops.flip_on_slew.store(true, Ordering::SeqCst);
    ops.flipped.store(true, Ordering::SeqCst);
    ops
}

fn moved_after_park(calls: &[String]) -> Vec<String> {
    let Some(park) = calls.iter().position(|c| c == "mount_park:mount-1") else {
        return Vec::new();
    };
    calls[park..]
        .iter()
        .filter(|c| {
            c.starts_with("mount_slew")
                || c.ends_with(":true") && c.starts_with("mount_set_tracking")
        })
        .cloned()
        .collect()
}

/// The wizard placed its Meridian Flip after the Sequence, so it ran as a
/// step after Park Mount: tracking on, slews of the parked mount, and a run
/// that ended Failed with the mount unparked. The plan's park is final.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_flip_step_after_the_plans_park_leaves_the_mount_parked() {
    let ops = rig_at_site();
    let executor = start_night(
        super::SequenceExecutor::new(),
        ops.clone(),
        wizard_plan(0.5),
    )
    .await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();

    assert_eq!(state, super::ExecutorState::Completed, "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "calls={calls:?}"
    );
    assert_eq!(
        moved_after_park(&calls),
        Vec::<String>::new(),
        "calls={calls:?}"
    );
}

/// Dawn ends a wizard plan: its shutdown lives inside the target, behind the
/// watchers, and still runs (Warm Camera after the dawn park).
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_runs_the_shutdown_inside_a_wizard_plan() {
    let ops = rig_at_site();
    let mut executor = start_night(
        super::SequenceExecutor::new(),
        ops.clone(),
        wizard_plan(600.0),
    )
    .await;
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "calls={calls:?}"
    );
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "Warm Camera must run at dawn; calls={calls:?}"
    );
    assert_eq!(
        moved_after_park(&calls),
        Vec::<String>::new(),
        "calls={calls:?}"
    );
}

/// Smart Night ends its root with a weather watcher after Park mount. Dawn
/// still warms the camera.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn dawn_runs_the_shutdown_of_a_plan_that_ends_with_a_watcher() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut plan = night_plan(node("park", "Park mount", NodeType::Park));
    plan.nodes.push(weather_watcher());
    plan.nodes[0].children.push("weather".into());
    let mut executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "Warm camera must run at dawn; calls={calls:?}"
    );
}

/// The owner's plan at the end of its target: the trigger already flipped
/// the mount (pier East), so the flip step leaves it, and Park mount and Warm
/// camera run. The run completes.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_owners_plan_ends_its_target_without_a_second_flip() {
    let ops = rig_at_site();
    let executor = start_night(
        super::SequenceExecutor::new(),
        ops.clone(),
        owners_plan(0.5),
    )
    .await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();

    assert_eq!(state, super::ExecutorState::Completed, "calls={calls:?}");
    assert!(
        !calls.iter().any(|c| c.starts_with("mount_slew")),
        "calls={calls:?}"
    );
    let park = calls.iter().position(|c| c == "mount_park:mount-1");
    let warm = calls
        .iter()
        .position(|c| c == "camera_set_cooler:cam-1:false");
    assert!(
        park.is_some() && warm.is_some_and(|w| w > park.unwrap()),
        "calls={calls:?}"
    );
}

/// The owner's plan at dawn: parked, then Warm camera; the flip step never
/// runs on the parked mount.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_owners_plan_at_dawn_parks_and_warms() {
    let ops = rig_at_site();
    let mut executor = start_night(
        super::SequenceExecutor::new(),
        ops.clone(),
        owners_plan(600.0),
    )
    .await;
    wait_for_monitor(&ops).await;

    bring_dawn_near(&executor).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();
    let _ = executor.stop().await;

    assert_eq!(state, super::ExecutorState::Cancelled, "calls={calls:?}");
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "calls={calls:?}"
    );
    assert_eq!(
        moved_after_park(&calls),
        Vec::<String>::new(),
        "calls={calls:?}"
    );
}

/// A run that fails inside its imaging still runs the plan's shutdown:
/// guiding stopped, mount parked, camera warmed. The run stays Failed.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_failed_run_still_runs_the_plans_shutdown_steps() {
    let ops = Arc::new(ScriptedDeviceOps::new());
    let mut plan = night_plan(node("park", "Park mount", NodeType::Park));
    // A flip step outside any target has no target to flip for and fails.
    for n in &mut plan.nodes {
        if n.id == "imaging" {
            *n = flip_step();
            n.id = "imaging".into();
        }
    }
    let executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    let state = wait_until_finished(&executor).await;
    let calls = ops.calls();

    assert_eq!(state, super::ExecutorState::Failed, "calls={calls:?}");
    let park = calls.iter().position(|c| c == "mount_park:mount-1");
    let warm = calls
        .iter()
        .position(|c| c == "camera_set_cooler:cam-1:false");
    assert!(
        park.is_some(),
        "the plan's Park mount must run; calls={calls:?}"
    );
    assert!(
        warm.is_some_and(|w| w > park.unwrap()),
        "the plan's Warm camera must run; calls={calls:?}"
    );
    assert!(notified(&calls, "Warm camera: done"), "calls={calls:?}");
}

/// Skip step ends the step that is running and the run goes on: the next
/// step and the plan's shutdown still run.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn skip_step_skips_only_the_running_step() {
    let ops = rig_at_site();
    let mut plan = wizard_plan(600.0);
    // A second step after the long one, before the shutdown.
    plan.nodes.push(node(
        "second",
        "R",
        NodeType::Delay(DelayConfig { seconds: 0.2 }),
    ));
    for n in &mut plan.nodes {
        if n.id == "sequence" {
            n.children.insert(1, "second".into());
        }
    }
    let executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    wait_for_state(&executor, Duration::from_secs(5), |s| {
        s == super::ExecutorState::Running
    })
    .await;
    tokio::time::sleep(Duration::from_millis(500)).await;

    executor.handle().skip().await.expect("skip");
    let state = wait_until_finished(&executor).await;
    let progress = executor.get_progress();
    let calls = ops.calls();

    assert_eq!(state, super::ExecutorState::Completed, "calls={calls:?}");
    assert_eq!(
        progress.node_statuses.get("imaging"),
        Some(&crate::NodeStatus::Skipped)
    );
    assert_eq!(
        progress.node_statuses.get("second"),
        Some(&crate::NodeStatus::Success)
    );
    assert!(
        calls.iter().any(|c| c == "camera_set_cooler:cam-1:false"),
        "calls={calls:?}"
    );
    assert!(
        calls.iter().any(|c| c == "mount_park:mount-1"),
        "calls={calls:?}"
    );
}

/// A new run does not read the previous run's tracking as its own: the
/// mount the last run parked, unparked for this one and not yet tracking, is
/// not a lost track on the first poll.
#[test]
fn a_new_run_does_not_inherit_the_last_runs_tracking_baseline() {
    let mut state = crate::triggers::TriggerState::new();
    assert!(!super::monitoring::apply_mount_tracking_poll(
        &mut state, true
    ));
    state.telemetry.mount_is_tracking = Some(true);
    state.reset_for_new_run();
    assert!(
        !super::monitoring::apply_mount_tracking_poll(&mut state, false),
        "the first poll of a new run is not a loss"
    );
}

fn short_plan() -> SequenceDefinition {
    let step = node(
        "wait",
        "Wait",
        NodeType::Delay(DelayConfig { seconds: 0.1 }),
    );
    let mut root = node(
        "root",
        "Night",
        NodeType::Loop(LoopConfig {
            iterations: Some(1),
            condition: LoopCondition::Count,
            ..Default::default()
        }),
    );
    root.children = vec![step.id.clone()];
    let mut sequence = SequenceDefinition::new("Night".into());
    sequence.root_node_id = Some("root".into());
    sequence.nodes = vec![root, step];
    sequence
}

/// However the run ends (completed, guider still guiding, or failed), it
/// tells the guider its holds are over, after any stop it made.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn every_run_end_ends_the_runs_guiding_holds() {
    let assert_ended_last = |calls: Vec<String>| {
        let guider_calls: Vec<&String> =
            calls.iter().filter(|c| c.starts_with("guider_")).collect();
        assert_eq!(
            guider_calls.last().map(|c| c.as_str()),
            Some("guider_run_ended"),
            "calls={calls:?}"
        );
        assert_eq!(
            calls.iter().filter(|c| *c == "guider_run_ended").count(),
            1,
            "calls={calls:?}"
        );
        assert!(
            !calls.iter().any(|c| c == "guider_stop_reason:none"),
            "calls={calls:?}"
        );
    };

    let ops = Arc::new(ScriptedDeviceOps::new());
    ops.guiding.store(false, Ordering::SeqCst);
    let executor = start_night(super::SequenceExecutor::new(), ops.clone(), short_plan()).await;
    assert_eq!(
        wait_until_finished(&executor).await,
        super::ExecutorState::Completed
    );
    assert_ended_last(ops.calls());

    let ops = Arc::new(ScriptedDeviceOps::new());
    let executor = start_night(super::SequenceExecutor::new(), ops.clone(), short_plan()).await;
    assert_eq!(
        wait_until_finished(&executor).await,
        super::ExecutorState::Completed
    );
    assert_ended_last(ops.calls());

    let ops = Arc::new(ScriptedDeviceOps::new());
    ops.guiding.store(false, Ordering::SeqCst);
    let mut plan = night_plan(node("park", "Park mount", NodeType::Park));
    for n in &mut plan.nodes {
        if n.id == "imaging" {
            *n = flip_step();
            n.id = "imaging".into();
        }
    }
    let executor = start_night(super::SequenceExecutor::new(), ops.clone(), plan).await;
    assert_eq!(
        wait_until_finished(&executor).await,
        super::ExecutorState::Failed
    );
    assert_ended_last(ops.calls());
}
