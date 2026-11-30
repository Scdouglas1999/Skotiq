//! Tests of the expose instructions; the shared fixtures are in the parent module.

use super::*;

/// Pause must stop a burst mid-flight. The node tree only checks `is_paused`
/// between instructions and a burst is N frames inside ONE instruction, so
/// without an in-burst check a Pause pressed during frame 2 of a 3x8s Take
/// Exposures shows a PAUSED badge and "Paused 33%" while the log goes
/// `Pausing sequence execution` -> `Capturing frame 3/3 (8.0s)` and the run
/// records `status=completed, framesCaptured=3` with Resume never pressed.
#[tokio::test]
async fn pause_stops_the_burst_before_the_next_frame_starts() {
    let paused = Arc::new(AtomicBool::new(false));
    let ops = Arc::new(ScriptedDomeRotatorOps::new().pausing_after_first_exposure(paused.clone()));
    let dir = std::env::temp_dir().join(format!("sk-pause-burst-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");

    let mut ec = crate::node::context::ExecutionContext::new_for_test("pause-node".to_string());
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.save_path = Some(dir.clone());
    ec.is_paused = paused.clone();
    let ctx = ec.to_instruction_context("pause-node").await;
    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    // Calibration frames so the burst is not daylight-gated or graded.
    let config = ExposureConfig {
        count: 3,
        duration_secs: 0.0,
        frame_type: crate::FrameType::Dark,
        ..ExposureConfig::default()
    };

    let burst = std::pin::pin!(execute_exposure(
        &config,
        &ctx,
        frame_namer_for(&ctx, &config),
        &control,
        |_, _, _| {}
    ));
    let mut burst = burst;

    let held = tokio::time::timeout(Duration::from_millis(400), &mut burst).await;
    assert!(
        held.is_err(),
        "the burst must still be holding while the operator has it paused"
    );
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        1,
        "no NEW exposure may start while paused — the operator pauses to \
             stand in front of the telescope"
    );

    paused.store(false, Ordering::SeqCst);
    let result = tokio::time::timeout(Duration::from_secs(10), burst)
        .await
        .expect("resume must let the burst finish")
        .result;

    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(result.status, NodeStatus::Success);
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        3,
        "Resume must complete the remaining frames"
    );
}

#[tokio::test]
async fn dropped_exposure_instruction_aborts_camera() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_hanging_camera());
    let ctx = ctx_with_ops(ops.clone()).await;
    let config = ExposureConfig {
        duration_secs: 60.0,
        count: 1,
        ..ExposureConfig::default()
    };

    let task = tokio::spawn(async move { expose_burst(&config, &ctx, |_, _, _| {}).await });
    while ops.camera_exposure_calls.load(Ordering::SeqCst) == 0 {
        tokio::task::yield_now().await;
    }
    task.abort();
    let _ = task.await;
    for _ in 0..20 {
        if ops.camera_abort_calls.load(Ordering::SeqCst) > 0 {
            break;
        }
        tokio::task::yield_now().await;
    }

    assert_eq!(
        ops.camera_abort_calls.load(Ordering::SeqCst),
        1,
        "dropping the instruction future must abort the physical exposure"
    );
}

#[tokio::test]
async fn requested_filter_without_wheel_fails_before_capture() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.filterwheel_id = None;
    let config = ExposureConfig {
        duration_secs: 0.01,
        count: 1,
        filter: Some("Ha".to_string()),
        ..ExposureConfig::default()
    };

    let result = expose_burst(&config, &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert!(
        result
            .message
            .as_deref()
            .is_some_and(|message| message.contains("no filter wheel")),
        "missing hardware must be surfaced instead of capturing mislabeled data"
    );
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        0,
        "capture must not start when its requested filter cannot be applied"
    );
}

// Device arbitration between a trigger action and the capture loop.

/// While a trigger action holds the imaging train, the capture loop must not
/// touch the filter wheel — not the camera, and not the wheel either.
#[tokio::test]
async fn the_capture_loop_does_not_move_the_wheel_under_a_trigger_claim() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
    ctx.run.rig.filterwheel_id = Some("efw-1".to_string());
    let trigger_state = ctx
        .run
        .trigger_state
        .clone()
        .expect("expose_ctx wires a trigger state");

    // The trigger-fired autofocus takes the train and is part-way through its
    // own move to "L".
    let af_token = trigger_state
        .write()
        .await
        .imaging_train
        .try_claim("autofocus", 600.0)
        .expect("an idle imaging train must be claimable");

    let config = ExposureConfig {
        // Position 5 is SII on the owner's wheel — the slot that stranded the
        // autofocus move.
        filter_index: Some(5),
        filter: Some("SII".to_string()),
        ..one_light()
    };

    // Run the burst concurrently and give it room to reach the wheel if it is
    // going to.
    let burst_ctx = ctx;
    let burst = tokio::spawn(async move { expose_burst(&config, &burst_ctx, |_, _, _| {}).await });
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;

    assert!(
        ops.filter_moves.lock().unwrap().is_empty(),
        "the capture loop moved the wheel while autofocus held the imaging train; \
         that is the collision that stranded a 120 s filter move on a healthy wheel: {:?}",
        ops.filter_moves.lock().unwrap()
    );

    // Hand it back; the burst proceeds and takes the wheel.
    trigger_state.write().await.imaging_train.release(af_token);
    let _ = burst.await.expect("the burst task must not panic");
    assert_eq!(
        *ops.filter_moves.lock().unwrap(),
        vec![5],
        "and it moves the wheel as soon as the trigger action releases"
    );
}

/// And the reverse direction: while the capture loop holds the train for a
/// frame, a trigger action cannot take it.
#[tokio::test]
async fn a_trigger_action_cannot_take_the_train_mid_frame() {
    let mut state = crate::triggers::TriggerState::new();
    // A 180 s light, as on the owner's rig.
    let frame_token = state
        .imaging_train
        .try_claim("the next exposure", 180.0)
        .expect("an idle imaging train must be claimable");

    // The drift-recenter trigger wants a 5 s plate-solve frame.
    assert!(
        state.imaging_train.try_claim("recenter", 5.0).is_none(),
        "a recenter must not start a 5 s exposure on a camera mid-180 s frame"
    );
    let hold = state
        .imaging_train
        .hold()
        .expect("the capture loop still holds it");
    assert_eq!(hold.holder, "the next exposure");
    assert!(
        hold.expected_remaining_secs > 180.0,
        "the wait a trigger is told to expect comes from the 180 s frame in flight, \
         not from its own 5 s request plus a fixed margin: got {:.0}s",
        hold.expected_remaining_secs
    );

    state.imaging_train.release(frame_token);
    assert!(
        state.imaging_train.try_claim("recenter", 5.0).is_some(),
        "and the recenter runs the moment the frame is downloaded"
    );
}

/// Which frames of a burst a dither follows. Nothing counted dithers, so
/// dithering calibration bursts, dithering after the final frame, or never
/// dithering at all each passed the whole suite.
mod dither_cadence {
    use super::*;

    async fn dithers_for(frame_type: &str, count: u32, dither_every: u32) -> Vec<u32> {
        let ops = Arc::new(ScriptedDomeRotatorOps::new());
        let ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
        let config = ExposureConfig {
            duration_secs: 0.01,
            count,
            frame_type: crate::FrameType::from_name(frame_type).expect("a frame type"),
            dither_every: Some(dither_every),
            ..ExposureConfig::default()
        };
        let result = expose_burst(&config, &ctx, |_, _, _| {}).await;
        assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
        assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), count);
        let dithers = ops.dithers_after_frame.lock().unwrap().clone();
        dithers
    }

    #[tokio::test]
    async fn a_light_burst_dithers_every_nth_frame_but_not_after_the_last() {
        assert_eq!(dithers_for("Light", 4, 2).await, vec![2]);
        assert_eq!(dithers_for("Light", 5, 2).await, vec![2, 4]);
    }

    #[tokio::test]
    async fn a_calibration_burst_never_moves_the_mount() {
        assert!(dithers_for("Dark", 3, 1).await.is_empty());
        assert!(dithers_for("Flat", 3, 1).await.is_empty());
    }
}

/// Light frames are measured and graded; calibration frames are neither. The
/// grader itself is tested, but the default test double measures nothing, so
/// skipping the HFR, star-count or eccentricity measurement on LIGHT frames
/// (the calibration check inverted) left every test green: a cloudy or
/// defocused night would then be accepted frame after frame.
mod light_frame_grading {
    use super::*;

    /// Run one frame of `frame_type` with the given measurements and check,
    /// and return the grading verdict the frame event carried.
    async fn grade_one(
        frame_type: &str,
        metrics: (f64, usize, f64),
        check: crate::quality::ImageQualityCheck,
    ) -> Result<(), (crate::quality::RejectReason, Option<f64>, Option<u32>)> {
        let scratch = scratch_dir("light-grading");
        let ops = Arc::new(
            ScriptedDomeRotatorOps::new()
                .with_scripted_frame_metrics(metrics.0, metrics.1, metrics.2),
        );
        let (event_tx, mut event_rx) = tokio::sync::broadcast::channel(64);
        let mut ctx = saving_expose_ctx(ops.clone(), scratch.0.clone(), event_tx).await;
        let mut ts = crate::triggers::TriggerState::new();
        ts.set_max_sun_altitude_degrees(live_sun_alt() + 5.0);
        ctx.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
        let config = ExposureConfig {
            duration_secs: 0.01,
            count: 1,
            frame_type: crate::FrameType::from_name(frame_type).expect("a frame type"),
            quality_check: Some(check),
            ..ExposureConfig::default()
        };

        let result = expose_burst(&config, &ctx, |_, _, _| {}).await;
        assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);

        let mut verdict = None;
        while let Ok(event) = event_rx.try_recv() {
            if let crate::executor::ExecutorEvent::NodeProgress { detail, .. } = event {
                match *detail {
                    crate::node::ProgressDetail::FrameAccepted { .. } => verdict = Some(Ok(())),
                    crate::node::ProgressDetail::FrameRejected {
                        reason,
                        hfr,
                        star_count,
                        ..
                    } => verdict = Some(Err((reason, hfr, star_count))),
                    _ => {}
                }
            }
        }
        verdict.expect("a saved frame reports its grading verdict")
    }

    fn check(
        f: impl FnOnce(&mut crate::quality::ImageQualityCheck),
    ) -> crate::quality::ImageQualityCheck {
        let mut check = crate::quality::ImageQualityCheck::default();
        f(&mut check);
        check
    }

    #[tokio::test]
    async fn a_soft_light_frame_is_rejected_on_its_measured_hfr() {
        let (reason, hfr, _) = grade_one(
            "Light",
            (5.0, 60, 0.1),
            check(|c| c.hfr_threshold = Some(3.0)),
        )
        .await
        .expect_err("a 5 px frame against a 3 px limit must be rejected");
        assert_eq!(hfr, Some(5.0));
        assert!(
            matches!(reason, crate::quality::RejectReason::HfrAboveLimit { .. }),
            "{reason:?}"
        );
    }

    #[tokio::test]
    async fn a_clouded_light_frame_is_rejected_on_its_star_count() {
        let (_, _, stars) = grade_one(
            "Light",
            (2.0, 3, 0.1),
            check(|c| c.star_count_min = Some(20)),
        )
        .await
        .expect_err("3 stars against a floor of 20 must be rejected");
        assert_eq!(stars, Some(3));
    }

    #[tokio::test]
    async fn a_trailed_light_frame_is_rejected_on_its_eccentricity() {
        let (reason, _, _) = grade_one(
            "Light",
            (2.0, 60, 0.8),
            check(|c| c.eccentricity_threshold = Some(0.5)),
        )
        .await
        .expect_err("0.8 eccentricity against a 0.5 limit must be rejected");
        assert!(
            matches!(reason, crate::quality::RejectReason::Eccentricity { .. }),
            "{reason:?}"
        );
    }

    /// The burst counts its own rejected frames, which the node credits the
    /// target's budget by.
    #[tokio::test]
    async fn a_burst_reports_the_frames_of_it_the_grader_rejected() {
        let scratch = scratch_dir("burst-rejects");
        let ops = Arc::new(ScriptedDomeRotatorOps::new().with_scripted_frame_metrics(5.0, 60, 0.1));
        let (event_tx, _events) = tokio::sync::broadcast::channel(64);
        let mut ctx = saving_expose_ctx(ops, scratch.0.clone(), event_tx).await;
        let mut ts = crate::triggers::TriggerState::new();
        ts.set_max_sun_altitude_degrees(live_sun_alt() + 5.0);
        ctx.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
        ctx.run.grading.frames_rejected.store(7, Ordering::Relaxed);
        let config = ExposureConfig {
            duration_secs: 0.01,
            count: 3,
            frame_type: crate::FrameType::Light,
            quality_check: Some(check(|c| c.hfr_threshold = Some(3.0))),
            ..ExposureConfig::default()
        };

        let burst = execute_exposure(
            &config,
            &ctx,
            frame_namer_for(&ctx, &config),
            &BurstControl::default(),
            |_, _, _| {},
        )
        .await;

        assert_eq!(
            burst.result.status,
            NodeStatus::Success,
            "{:?}",
            burst.result.message
        );
        assert_eq!(burst.frames_rejected, 3);
        assert_eq!(ctx.run.grading.frames_rejected.load(Ordering::Relaxed), 10);
    }

    /// Ha stars are larger than L stars. Before Ha has frames of its own, an
    /// Ha frame is not judged against the HFR of the run's first L frames.
    #[tokio::test]
    async fn a_filter_is_not_graded_against_another_filters_first_frames() {
        let scratch = scratch_dir("first-frames-per-filter");
        let (event_tx, mut events) = tokio::sync::broadcast::channel(256);
        let l_ops =
            Arc::new(ScriptedDomeRotatorOps::new().with_scripted_frame_metrics(2.0, 60, 0.1));
        let mut ctx = saving_expose_ctx(l_ops, scratch.0.clone(), event_tx).await;
        let mut ts = crate::triggers::TriggerState::new();
        ts.set_max_sun_altitude_degrees(live_sun_alt() + 5.0);
        ctx.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
        let burst = |count| ExposureConfig {
            duration_secs: 0.01,
            count,
            frame_type: crate::FrameType::Light,
            quality_check: Some(check(|c| c.hfr_baseline_percent = Some(50.0))),
            ..ExposureConfig::default()
        };

        ctx.current_filter = Some("L".to_string());
        let l_frames = expose_burst(&burst(5), &ctx, |_, _, _| {}).await;
        assert_eq!(
            l_frames.status,
            NodeStatus::Success,
            "{:?}",
            l_frames.message
        );

        ctx.run.device_ops =
            Arc::new(ScriptedDomeRotatorOps::new().with_scripted_frame_metrics(3.5, 60, 0.1));
        ctx.current_filter = Some("Ha".to_string());
        let ha_frame = expose_burst(&burst(1), &ctx, |_, _, _| {}).await;
        assert_eq!(
            ha_frame.status,
            NodeStatus::Success,
            "{:?}",
            ha_frame.message
        );

        let mut rejected = Vec::new();
        while let Ok(event) = events.try_recv() {
            if let crate::executor::ExecutorEvent::NodeProgress { detail, .. } = event {
                if let crate::node::ProgressDetail::FrameRejected { reason, .. } = *detail {
                    rejected.push(reason);
                }
            }
        }
        assert_eq!(rejected, vec![]);
    }

    /// Live 2026-11-17: the operator loosened grading mid-run ("Run setting
    /// changed: default_quality_check") and the Smart Exposure step went on
    /// rejecting at its start-time 3.50 px limit for hours. A long step's
    /// frames are its units: the next frame grades with the new setting.
    #[tokio::test]
    async fn a_grading_change_during_a_burst_applies_from_its_next_frame() {
        let scratch = scratch_dir("midburst-grading");
        let paused = Arc::new(AtomicBool::new(false));
        let ops = Arc::new(
            ScriptedDomeRotatorOps::new()
                .with_scripted_frame_metrics(3.9, 60, 0.1)
                .pausing_after_first_exposure(paused.clone()),
        );
        let executor = crate::executor::SequenceExecutor::new();
        executor
            .handle()
            .update_run_config(|config| {
                config.default_quality_check = Some(check(|c| c.hfr_threshold = Some(3.5)))
            })
            .await
            .expect("the settings apply");
        let (event_tx, mut event_rx) = tokio::sync::broadcast::channel(64);
        let mut ec =
            crate::node::context::ExecutionContext::new_for_test("expose-node".to_string());
        ec.run.device_ops = ops.clone();
        ec.run.rig.camera_id = Some("cam-1".to_string());
        ec.run.rig.mount_id = Some("mount-1".to_string());
        ec.run.rig.save_path = Some(scratch.0.clone());
        ec.run.rig.latitude = Some(TEST_LAT);
        ec.run.rig.longitude = Some(TEST_LON);
        ec.run.event_tx = Some(event_tx);
        ec.run.settings = Some(executor.run_config_store());
        ec.run.take_settings();
        let mut ts = crate::triggers::TriggerState::new();
        ts.set_max_sun_altitude_degrees(live_sun_alt() + 5.0);
        ec.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
        ec.is_paused = paused.clone();
        let ctx = ec.to_instruction_context("expose-node").await;
        let control = BurstControl {
            frames_taken: 0,
            pause: ec.pause_gate(),
            status: None,
            after_frame: None,
        };
        let config = ExposureConfig {
            duration_secs: 0.01,
            count: 2,
            frame_type: crate::FrameType::Light,
            ..ExposureConfig::default()
        };

        let mut burst = std::pin::pin!(execute_exposure(
            &config,
            &ctx,
            frame_namer_for(&ctx, &config),
            &control,
            |_, _, _| {}
        ));
        // The burst holds before frame 2 (the operator's pause stands in for
        // the time between frames); the operator loosens grading meanwhile.
        assert!(
            tokio::time::timeout(Duration::from_millis(400), &mut burst)
                .await
                .is_err(),
            "the burst holds before its second frame"
        );
        executor
            .handle()
            .update_run_config(|config| {
                config.default_quality_check = Some(check(|c| c.hfr_threshold = Some(4.5)))
            })
            .await
            .expect("the settings apply");
        paused.store(false, Ordering::SeqCst);
        let burst = tokio::time::timeout(Duration::from_secs(10), burst)
            .await
            .expect("the burst finishes");
        assert_eq!(burst.result.status, NodeStatus::Success);

        let mut verdicts = Vec::new();
        while let Ok(event) = event_rx.try_recv() {
            if let crate::executor::ExecutorEvent::NodeProgress { detail, .. } = event {
                match *detail {
                    crate::node::ProgressDetail::FrameAccepted { .. } => verdicts.push(true),
                    crate::node::ProgressDetail::FrameRejected { .. } => verdicts.push(false),
                    _ => {}
                }
            }
        }
        assert_eq!(
            verdicts,
            vec![false, true],
            "frame 1 is graded at 3.5 px, frame 2 at the new 4.5 px"
        );
    }

    #[tokio::test]
    async fn a_dark_with_the_same_numbers_is_never_graded() {
        grade_one(
            "Dark",
            (5.0, 3, 0.8),
            check(|c| {
                c.hfr_threshold = Some(3.0);
                c.star_count_min = Some(20);
                c.eccentricity_threshold = Some(0.5);
            }),
        )
        .await
        .expect("a calibration frame has no stars to grade");
    }

    /// Accepted frames set the star-count baseline of their target and filter
    /// and a later frame that keeps too few of those stars is rejected.
    #[tokio::test]
    async fn a_frame_that_lost_most_of_the_baseline_stars_is_rejected() {
        let scratch = scratch_dir("star-count-baseline");
        let grading = check(|c| {
            c.star_count_min = Some(10);
            c.star_count_drop_percent = Some(crate::quality::DEFAULT_STAR_COUNT_DROP_PERCENT);
        });
        let run = |stars: usize, count: u32, baselines: crate::quality::StarCountBaselines| {
            let scratch = scratch.0.clone();
            let grading = grading.clone();
            async move {
                let ops = Arc::new(
                    ScriptedDomeRotatorOps::new().with_scripted_frame_metrics(2.5, stars, 0.4),
                );
                let (event_tx, mut event_rx) = tokio::sync::broadcast::channel(64);
                let mut ctx = saving_expose_ctx(ops, scratch, event_tx).await;
                ctx.run.grading.star_count_baselines = baselines;
                let mut ts = crate::triggers::TriggerState::new();
                ts.set_max_sun_altitude_degrees(live_sun_alt() + 5.0);
                ctx.run.trigger_state = Some(std::sync::Arc::new(tokio::sync::RwLock::new(ts)));
                let config = ExposureConfig {
                    duration_secs: 0.01,
                    count,
                    frame_type: crate::FrameType::Light,
                    quality_check: Some(grading),
                    ..ExposureConfig::default()
                };
                let result = expose_burst(&config, &ctx, |_, _, _| {}).await;
                assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
                let mut rejects = Vec::new();
                while let Ok(event) = event_rx.try_recv() {
                    if let crate::executor::ExecutorEvent::NodeProgress { detail, .. } = event {
                        if let crate::node::ProgressDetail::FrameRejected { reason, .. } = *detail {
                            rejects.push(reason);
                        }
                    }
                }
                rejects
            }
        };

        let baselines = crate::quality::StarCountBaselines::default();
        assert!(run(2000, 3, baselines.clone()).await.is_empty());
        let rejects = run(400, 1, baselines.clone()).await;
        assert_eq!(rejects.len(), 1, "{rejects:?}");
        assert!(
            rejects[0].to_string().starts_with("star count 400 is 20%"),
            "{rejects:?}"
        );
        assert!(run(1500, 1, baselines).await.is_empty());
    }
}

/// A dither between frames that does not settle is a judgment about guiding,
/// and the standalone Dither node already carried on through it. In a burst
/// it failed the burst, which ended the run (owner decision 2026-10-06: only a
/// risk to the hardware stops a run by itself).
mod in_burst_dither_failure {
    use super::*;

    struct Burst {
        result: InstructionResult,
        frames: u32,
        warnings: Vec<String>,
        decisions: Vec<String>,
    }

    async fn burst_with_failing_dither(stop_on_quality_problems: bool) -> Burst {
        let ops = Arc::new(
            ScriptedDomeRotatorOps::new().with_dither_failing("Settle timed out after 60s"),
        );
        let ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
        if let Some(state) = &ctx.run.trigger_state {
            state
                .write()
                .await
                .run_config
                .edit(|config| config.stop_on_quality_problems = stop_on_quality_problems);
        }
        let (event_tx, mut events) = tokio::sync::broadcast::channel(64);
        let (decision_tx, mut decision_rx) = tokio::sync::broadcast::channel(64);
        let mut ctx = ctx;
        ctx.run.event_tx = Some(event_tx);
        ctx.run.decision_tx = Some(decision_tx);
        let config = ExposureConfig {
            duration_secs: 0.01,
            count: 4,
            frame_type: crate::FrameType::Light,
            dither_every: Some(1),
            ..ExposureConfig::default()
        };
        let result = expose_burst(&config, &ctx, |_, _, _| {}).await;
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
        Burst {
            result,
            frames: ops.camera_exposure_calls.load(Ordering::SeqCst),
            warnings,
            decisions,
        }
    }

    #[tokio::test]
    async fn the_burst_keeps_imaging_and_the_operator_is_told_once() {
        let burst = burst_with_failing_dither(false).await;
        assert_eq!(
            burst.result.status,
            NodeStatus::Success,
            "{:?}",
            burst.result.message
        );
        assert_eq!(burst.frames, 4, "every frame of the burst is taken");
        assert_eq!(
            burst.decisions,
            vec![crate::executor::QUALITY_PROBLEM_CONTINUED_SUMMARY],
            "three failed dithers in a row are one notification"
        );
        assert!(
            burst
                .warnings
                .iter()
                .any(|w| w.contains("Settle timed out") && w.contains("The run continues")),
            "{:?}",
            burst.warnings
        );
    }

    #[tokio::test]
    async fn the_operator_who_asked_for_it_still_gets_the_stop() {
        let burst = burst_with_failing_dither(true).await;
        assert_eq!(burst.result.status, NodeStatus::Failure);
        assert_eq!(burst.frames, 1);
        assert!(burst.decisions.is_empty(), "{:?}", burst.decisions);
    }
}

/// After the guide-star recovery ran out the run images unguided (owner
/// decision 2026-10-06): a burst's dithers are skipped rather than sent to a
/// guider that is not guiding, each one a settle timeout and a notice.
#[tokio::test]
async fn a_burst_while_imaging_unguided_skips_its_dithers() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_dither_failing("Not guiding"));
    let ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
    if let Some(state) = &ctx.run.trigger_state {
        state.write().await.guiding.set_unguided(true);
    }
    let (decision_tx, mut decision_rx) = tokio::sync::broadcast::channel(64);
    let mut ctx = ctx;
    ctx.run.decision_tx = Some(decision_tx);
    let config = ExposureConfig {
        duration_secs: 0.01,
        count: 4,
        frame_type: crate::FrameType::Light,
        dither_every: Some(1),
        ..ExposureConfig::default()
    };

    let result = expose_burst(&config, &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 4);
    assert!(
        ops.dithers_after_frame.lock().unwrap().is_empty(),
        "{:?}",
        ops.dithers_after_frame.lock().unwrap()
    );
    assert!(
        decision_rx.try_recv().is_err(),
        "the operator was already told the run is unguided"
    );
}

/// A frame that ends with guiding stopped for a mount move (restarted before
/// the next frame) leaves a guider that cannot dither. The Dither node skips
/// it; a burst's dither-every asked the stopped guider, which failed and told
/// the operator about a guiding problem that was the run's own move.
#[tokio::test]
async fn a_burst_skips_its_dither_while_the_run_holds_the_guider_stopped() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_dither_failing("Not guiding"));
    let mut ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
    let (decision_tx, mut decision_rx) = tokio::sync::broadcast::channel(64);
    ctx.run.decision_tx = Some(decision_tx);
    let state = ctx.run.trigger_state.clone().expect("trigger state");
    let config = ExposureConfig {
        duration_secs: 0.01,
        count: 2,
        frame_type: crate::FrameType::Light,
        dither_every: Some(1),
        ..ExposureConfig::default()
    };

    let result = expose_burst(&config, &ctx, |frame, _, _| {
        if frame == 1 {
            state
                .try_write()
                .expect("nothing holds the trigger state between frames")
                .guiding
                .set_resume_pending(true);
        }
    })
    .await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 2);
    assert!(
        ops.dithers_after_frame.lock().unwrap().is_empty(),
        "{:?}",
        ops.dithers_after_frame.lock().unwrap()
    );
    assert!(
        decision_rx.try_recv().is_err(),
        "no guiding problem to report"
    );
}

/// While a burst's dither settles the guider reports why it is not guiding,
/// as it does for a Dither node, so the settle never reads as lost guiding.
#[tokio::test]
async fn a_burst_dither_tells_the_guider_it_is_settling_after_a_dither() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
    let config = ExposureConfig {
        duration_secs: 0.01,
        count: 2,
        frame_type: crate::FrameType::Light,
        dither_every: Some(1),
        ..ExposureConfig::default()
    };

    let result = expose_burst(&config, &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(*ops.dithers_after_frame.lock().unwrap(), vec![1]);
    assert_eq!(
        *ops.guider_stop_reasons.lock().unwrap(),
        vec![Some(crate::GuidingStopReason::DitherSettle)]
    );
    assert_eq!(
        *ops.guider_stop_reason.lock().unwrap(),
        None,
        "the settle's reason is withdrawn once the dither is done"
    );
}

/// A center or the operator that stops the guider while a dither settles
/// gives its own reason; the dither's end must not erase it, or the
/// stopped guider reads as a lost star.
#[tokio::test]
async fn a_stop_during_a_dither_keeps_its_reason_after_the_dither() {
    for reason in [
        crate::GuidingStopReason::MountMove,
        crate::GuidingStopReason::Operator,
    ] {
        let ops = Arc::new(ScriptedDomeRotatorOps::new().with_guider_stopped_during_dither(reason));
        let ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
        let config = ExposureConfig {
            duration_secs: 0.01,
            count: 2,
            frame_type: crate::FrameType::Light,
            dither_every: Some(1),
            ..ExposureConfig::default()
        };

        let result = expose_burst(&config, &ctx, |_, _, _| {}).await;

        assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
        assert_eq!(*ops.dithers_after_frame.lock().unwrap(), vec![1]);
        assert_eq!(
            *ops.guider_stop_reason.lock().unwrap(),
            Some(reason),
            "{reason:?} was erased by the dither's end"
        );
    }
}

/// A guider stop someone asked for while a dither settles (a center, the
/// operator) cuts the dither short. That is not a failed dither: it is not
/// reported as one and does not count toward the failure streak, for a
/// burst's dither-every and for a Dither step alike.
#[tokio::test]
async fn a_stop_someone_asked_for_during_a_dither_is_not_a_failed_dither() {
    for reason in [
        crate::GuidingStopReason::MountMove,
        crate::GuidingStopReason::Operator,
    ] {
        let ops = Arc::new(ScriptedDomeRotatorOps::new().with_guider_stopped_during_dither(reason));
        let mut ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
        let (decision_tx, mut decisions) = tokio::sync::broadcast::channel(64);
        ctx.run.decision_tx = Some(decision_tx);
        let config = ExposureConfig {
            duration_secs: 0.01,
            count: 2,
            frame_type: crate::FrameType::Light,
            dither_every: Some(1),
            ..ExposureConfig::default()
        };

        let result = expose_burst(&config, &ctx, |_, _, _| {}).await;
        assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);

        let dither = execute_dither(&crate::DitherConfig::default(), &ctx, None).await;
        let message = dither.message.clone().unwrap_or_default();
        assert!(
            !message.contains("Dither failed"),
            "{reason:?}: the Dither step reads as failed: {message}"
        );

        let state = ctx.run.trigger_state.as_ref().unwrap().read().await;
        assert_eq!(
            state.latches.consecutive_dither_failures, 0,
            "{reason:?} counted toward the dither failure streak"
        );
        assert!(
            decisions.try_recv().is_err(),
            "{reason:?}: the operator was told of a quality problem"
        );
    }
}

/// What counts as a dither is an open owner question, so each caller keeps
/// its own rule (see `DitherCounts`): a settle that runs out while the guider
/// holds the star counts for a Dither node and not for a burst.
mod settle_ran_out_with_the_star_held {
    use super::*;

    fn held_star_ops() -> Arc<ScriptedDomeRotatorOps> {
        Arc::new(
            ScriptedDomeRotatorOps::new()
                .with_guiding(true)
                .with_guider_rms(0.62)
                .with_dither_failing(crate::device_ops::DeviceError::Timeout(
                    "Dither did not settle: PHD2 settle failed (status 1): timed-out waiting \
                     for guider to settle"
                        .to_string(),
                )),
        )
    }

    struct Seen {
        dithers_counted: usize,
        decisions: usize,
    }

    async fn ctx_with_feeds(
        ops: Arc<ScriptedDomeRotatorOps>,
    ) -> (
        InstructionContext,
        tokio::sync::broadcast::Receiver<crate::executor::ExecutorEvent>,
        tokio::sync::broadcast::Receiver<crate::decision::DecisionEvent>,
    ) {
        let mut ctx = expose_ctx(ops, None, live_sun_alt() + 5.0).await;
        let (event_tx, events) = tokio::sync::broadcast::channel(64);
        let (decision_tx, decisions) = tokio::sync::broadcast::channel(64);
        ctx.run.event_tx = Some(event_tx);
        ctx.run.decision_tx = Some(decision_tx);
        (ctx, events, decisions)
    }

    fn seen(
        events: &mut tokio::sync::broadcast::Receiver<crate::executor::ExecutorEvent>,
        decisions: &mut tokio::sync::broadcast::Receiver<crate::decision::DecisionEvent>,
    ) -> Seen {
        let mut dithers_counted = 0;
        while let Ok(event) = events.try_recv() {
            if matches!(
                event,
                crate::executor::ExecutorEvent::DitherPerformed { .. }
            ) {
                dithers_counted += 1;
            }
        }
        let mut count = 0;
        while decisions.try_recv().is_ok() {
            count += 1;
        }
        Seen {
            dithers_counted,
            decisions: count,
        }
    }

    #[tokio::test]
    async fn a_dither_node_counts_it() {
        let (ctx, mut events, mut decisions) = ctx_with_feeds(held_star_ops()).await;
        let config = crate::DitherConfig {
            settle_pixels: 0.5,
            ..crate::DitherConfig::default()
        };

        let result = execute_dither(&config, &ctx, None).await;

        assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
        let seen = seen(&mut events, &mut decisions);
        assert_eq!(seen.dithers_counted, 1);
        assert_eq!(seen.decisions, 0);
    }

    #[tokio::test]
    async fn a_burst_does_not_count_it_and_tells_the_operator() {
        let ops = held_star_ops();
        let (ctx, mut events, mut decisions) = ctx_with_feeds(ops.clone()).await;
        let config = ExposureConfig {
            duration_secs: 0.01,
            count: 2,
            frame_type: crate::FrameType::Light,
            dither_every: Some(1),
            dither_settle_pixels: 0.5,
            ..ExposureConfig::default()
        };

        let result = expose_burst(&config, &ctx, |_, _, _| {}).await;

        assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
        assert_eq!(*ops.dithers_after_frame.lock().unwrap(), vec![1]);
        let seen = seen(&mut events, &mut decisions);
        assert_eq!(seen.dithers_counted, 0);
        assert_eq!(seen.decisions, 1, "one quality-problem notice");
    }
}

#[tokio::test(start_paused = true)]
async fn tracking_hold_blocks_pending_guide_restart_before_exposure() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ec = crate::node::context::ExecutionContext::new_for_test("held-light".into());
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".into());
    ec.is_paused.store(true, Ordering::SeqCst);
    let mut state = crate::triggers::TriggerState::new();
    state.guiding.set_resume_pending(true);
    ec.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));
    let ctx = ec.to_instruction_context("held-light").await;
    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    let config = ExposureConfig {
        count: 1,
        duration_secs: 0.0,
        ..Default::default()
    };
    let result = tokio::time::timeout(
        Duration::from_secs(1),
        execute_exposure(
            &config,
            &ctx,
            frame_namer_for(&ctx, &config),
            &control,
            |_, _, _| {},
        ),
    )
    .await;
    assert!(result.is_err(), "the exposure must remain held");
    assert_eq!(
        ops.guider_start_calls.load(Ordering::SeqCst),
        0,
        "a pending guide restart cannot bypass the tracking-limit hold"
    );
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 0);
}

/// A light frame that was exposing when a tracking-limit hold began is
/// trailed, so it is saved to the reject folder with the reason, whatever
/// its stars say, and counted as rejected.
#[tokio::test(start_paused = true)]
async fn a_frame_exposing_when_tracking_stops_is_rejected_with_the_reason() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let dir = std::env::temp_dir().join(format!("sk-untracked-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");
    let mut ec = crate::node::context::ExecutionContext::new_for_test("untracked".into());
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".into());
    ec.run.rig.save_path = Some(dir.clone());
    let mut state = crate::triggers::TriggerState::new();
    state
        .run
        .begin_hold(crate::triggers::RunHold::TrackingLimit);
    ec.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));
    let ctx = ec.to_instruction_context("untracked").await;
    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    let config = ExposureConfig {
        count: 1,
        duration_secs: 0.0,
        ..Default::default()
    };
    let (events, mut rx) = tokio::sync::broadcast::channel(64);
    let mut ctx = ctx;
    ctx.run.event_tx = Some(events);
    let result = execute_exposure(
        &config,
        &ctx,
        frame_namer_for(&ctx, &config),
        &control,
        |_, _, _| {},
    )
    .await
    .result;
    let rejected_files = files_in_reject_folders(&dir);
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ec.run.grading.frames_rejected.load(Ordering::SeqCst), 1);
    assert_eq!(rejected_files, 1);
    let mut warned = false;
    while let Ok(event) = rx.try_recv() {
        if let crate::executor::ExecutorEvent::Warning { message }
        | crate::executor::ExecutorEvent::NoticedWarning { message, .. } = event
        {
            warned |= message.contains("stopped tracking during this exposure");
        }
    }
    assert!(warned, "the rejection is announced");
}

/// The mount stops tracking halfway through a frame that is already
/// exposing, with no hold in place when it started: the frame is trailed and
/// rejected with the reason, whether the monitor saw the stop during the
/// frame or only the mount's own reading at its end shows it.
#[tokio::test(start_paused = true)]
async fn a_frame_that_loses_tracking_halfway_through_is_rejected_with_the_reason() {
    for monitor_saw_it in [true, false] {
        let ops = Arc::new(ScriptedDomeRotatorOps::new());
        *ops.mount_tracking.lock().unwrap() = Some(true);
        let dir = std::env::temp_dir().join(format!("sk-midframe-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).expect("temp dir");
        let mut ec = crate::node::context::ExecutionContext::new_for_test("midframe".into());
        ec.run.device_ops = ops.clone();
        ec.run.rig.camera_id = Some("camera-1".into());
        ec.run.rig.mount_id = Some("mount-1".into());
        ec.run.rig.save_path = Some(dir.clone());
        let mut state = crate::triggers::TriggerState::new();
        state.tracking.set_expected(true);
        let state = Arc::new(tokio::sync::RwLock::new(state));
        ec.run.trigger_state = Some(state.clone());
        let (events, mut rx) = tokio::sync::broadcast::channel(64);
        let mut ctx = ec.to_instruction_context("midframe").await;
        ctx.run.event_tx = Some(events);
        let control = BurstControl {
            frames_taken: 0,
            pause: ec.pause_gate(),
            status: None,
            after_frame: None,
        };
        let config = ExposureConfig {
            count: 1,
            duration_secs: 60.0,
            ..Default::default()
        };

        let stopper = {
            let ops = ops.clone();
            let state = state.clone();
            tokio::spawn(async move {
                while ops.camera_exposure_calls.load(Ordering::SeqCst) == 0 {
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                tokio::time::sleep(Duration::from_secs(30)).await;
                *ops.mount_tracking.lock().unwrap() = Some(false);
                if monitor_saw_it {
                    state
                        .write()
                        .await
                        .tracking
                        .record_loss(chrono::Utc::now().timestamp());
                }
            })
        };
        let result = execute_exposure(
            &config,
            &ctx,
            frame_namer_for(&ctx, &config),
            &control,
            |_, _, _| {},
        )
        .await
        .result;
        stopper.await.expect("stopper");
        let rejected_files = files_in_reject_folders(&dir);
        let _ = std::fs::remove_dir_all(&dir);

        assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
        assert_eq!(
            ec.run.grading.frames_rejected.load(Ordering::SeqCst),
            1,
            "monitor saw it: {monitor_saw_it}"
        );
        assert_eq!(rejected_files, 1);
        let expected_reason = if monitor_saw_it {
            "stopped tracking during this exposure"
        } else {
            "not tracking at the end of this exposure"
        };
        let mut warned = false;
        while let Ok(event) = rx.try_recv() {
            if let crate::executor::ExecutorEvent::Warning { message }
            | crate::executor::ExecutorEvent::NoticedWarning { message, .. } = event
            {
                warned |= message.contains(expected_reason);
            }
        }
        assert!(warned, "the rejection names the reason: {expected_reason}");
    }
}

/// Guiding is never restarted on a mount that reads tracking off: the frame
/// waits, and starts with guiding restarted once the mount tracks again.
#[tokio::test(start_paused = true)]
async fn a_pending_guide_restart_waits_for_the_mount_to_track() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let dir = std::env::temp_dir().join(format!("sk-guide-wait-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");
    let mut ec = crate::node::context::ExecutionContext::new_for_test("guide-wait".into());
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".into());
    ec.run.rig.save_path = Some(dir.clone());
    let mut state = crate::triggers::TriggerState::new();
    state.guiding.set_resume_pending(true);
    state.telemetry.mount_is_tracking = Some(false);
    let state = Arc::new(tokio::sync::RwLock::new(state));
    ec.run.trigger_state = Some(state.clone());
    let ctx = ec.to_instruction_context("guide-wait").await;
    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    let config = ExposureConfig {
        count: 1,
        duration_secs: 0.0,
        ..Default::default()
    };
    let mut burst = std::pin::pin!(execute_exposure(
        &config,
        &ctx,
        frame_namer_for(&ctx, &config),
        &control,
        |_, _, _| {}
    ));
    assert!(tokio::time::timeout(Duration::from_secs(30), &mut burst)
        .await
        .is_err());
    assert_eq!(ops.guider_start_calls.load(Ordering::SeqCst), 0);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 0);

    state.write().await.telemetry.mount_is_tracking = Some(true);
    let result = tokio::time::timeout(Duration::from_secs(600), burst)
        .await
        .expect("the frame runs once the mount tracks")
        .result;
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.guider_start_calls.load(Ordering::SeqCst), 1);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 1);
}

/// A run imaging unguided tries guiding again before a light frame once the
/// retry interval has passed, through the same gate that restarts guiding
/// after a move.
#[tokio::test(start_paused = true)]
async fn an_unguided_run_retries_guiding_before_a_light_frame() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let dir = std::env::temp_dir().join(format!("sk-unguided-retry-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");
    let mut ec = crate::node::context::ExecutionContext::new_for_test("unguided-retry".into());
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".into());
    ec.run.rig.mount_id = Some("mount-1".into());
    ec.run.rig.save_path = Some(dir.clone());
    let mut state = crate::triggers::TriggerState::new();
    state.guiding.give_up_guiding();
    let state = Arc::new(tokio::sync::RwLock::new(state));
    ec.run.trigger_state = Some(state.clone());
    let ctx = ec.to_instruction_context("unguided-retry").await;
    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    let config = ExposureConfig {
        count: 1,
        duration_secs: 0.0,
        ..Default::default()
    };
    tokio::time::advance(crate::instructions::guiding::UNGUIDED_RETRY_INTERVAL).await;
    let result = tokio::time::timeout(
        Duration::from_secs(600),
        execute_exposure(
            &config,
            &ctx,
            frame_namer_for(&ctx, &config),
            &control,
            |_, _, _| {},
        ),
    )
    .await
    .expect("the frame runs")
    .result;
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.guider_start_calls.load(Ordering::SeqCst), 1);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 1);
    assert!(!state.read().await.guiding.is_unguided());
}

/// A pending restart that finds the mount not tracking when it asks the
/// mount (the monitor has not read the stop yet) waits like one the monitor
/// already knew about, and never starts the guider.
#[tokio::test(start_paused = true)]
async fn a_pending_guide_restart_waits_when_the_mount_itself_reads_not_tracking() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_mount_tracking(false));
    let dir = std::env::temp_dir().join(format!("sk-guide-wait-dev-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");
    let mut ec = crate::node::context::ExecutionContext::new_for_test("guide-wait-dev".into());
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".into());
    ec.run.rig.mount_id = Some("mount-1".into());
    ec.run.rig.save_path = Some(dir.clone());
    let mut state = crate::triggers::TriggerState::new();
    state.guiding.set_resume_pending(true);
    ec.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));
    let ctx = ec.to_instruction_context("guide-wait-dev").await;
    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    let config = ExposureConfig {
        count: 1,
        duration_secs: 0.0,
        ..Default::default()
    };
    let mut burst = std::pin::pin!(execute_exposure(
        &config,
        &ctx,
        frame_namer_for(&ctx, &config),
        &control,
        |_, _, _| {}
    ));
    assert!(tokio::time::timeout(Duration::from_secs(30), &mut burst)
        .await
        .is_err());
    assert_eq!(ops.guider_start_calls.load(Ordering::SeqCst), 0);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 0);
    // Past the wait the frame is taken without restarting guiding.
    let result = tokio::time::timeout(Duration::from_secs(600), burst)
        .await
        .expect("the frame runs after the wait")
        .result;
    let _ = std::fs::remove_dir_all(&dir);
    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.guider_start_calls.load(Ordering::SeqCst), 0);
    assert_eq!(ops.camera_exposure_calls.load(Ordering::SeqCst), 1);
}

// Temperature compensation between frames. The capture-telemetry rig's
// focuser reads 4.25 °C at position 31 705.

/// A light-frame context whose run compensates at the owner's -12.5 steps/°C
/// and has measured from 5.25 °C at 31 705, so the 4.25 °C now owes 12.5
/// steps outward.
async fn compensating_ctx(ops: Arc<ScriptedDomeRotatorOps>) -> InstructionContext {
    let mut ctx = expose_ctx(ops, None, live_sun_alt() + 5.0).await;
    ctx.run.rig.focuser_id = Some("focuser-1".to_string());
    let mut compensation = crate::temperature_compensation::FocusCompensation::new(
        crate::temperature_compensation::FocusCompensationSettings {
            steps_per_degree: -12.5,
            min_steps: 5,
        },
    );
    let _ = compensation.step(5.25, 31_705);
    ctx.run
        .trigger_state
        .as_ref()
        .unwrap()
        .write()
        .await
        .focus
        .between_frames = Some(compensation);
    ctx
}

#[tokio::test]
async fn a_light_frame_starts_on_focus_corrected_for_the_temperature() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let ctx = compensating_ctx(ops.clone()).await;

    let result = expose_burst(&one_light(), &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(*ops.focuser_moves.lock().unwrap(), vec![31_718]);
}

/// Owner rule: a setting edited during a run applies from its next step. The
/// operator turns compensation off between two light frames; the next one
/// does not move the focuser.
#[tokio::test]
async fn compensation_turned_off_during_the_run_stops_at_the_next_frame() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let mut ctx = compensating_ctx(ops.clone()).await;
    let store = ctx
        .run
        .trigger_state
        .as_ref()
        .unwrap()
        .read()
        .await
        .run_config
        .clone();
    store.edit(|config| {
        config.temperature_compensation =
            Some(crate::temperature_compensation::BetweenFramesCompensation {
                enabled: false,
                steps_per_degree: -12.5,
                min_steps: 5,
            })
    });
    ctx.run.settings = Some(store);

    let result = expose_burst(&one_light(), &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert!(ops.focuser_moves.lock().unwrap().is_empty());
}

/// Turned on during a run, compensation measures from the next light frame
/// and corrects the frames after it.
#[tokio::test]
async fn compensation_turned_on_during_the_run_measures_from_the_next_frame() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let mut ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
    ctx.run.rig.focuser_id = Some("focuser-1".to_string());
    let state = ctx.run.trigger_state.clone().unwrap();
    state.write().await.focus.between_frames =
        Some(crate::temperature_compensation::FocusCompensation::carrying(None));
    let store = state.read().await.run_config.clone();
    ctx.run.settings = Some(store.clone());

    let off = expose_burst(&one_light(), &ctx, |_, _, _| {}).await;
    assert_eq!(off.status, NodeStatus::Success, "{:?}", off.message);
    assert!(ops.focuser_moves.lock().unwrap().is_empty());

    store.edit(|config| {
        config.temperature_compensation =
            Some(crate::temperature_compensation::BetweenFramesCompensation {
                enabled: true,
                steps_per_degree: -12.5,
                min_steps: 5,
            })
    });
    let first = expose_burst(&one_light(), &ctx, |_, _, _| {}).await;
    assert_eq!(first.status, NodeStatus::Success, "{:?}", first.message);
    assert!(
        ops.focuser_moves.lock().unwrap().is_empty(),
        "the first frame after it is turned on is the reference"
    );
    let reference = state
        .read()
        .await
        .focus
        .between_frames
        .as_ref()
        .map(|compensation| compensation.has_reference());
    assert_eq!(reference, Some(true));
}

/// Darks, flats and bias frames do not depend on focus.
#[tokio::test]
async fn a_calibration_frame_does_not_move_the_focuser() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let ctx = compensating_ctx(ops.clone()).await;
    let dark = ExposureConfig {
        frame_type: crate::FrameType::Dark,
        ..one_light()
    };

    let result = expose_burst(&dark, &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert!(ops.focuser_moves.lock().unwrap().is_empty());
}

/// Compensation is off unless the operator turned it on.
#[tokio::test]
async fn a_run_without_compensation_leaves_the_focuser_alone() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_capture_telemetry());
    let mut ctx = expose_ctx(ops.clone(), None, live_sun_alt() + 5.0).await;
    ctx.run.rig.focuser_id = Some("focuser-1".to_string());

    let result = expose_burst(&one_light(), &ctx, |_, _, _| {}).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert!(ops.focuser_moves.lock().unwrap().is_empty());
}
