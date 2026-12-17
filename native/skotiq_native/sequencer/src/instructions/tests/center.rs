//! Tests of the center instructions; the shared fixtures are in the parent module.

use super::*;

#[tokio::test(start_paused = true)]
async fn centering_waits_for_slew_startup_before_accepting_idle() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_mount_slewing_states(vec![false, false, true, true, false]),
    );
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.mount_id = Some("mount-1".to_string());

    wait_for_centering_correction_slew("mount-1", &ctx)
        .await
        .expect("slew should start after the driver's delayed status update and then finish");

    // Two idle reads in a row end the slew once it was seen moving.
    assert_eq!(
        ops.mount_slew_state_calls.load(Ordering::SeqCst),
        6,
        "the initial idle polls must not be mistaken for slew completion"
    );
}

/// A Center started while a Go to is still moving the mount (the Go to and
/// Center buttons) takes its first frame only once the mount has stopped: a
/// frame taken while it moves trails and the solve fails or misleads.
#[tokio::test(start_paused = true)]
async fn a_center_waits_for_a_slew_in_progress_before_its_first_frame() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_mount_slewing_states(vec![true, true, true, false])
            .with_scripted_mount_coordinates(0.712, 41.27),
    );
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.camera_id = Some("cam-1".to_string());
    ctx.run.rig.mount_id = Some("mount-1".to_string());
    ctx.target_ra = Some(0.712);
    ctx.target_dec = Some(41.27);
    let watch = {
        let ops = ops.clone();
        tokio::spawn(async move {
            while ops.camera_exposure_calls.load(Ordering::SeqCst) == 0 {
                sleep(Duration::from_millis(50)).await;
            }
            ops.mount_slew_state_calls.load(Ordering::SeqCst)
        })
    };
    let config = crate::CenterConfig {
        max_attempts: 1,
        exposure_duration: 0.01,
        ..Default::default()
    };

    let _ = execute_center(&config, &ctx, None).await;

    // The read that found it slewing, two more while it moves, then two
    // idle reads in a row.
    assert_eq!(
        watch.await.unwrap(),
        5,
        "the first frame waits until the mount reports it has stopped"
    );
}

/// With no plate solver installed a Center fails on its first frame with
/// that reason, instead of spending every attempt on frames it cannot solve.
#[tokio::test(start_paused = true)]
async fn a_center_without_a_plate_solver_fails_at_once_saying_so() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().without_plate_solver());
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.camera_id = Some("cam-1".to_string());
    ctx.run.rig.mount_id = Some("mount-1".to_string());
    ctx.target_ra = Some(0.712);
    ctx.target_dec = Some(41.27);
    let config = crate::CenterConfig {
        max_attempts: 3,
        exposure_duration: 0.01,
        ..Default::default()
    };

    let result = execute_center(&config, &ctx, None).await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 1);
    assert!(
        result
            .message
            .as_deref()
            .is_some_and(|m| m.contains("No plate solver")),
        "{:?}",
        result.message
    );
}

/// A correction without sync leaves the mount's model alone and offsets where
/// the mount is sent by the error the solve measured; with sync, the mount is
/// told where it points and sent to the target itself.
#[tokio::test(start_paused = true)]
async fn a_center_corrects_by_sync_or_by_offset_as_configured() {
    for sync_mount in [true, false] {
        let ops = Arc::new(
            ScriptedDomeRotatorOps::new()
                .with_off_target_solves(1)
                .with_mount_slewing_states(vec![false, true, false])
                .with_scripted_mount_coordinates(0.712, 41.27),
        );
        let mut ctx = ctx_with_ops(ops.clone()).await;
        ctx.run.rig.camera_id = Some("cam-1".to_string());
        ctx.run.rig.mount_id = Some("mount-1".to_string());
        ctx.target_ra = Some(0.712);
        ctx.target_dec = Some(41.27);
        let config = crate::CenterConfig {
            max_attempts: 2,
            exposure_duration: 0.01,
            sync_mount,
            ..Default::default()
        };

        let _ = execute_center(&config, &ctx, None).await;

        let (ra, dec) = ops.mount_slew_targets.lock().unwrap()[0];
        assert!((ra - 0.712).abs() < 1e-9);
        let expected_dec = if sync_mount { 41.27 } else { 41.26 };
        assert!(
            (dec - expected_dec).abs() < 1e-9,
            "sync {sync_mount}: dec {dec}"
        );
        assert_eq!(
            ops.mount_sync_calls.load(Ordering::SeqCst),
            usize::from(sync_mount)
        );
    }
}

/// After a correction slew the next frame waits until the mount has come to
/// rest: a mount still swinging in after it reports the slew done would
/// trail the solve frame.
#[tokio::test(start_paused = true)]
async fn a_center_frame_waits_for_the_mount_to_settle_after_a_correction() {
    let swing = Duration::from_secs(20);
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_off_target_solves(1)
            .with_mount_slewing_states(vec![false, true, false])
            .with_scripted_mount_coordinates(0.712, 41.27)
            .with_swing_after_slew(swing),
    );
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.camera_id = Some("cam-1".to_string());
    ctx.run.rig.mount_id = Some("mount-1".to_string());
    ctx.target_ra = Some(0.712);
    ctx.target_dec = Some(41.27);
    let second_frame_after_slew = {
        let ops = ops.clone();
        tokio::spawn(async move {
            while ops.camera_exposure_calls.load(Ordering::SeqCst) < 2 {
                sleep(Duration::from_millis(50)).await;
            }
            let slewed = ops.last_slew_at.lock().unwrap().expect("a correction slew");
            slewed.elapsed()
        })
    };
    let config = crate::CenterConfig {
        max_attempts: 2,
        exposure_duration: 0.01,
        ..Default::default()
    };

    let _ = execute_center(&config, &ctx, None).await;

    let waited = second_frame_after_slew.await.unwrap();
    assert!(
        waited >= swing,
        "the second frame came {waited:?} after the correction slew, while the mount still swung"
    );
}

#[test]
fn an_offset_correction_wraps_right_ascension_and_keeps_dec_on_the_sphere() {
    let (ra, dec) = offset_by_pointing_error((23.99, 89.99), (23.99, 89.99), (0.01, 89.98));
    assert!((ra - 23.97).abs() < 1e-9, "ra {ra}");
    assert!((dec - 90.0).abs() < 1e-9, "dec {dec}");
}

/// What a Center node did with a sky that would not solve.
struct CenterNodeRun {
    status: NodeStatus,
    warnings: Vec<String>,
    decisions: Vec<String>,
}

async fn center_node_on_cloud(stop_on_quality_problems: bool) -> CenterNodeRun {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_plate_solve_failing());
    let mut context = crate::node::context::ExecutionContext::new_for_test("center".to_string());
    context.run.device_ops = ops;
    context.run.rig.camera_id = Some("cam-1".to_string());
    context.run.rig.mount_id = Some("mount-1".to_string());
    context.target_name = Some("M31".to_string());
    context.target_ra = Some(0.712);
    context.target_dec = Some(41.27);
    let state = crate::triggers::TriggerState::new();
    state
        .run_config
        .edit(|config| config.stop_on_quality_problems = stop_on_quality_problems);
    context.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));
    let (event_tx, mut events) = tokio::sync::broadcast::channel(64);
    context.run.event_tx = Some(event_tx);
    let (decision_tx, mut decision_rx) = tokio::sync::broadcast::channel(64);
    context.run.decision_tx = Some(decision_tx);
    let config = crate::CenterConfig {
        max_attempts: 2,
        exposure_duration: 0.01,
        ..Default::default()
    };

    let status = crate::node::runtime::run_instruction(
        "center",
        &crate::NodeType::CenterTarget(config),
        &mut context,
    )
    .await;

    let mut warnings = Vec::new();
    while let Ok(event) = events.try_recv() {
        if let crate::executor::ExecutorEvent::Warning { message }
        | crate::executor::ExecutorEvent::NoticedWarning { message, .. } = event
        {
            warnings.push(message);
        }
    }
    let mut decisions = Vec::new();
    while let Ok(decision) = decision_rx.try_recv() {
        decisions.push(decision.summary);
    }
    CenterNodeRun {
        status,
        warnings,
        decisions,
    }
}

/// A Center that could not solve (cloud, a sparse field, a solver that could
/// not cope) failed its node, and the failure ended the target and the night.
/// Owner decision 2026-10-06: only a risk to the hardware stops a run by
/// itself. The mount was slewed to the target; the run goes on from there.
#[tokio::test(start_paused = true)]
async fn a_center_that_does_not_converge_notifies_and_the_run_goes_on() {
    let run = center_node_on_cloud(false).await;
    assert_eq!(
        run.status,
        NodeStatus::Skipped,
        "Skipped lets the target's container step past it; Failure ends the target"
    );
    assert_eq!(
        run.decisions,
        vec![crate::executor::QUALITY_PROBLEM_CONTINUED_SUMMARY]
    );
    assert!(
        run.warnings
            .iter()
            .any(|w| w.contains("Failed to center") && w.contains("The run continues")),
        "{:?}",
        run.warnings
    );

    let run = center_node_on_cloud(true).await;
    assert_eq!(
        run.status,
        NodeStatus::Failure,
        "the operator asked for the stop"
    );
    assert!(run.decisions.is_empty(), "{:?}", run.decisions);
}

/// What the run's status line and the app read from a Center node: the
/// attempt whose frame is being taken or corrected with the distance its solve
/// measured from the target, attempt 0 while the step starts, and the final
/// distance once it has centered.
#[tokio::test(start_paused = true)]
async fn a_center_node_reports_the_attempt_it_is_on() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_off_target_solves(1)
            .with_mount_slewing_states(vec![false, true, false]),
    );
    let mut context = crate::node::context::ExecutionContext::new_for_test("center".to_string());
    context.run.device_ops = ops;
    context.run.rig.camera_id = Some("cam-1".to_string());
    context.run.rig.mount_id = Some("mount-1".to_string());
    context.target_ra = Some(0.712);
    context.target_dec = Some(41.27);
    let lines = Arc::new(std::sync::Mutex::new(Vec::new()));
    let solves = Arc::new(std::sync::Mutex::new(Vec::new()));
    let sink = lines.clone();
    let solve_sink = solves.clone();
    context.progress_callback = Some(Arc::new(move |update: crate::node::ProgressUpdate| {
        if let Some(crate::node::ProgressDetail::Center {
            attempt,
            solved_ra_hours: Some(ra),
            solved_dec_degrees: Some(dec),
            ..
        }) = update.detail
        {
            solve_sink.lock().unwrap().push((attempt, ra, dec));
        }
        sink.lock()
            .unwrap()
            .push(update.legacy_message().expect("a progress line"));
    }));
    let config = crate::CenterConfig {
        max_attempts: 2,
        exposure_duration: 0.01,
        ..Default::default()
    };

    let status = crate::node::runtime::run_instruction(
        "center",
        &crate::NodeType::CenterTarget(config),
        &mut context,
    )
    .await;

    assert_eq!(status, NodeStatus::Success);
    assert_eq!(
        *lines.lock().unwrap(),
        vec![
            "Center: attempt 0/2 (0%)",
            "Center: attempt 1/2 (0%)",
            "Center: attempt 1/2 sep 36.0\" (25%)",
            "Center: attempt 1/2 sep 36.0\" (38%)",
            "Center: attempt 2/2 (50%)",
            "Center: attempt 2/2 sep 0.0\" (75%)",
            "Center: sep 0.0\" (95%)",
            "Center: sep 0.0\" (100%)",
        ]
    );
    let solves = solves.lock().unwrap();
    assert_eq!(
        solves
            .iter()
            .map(|(attempt, _, _)| *attempt)
            .collect::<Vec<_>>(),
        vec![1, 2],
        "each attempt's solve says where the frame solved, once"
    );
    assert!((solves[1].1 - 0.712).abs() < 1e-6 && (solves[1].2 - 41.27).abs() < 1e-6);
}

/// "Center where the mount points" takes the mount's read-back, which is of
/// date, and centers on it in J2000: the solves it is compared with and the
/// slew path both speak J2000.
#[tokio::test(start_paused = true)]
async fn centering_on_the_mount_position_centers_on_it_in_j2000() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_scripted_mount_coordinates(10.0, 50.0)
            .with_readback_to_j2000_offset(-0.02, -0.1),
    );
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.mount_id = Some("mount-1".to_string());
    let config = CenterConfig {
        use_target_coords: false,
        custom_ra: None,
        custom_dec: None,
        max_attempts: 1,
        exposure_duration: 0.01,
        ..CenterConfig::default()
    };

    execute_center(&config, &ctx, None).await;

    // The solve is checked against the target it is handed as a hint.
    let hints = ops.plate_solve_hints.lock().unwrap().clone();
    let (ra_deg, dec) = *hints.first().expect("centering solves a frame");
    let (ra_deg, dec) = (ra_deg.unwrap(), dec.unwrap());
    assert!(
        (ra_deg - 9.98 * 15.0).abs() < 1e-9 && (dec - 49.9).abs() < 1e-9,
        "centered on ({ra_deg}, {dec}), not the J2000 place of the mount's position"
    );
}

/// Live 2026-11-17: every centering of the IC 405 run ended about 6" off after
/// five attempts against the fixed 5". The Center step takes the operator's
/// Settings > Plate solving > Centering tolerance as it starts, and a failure
/// names that setting.
#[tokio::test(start_paused = true)]
async fn a_center_step_takes_the_centering_tolerance_setting() {
    let executor = crate::executor::SequenceExecutor::new();
    let mut outcomes = Vec::new();
    for tolerance in [5.0, 7.0] {
        executor
            .handle()
            .update_run_config(|config| config.centering_tolerance_arcsec = tolerance)
            .await
            .expect("the settings apply");
        let ops = Arc::new(
            ScriptedDomeRotatorOps::new()
                .with_every_solve_off_by_arcsec(6.0)
                // The first correction's slew, the six reads of the settle
                // after it, then the second correction's slew.
                .with_mount_slewing_states(
                    [
                        vec![false, true, false, false, false],
                        vec![false; 6],
                        vec![true, false],
                    ]
                    .concat(),
                )
                .with_scripted_mount_coordinates(0.712, 41.27),
        );
        let mut ctx = ctx_with_ops(ops.clone()).await;
        ctx.run.settings = Some(executor.run_config_store());
        ctx.run.rig.camera_id = Some("cam-1".to_string());
        ctx.run.rig.mount_id = Some("mount-1".to_string());
        ctx.target_ra = Some(0.712);
        ctx.target_dec = Some(41.27);
        let config = crate::CenterConfig {
            max_attempts: 2,
            exposure_duration: 0.01,
            ..Default::default()
        };
        outcomes.push(execute_center(&config, &ctx, None).await);
    }

    assert_eq!(outcomes[0].status, NodeStatus::Failure);
    assert_eq!(
        outcomes[0].message.as_deref(),
        Some(
            "Failed to center within 5.0\" after 2 attempts, 2 of which solved \
             (tolerance: Settings > Plate solving > Centering tolerance)"
        )
    );
    assert_eq!(
        outcomes[1].status,
        NodeStatus::Success,
        "{:?}",
        outcomes[1].message
    );
}

/// A run's own recenter (mount fault, weather hold, drift trigger): three
/// attempts of 5 s frames at the operator's tolerance, syncing.
#[test]
fn a_runs_own_recenter() {
    let config = RunShared::new(Arc::new(NullDeviceOps)).recenter_config();
    assert!(config.use_target_coords);
    assert_eq!((config.custom_ra, config.custom_dec), (None, None));
    assert_eq!(config.accuracy_arcsec, None);
    assert_eq!(config.max_attempts, 3);
    assert_eq!(config.exposure_duration, 5.0);
    assert_eq!(config.filter, None);
    assert!(config.sync_mount);
}

/// How each centering judges and corrects the pointing.
#[test]
fn the_centering_policies() {
    let setting = 5.0;
    let table = [
        (
            "Center step (defaults)",
            CenterPolicy::for_step(&crate::CenterConfig::default(), setting),
            CenterPolicy {
                tolerance_arcsec: 5.0,
                max_attempts: 5,
                sync_mount: true,
            },
        ),
        (
            "Center step with its own accuracy, no sync",
            CenterPolicy::for_step(
                &crate::CenterConfig {
                    accuracy_arcsec: Some(3600.0),
                    max_attempts: 1,
                    sync_mount: false,
                    ..Default::default()
                },
                setting,
            ),
            CenterPolicy {
                tolerance_arcsec: 3600.0,
                max_attempts: 1,
                sync_mount: false,
            },
        ),
        (
            "run recenter",
            CenterPolicy::for_step(&crate::CenterConfig::run_recenter(true), setting),
            CenterPolicy {
                tolerance_arcsec: 5.0,
                max_attempts: 3,
                sync_mount: true,
            },
        ),
        (
            "post-flip centering, outside a run",
            crate::meridian_flip_executor::MeridianFlipExecutor::centering_policy(
                &crate::instructions::RunShared::new(Arc::new(NullDeviceOps)),
            ),
            CenterPolicy {
                tolerance_arcsec: 5.0,
                max_attempts: 3,
                sync_mount: true,
            },
        ),
    ];
    for (site, actual, expected) in table {
        assert_eq!(actual, expected, "{site}");
    }
    let at_five = CenterPolicy::for_step(&crate::CenterConfig::default(), 5.0);
    assert!(at_five.is_centered(5.0));
    assert!(!at_five.is_centered(5.01));
}

/// The pointing error's components and its angle on the sky.
#[test]
fn the_pointing_error() {
    let error = pointing_error((10.0, 45.0), (150.0 + 20.0 / 3600.0, 45.0 + 10.0 / 3600.0));
    let flat = (error.ra_arcsec.powi(2) + error.dec_arcsec.powi(2)).sqrt();
    assert!((flat - error.total_arcsec).abs() < 0.01);
    assert!((error.ra_arcsec - 20.0 * 45f64.to_radians().cos()).abs() < 1e-6);
    assert!((error.dec_arcsec - 10.0).abs() < 1e-6);
}
