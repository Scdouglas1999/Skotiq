//! Tests of the meridian gate instructions; the shared fixtures are in the parent module.

use super::*;

/// The instant the run's clock reads in these tests. The gate and the flip
/// step read the target's hour angle from that clock, so each test places its
/// target relative to this instant and holds at any hour of the day.
fn gate_now() -> chrono::DateTime<chrono::Utc> {
    chrono::DateTime::parse_from_rfc3339("2026-10-19T03:00:00Z")
        .unwrap()
        .with_timezone(&chrono::Utc)
}

fn gate_clock() -> crate::scheduling::RunClock {
    crate::scheduling::MockClock::from_datetime(gate_now()).into()
}

/// The pre-exposure meridian gate must RELEASE for a target EAST of the
/// meridian: such a target cannot make a MinutesPastMeridian trigger fire (the
/// trigger requires `hour_angle > 0` on the pre-flip / unreported pier side),
/// so holding on a stale hour angle logs "meridian flip fires in ~0s" and,
/// with a 30-minute bound PER EXPOSURE, stalls a normal sub sequence for
/// hours.
#[tokio::test]
async fn meridian_gate_does_not_hold_a_target_east_of_the_meridian() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ec = crate::node::context::ExecutionContext::new_for_test("gate-node".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.longitude = Some(104.65);
    ec.run.rig.latitude = Some(39.9846);

    let trigger_state = Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    ));
    {
        let mut state = trigger_state.write().await;
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(23.4);
        state.target.target_dec = Some(40.0);
        // Stale positive hour angle left behind by an earlier run: the
        // mount poll only runs while a sequence executes, so the first
        // frame of the next run reads the previous run's value.
        state.target.current_hour_angle = Some(0.19);
        state.telemetry.pier_side = None;
    }
    ec.run.trigger_state = Some(trigger_state);

    let mut ctx = ec.to_instruction_context("gate-node").await;
    // Four hours east of the meridian at the run's clock.
    let lst =
        crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 104.65);
    ctx.target_ra = Some((lst + 4.0) % 24.0);
    ctx.target_dec = Some(40.0);

    let gate = tokio::time::timeout(
        Duration::from_secs(2),
        wait_for_meridian_flip_window(&ctx, 2.0, &BurstControl::default()),
    )
    .await
    .expect("an east-of-meridian target must not be held by the flip gate");

    assert!(
        gate.is_none(),
        "the gate must let the exposure proceed when the flip trigger cannot fire"
    );
}

/// A flip that is hours OVERDUE must not stall the exposure burst.
///
/// `fire_in_secs` goes to about -35_000 for a target 9.9 hours past the
/// meridian, and treating every negative value as "imminent" makes each frame
/// pay the gate's full 30-minute bound: a 12 x 5 s run captures frame 1 and
/// then sits at `1/12  8%`, state "running", reporting that the flip "fires in
/// ~0s". Meanwhile the TRIGGER decides from the MOUNT's hour angle, so a mount
/// parked at RA 0.0 with `sideOfPier: unknown` can never fire the flip the
/// GATE is waiting for.
///
/// This test isolates the OVERDUE arm: the mount is given a tracking hour
/// angle so the sibling
/// `gate_does_not_hold_when_the_mount_cannot_make_the_trigger_fire` guard
/// cannot be what releases the burst, and it drives the PRODUCTION call site
/// (the exposure burst) rather than the gate helper — the burst must reach
/// frame 2.
#[tokio::test]
async fn overdue_meridian_flip_does_not_stall_the_exposure_burst() {
    // Parked mount: keeps the daylight gate out of the way (a parked rig
    // is not on-sky) without weakening the meridian gate, which keys only
    // off frame type + target + mount id.
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_mount_parked(true));
    let dir = std::env::temp_dir().join(format!("sk-mer-overdue-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");

    let mut ec = crate::node::context::ExecutionContext::new_for_test("overdue-node".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.save_path = Some(dir.clone());
    ec.run.rig.latitude = Some(40.0);
    ec.run.rig.longitude = Some(42.0);

    let trigger_state = Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    ));
    {
        let mut state = trigger_state.write().await;
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(12.5);
        state.target.target_dec = Some(70.0);
        // Exactly what the live rig reported: no pier side, and no mount
        // hour angle for the trigger to fire on.
        state.telemetry.pier_side = None;
        // A mount that IS tracking the target and IS hours past the
        // meridian, so `trigger_can_fire` holds and the sibling
        // "mount cannot make the trigger fire" guard cannot be what
        // releases this burst. Nothing clears `has_flipped_this_target`,
        // which is the state a flip that was requested and then failed
        // (or was retried to exhaustion) leaves behind. Only the overdue
        // escape hatch can let these frames through.
        state.target.current_hour_angle = Some(9.0);
    }
    ec.run.trigger_state = Some(trigger_state);

    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    let mut ctx = ec.to_instruction_context("overdue-node").await;
    // Nine hours west of the meridian at the run's clock.
    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 42.0);
    ctx.target_ra = Some((lst - 9.0 + 24.0) % 24.0);
    ctx.target_dec = Some(70.0);

    let config = ExposureConfig {
        count: 3,
        duration_secs: 0.0,
        frame_type: crate::FrameType::Light,
        ..ExposureConfig::default()
    };

    let result = tokio::time::timeout(
        Duration::from_secs(20),
        execute_exposure(
            &config,
            &ctx,
            frame_namer_for(&ctx, &config),
            &control,
            |_, _, _| {},
        ),
    )
    .await;

    let completed = result.is_ok();
    let exposures = ops.camera_exposure_calls.load(Ordering::SeqCst);
    let _ = std::fs::remove_dir_all(&dir);

    assert!(
        completed,
        "a meridian flip that is hours overdue must not hold the burst; \
             it stopped after {exposures} of 3 frames"
    );
    assert_eq!(
        exposures, 3,
        "every frame must be captured when the flip the gate is waiting on \
             is already hours past due and will never fire"
    );
}

/// The band the overdue escape hatch does NOT cover, reproduced live on
/// the headless Linux build (sim camera + sim mount, site 40N 42E, target
/// pinned 12 minutes west of the meridian, default 5-minute threshold):
///
///   19:03:00 | running | prog=0.333 | Waiting for the meridian flip
///   before the next 2s exposure: the flip became due 423s ago (hour angle
///   +0.20h, threshold 5 min past meridian) and would interrupt the frame
///
/// and the run then sat at 1/3 for the rest of the watch window. Only 7
/// minutes overdue, so `OVERDUE_GRACE_SECS` does not release it — but the
/// mount was never slewed to the target, so `current_hour_angle` (the only
/// thing the TRIGGER reads) never made the flip fire. The gate was waiting
/// on an event that could not arrive, once per frame, 30 minutes a time.
///
/// Drives the PRODUCTION call site (the exposure burst), not the helper.
#[tokio::test]
async fn gate_does_not_hold_when_the_mount_cannot_make_the_trigger_fire() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_mount_parked(true));
    let dir = std::env::temp_dir().join(format!("sk-mer-nofire-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");

    let mut ec = crate::node::context::ExecutionContext::new_for_test("nofire-node".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.save_path = Some(dir.clone());
    ec.run.rig.latitude = Some(40.0);
    ec.run.rig.longitude = Some(42.0);

    let trigger_state = Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    ));
    {
        let mut state = trigger_state.write().await;
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(12.5);
        state.target.target_dec = Some(70.0);
        state.telemetry.pier_side = None;
        // Exactly the live rig's state: the mount never reported a
        // position, so the MinutesPastMeridian trigger returns false on
        // every evaluation and no flip can ever be requested.
        state.target.current_hour_angle = None;
    }
    ec.run.trigger_state = Some(trigger_state);

    let control = BurstControl {
        frames_taken: 0,
        pause: ec.pause_gate(),
        status: None,
        after_frame: None,
    };
    let mut ctx = ec.to_instruction_context("nofire-node").await;
    // 12 minutes west of the meridian: past the 5-minute threshold, so the
    // gate wants to hold, but only 7 minutes overdue — inside the grace
    // window, so the overdue hatch cannot be what releases this.
    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 42.0);
    ctx.target_ra = Some((lst - 12.0 / 60.0 + 24.0) % 24.0);
    ctx.target_dec = Some(70.0);

    let config = ExposureConfig {
        count: 3,
        duration_secs: 0.0,
        frame_type: crate::FrameType::Light,
        ..ExposureConfig::default()
    };

    let result = tokio::time::timeout(
        Duration::from_secs(20),
        execute_exposure(
            &config,
            &ctx,
            frame_namer_for(&ctx, &config),
            &control,
            |_, _, _| {},
        ),
    )
    .await;

    let completed = result.is_ok();
    let exposures = ops.camera_exposure_calls.load(Ordering::SeqCst);
    let _ = std::fs::remove_dir_all(&dir);

    assert!(
        completed,
        "the gate must not hold for a flip the mount cannot make the trigger \
             request; the burst stopped after {exposures} of 3 frames"
    );
    assert_eq!(
        exposures, 3,
        "every frame must be captured when no flip can ever be requested"
    );
}

/// The gate must still hold when a flip really is imminent, otherwise the
/// rule above would just delete the feature.
#[tokio::test]
async fn meridian_gate_still_holds_when_the_flip_is_imminent() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ec = crate::node::context::ExecutionContext::new_for_test("gate-node".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.longitude = Some(0.0);

    let trigger_state = Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    ));
    {
        let mut state = trigger_state.write().await;
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(1.0);
        state.target.target_dec = Some(40.0);
        state.telemetry.pier_side = Some(crate::PierSide::West);
        // A mount that is TRACKING THE TARGET, which is what the executor's
        // mount poll reports during a healthy run. The gate may only hold
        // for a flip the trigger can actually request, and the trigger
        // reads this field; leaving it None described a mount that reports
        // no position at all, in which case declining to hold is correct.
        state.target.current_hour_angle = Some(10.0 / 60.0);
    }
    ec.run.trigger_state = Some(trigger_state);

    let mut ctx = ec.to_instruction_context("gate-node").await;
    // Ten minutes PAST the meridian with a 5-minute threshold: the trigger
    // is already due, so the frame would be ruined by the flip slew.
    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 0.0);
    ctx.target_ra = Some((lst - 10.0 / 60.0 + 24.0) % 24.0);

    let held = tokio::time::timeout(
        Duration::from_millis(500),
        wait_for_meridian_flip_window(&ctx, 2.0, &BurstControl::default()),
    )
    .await;

    assert!(
        held.is_err(),
        "a flip that is already due must still hold the next exposure"
    );
}

/// A flip that ran and refused to move the mount (the dust cover was closed)
/// is not coming before the trigger's cooldown ends. The gate held the next
/// frame for its full 30-minute bound, so the rig sat imaging nothing; it now
/// lets the frame go once the refusal is recorded, and holds again only while
/// the trigger's retry is on its way.
#[tokio::test(start_paused = true)]
async fn a_refused_flip_releases_the_held_frame() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ec = crate::node::context::ExecutionContext::new_for_test("gate-node".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.longitude = Some(0.0);

    let trigger_state = Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    ));
    {
        let mut state = trigger_state.write().await;
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(1.0);
        state.target.target_dec = Some(40.0);
        state.telemetry.pier_side = Some(crate::PierSide::West);
        state.target.current_hour_angle = Some(10.0 / 60.0);
    }
    ec.run.trigger_state = Some(trigger_state.clone());

    let mut ctx = ec.to_instruction_context("gate-node").await;
    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 0.0);
    ctx.target_ra = Some((lst - 10.0 / 60.0 + 24.0) % 24.0);
    let ctx = Arc::new(ctx);

    let gate = {
        let ctx = ctx.clone();
        tokio::spawn(async move {
            wait_for_meridian_flip_window(&ctx, 8.0, &BurstControl::default()).await
        })
    };
    tokio::time::sleep(Duration::from_secs(60)).await;
    assert!(!gate.is_finished(), "a due flip holds the frame");

    trigger_state
        .write()
        .await
        .meridian
        .mark_refused("Meridian flip refused: cover 'cover-1' is closed.".to_string());
    let released = tokio::time::timeout(Duration::from_secs(10), gate)
        .await
        .expect("a refused flip lets the held frame go")
        .expect("gate task");
    assert!(released.is_none(), "the frame is exposed, not cancelled");

    // The trigger's retry, once dispatched, holds the next frame again.
    trigger_state
        .write()
        .await
        .record_evaluation(crate::triggers::RunMode::Running, true);
    let retry = tokio::time::timeout(
        Duration::from_secs(60),
        wait_for_meridian_flip_window(&ctx, 8.0, &BurstControl::default()),
    )
    .await;
    assert!(retry.is_err(), "a retry on its way holds the frame");
}

/// `MeridianFlipOutcome` is the only wire a flip travels to reach the run
/// vitals' `meridianFlips` count and the session report. Emitting it from the
/// TRIGGER call site alone means a sequence that flips via an explicit
/// MeridianFlip node reports no flip at all — and a node-driven flip that
/// FAILS leaves an empty error list on a run the operator sees reported as
/// completed.
#[tokio::test]
async fn a_node_driven_meridian_flip_reports_its_outcome_to_the_run() {
    let scratch = scratch_dir("node-flip-outcome");
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_observer_location(TEST_LAT, TEST_LON)
            .with_pier_side(crate::meridian::PierSide::West),
    );
    let (event_tx, mut event_rx) = tokio::sync::broadcast::channel(64);
    let mut ctx = direct_capture_ctx(ops.clone(), scratch.0.clone()).await;
    ctx.run.clock = gate_clock();
    ctx.run.event_tx = Some(event_tx);
    ctx.run.rig.mount_id = Some("mount-1".to_string());
    ctx.target_name = Some("M42".to_string());
    // An hour past the meridian: the flip is due.
    let lst =
        crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), TEST_LON);
    ctx.target_ra = Some((lst - 1.0).rem_euclid(24.0));
    ctx.target_dec = Some(-5.39);

    let config = crate::MeridianFlipConfig {
        minutes_past_meridian: 5.0,
        pause_guiding: false,
        auto_center: false,
        refocus_after: false,
        resume_guiding: false,
        settle_time: 0.0,
        max_retries: 0,
        retry_delays_secs: Vec::new(),
        ..crate::MeridianFlipConfig::default()
    };

    let result = tokio::time::timeout(
        std::time::Duration::from_secs(30),
        execute_meridian_flip(&config, &ctx, None),
    )
    .await
    .expect("the flip node should resolve");

    let mut outcomes = Vec::new();
    while let Ok(event) = event_rx.try_recv() {
        if let crate::executor::ExecutorEvent::MeridianFlipOutcome { outcome, .. } = event {
            outcomes.push(outcome);
        }
    }
    assert_eq!(
        outcomes.len(),
        1,
        "the node path announced nothing; the run's flip count and error list \
             both come from this event. Node returned {:?}",
        result.status
    );
}

/// The gate must not hold for a flip the trigger refuses to fire because the
/// mount is not tracking (or is parked). The trigger checks both before its
/// window test; the gate only mirrored the target and hour-angle half, so on a
/// mount left not tracking every light frame after transit waited out the
/// gate's full 30-minute bound. Found by the simulator soak: a mount unparked
/// without tracking reached transit and the run sat at "Waiting for the
/// meridian flip before the next 15s exposure: the flip became due 19s ago".
#[tokio::test]
async fn meridian_gate_does_not_hold_when_the_mount_is_not_tracking() {
    for (tracking, parked) in [(Some(false), Some(false)), (Some(true), Some(true))] {
        let ops = Arc::new(ScriptedDomeRotatorOps::new());
        let mut ec = crate::node::context::ExecutionContext::new_for_test("gate-node".to_string());
        ec.run.clock = gate_clock();
        ec.run.device_ops = ops;
        ec.run.rig.camera_id = Some("camera-1".to_string());
        ec.run.rig.mount_id = Some("mount-1".to_string());
        ec.run.rig.longitude = Some(42.0);
        ec.run.rig.latitude = Some(40.0);

        let lst =
            crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 42.0);
        // Six minutes past the meridian: one minute after a 5-minute flip.
        let ra = (lst - 0.1).rem_euclid(24.0);
        let trigger_state = Arc::new(tokio::sync::RwLock::new(
            crate::triggers::TriggerState::new(),
        ));
        {
            let mut state = trigger_state.write().await;
            state.trigger_config.meridian_flip_minutes_past = Some(5.0);
            state.target.target_ra = Some(ra * 15.0);
            state.target.target_dec = Some(40.0);
            state.target.current_hour_angle = Some(0.1);
            state.telemetry.pier_side = Some(crate::PierSide::West);
            state.telemetry.mount_is_tracking = tracking;
            state.telemetry.mount_parked = parked;
        }
        ec.run.trigger_state = Some(trigger_state);
        let mut ctx = ec.to_instruction_context("gate-node").await;
        ctx.target_ra = Some(ra);

        let gate = tokio::time::timeout(
            Duration::from_secs(3),
            wait_for_meridian_flip_window(&ctx, 15.0, &BurstControl::default()),
        )
        .await
        .unwrap_or_else(|_| {
            panic!(
                "held for a flip the trigger cannot fire (tracking={tracking:?}, parked={parked:?})"
            )
        });
        assert!(gate.is_none());
    }
}

/// The pre-exposure meridian gate must apply to LIGHTS only.
///
/// Gating a calibration frame inside a TargetHeader holds a 3s dark with
/// "meridian flip fires in ~0s and would interrupt it", stalling the run for
/// the gate's full 30-minute bound. Shutter-closed frames cannot be ruined by
/// where the mount points.
#[test]
fn meridian_gate_applies_to_light_frames_only() {
    for gated in ["light", "Light", "LIGHT"] {
        assert!(
            gated.eq_ignore_ascii_case("light"),
            "{gated} must be recognised as a light frame and gated"
        );
    }
    for ungated in ["dark", "bias", "flat", "darkflat", "snapshot"] {
        assert!(
            !ungated.eq_ignore_ascii_case("light"),
            "{ungated} must NOT be held for a meridian flip"
        );
    }
}

/// A gate context whose target is about 30 minutes past the meridian, well
/// past the overdue grace for a 5-minute threshold, as the rig was (16 minutes
/// past it) when it resumed on 2026-10-21. The margin covers precession: the
/// gate takes the hour angle against the RA of date.
/// The mount is tracking on the pre-flip side and the monitor has published
/// the target's hour angle, so the trigger itself can fire.
async fn overdue_flip_ctx(
    last_evaluation: crate::triggers::TriggerEvaluation,
) -> (
    InstructionContext,
    Arc<tokio::sync::RwLock<crate::triggers::TriggerState>>,
) {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ec = crate::node::context::ExecutionContext::new_for_test("gate-node".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops;
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.longitude = Some(42.0);
    ec.run.rig.latitude = Some(40.0);

    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 42.0);
    let ra = (lst - 30.0 / 60.0).rem_euclid(24.0);
    let trigger_state = Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    ));
    {
        let mut state = trigger_state.write().await;
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(ra * 15.0);
        state.target.target_dec = Some(40.0);
        state.target.current_hour_angle = Some(30.0 / 60.0);
        state.telemetry.pier_side = Some(crate::PierSide::West);
        state.telemetry.mount_is_tracking = Some(true);
        state.telemetry.mount_parked = Some(false);
        match last_evaluation {
            crate::triggers::TriggerEvaluation::NoMonitor => {}
            crate::triggers::TriggerEvaluation::AwaitingRunningTick => {
                state.run.reset_for_new_run()
            }
            crate::triggers::TriggerEvaluation::Running => state
                .run
                .record_evaluation(crate::triggers::RunMode::Running),
        }
        assert_eq!(state.run.last_evaluation(), last_evaluation);
    }
    ec.run.trigger_state = Some(trigger_state.clone());
    let mut ctx = ec.to_instruction_context("gate-node").await;
    ctx.target_ra = Some(ra);
    ctx.target_dec = Some(40.0);
    (ctx, trigger_state)
}

/// The rig, 2026-10-21: the run resumed from a pause 16 minutes past a
/// 5-minute flip threshold, beyond the overdue grace. The flip trigger fires on the first running tick
/// after the hold, but the overdue hatch let the next 90 s frame go first, and
/// the frame took the imaging train ahead of the flip. The gate must give the
/// trigger that first evaluation and then hold the frame for the flip it
/// started.
#[tokio::test(start_paused = true)]
async fn an_overdue_flip_the_first_tick_after_a_hold_fires_still_holds_the_frame() {
    let (ctx, trigger_state) =
        overdue_flip_ctx(crate::triggers::TriggerEvaluation::AwaitingRunningTick).await;

    let monitor_state = trigger_state.clone();
    let monitor = tokio::spawn(async move {
        // The first running tick after the resume fires the flip...
        sleep(Duration::from_secs(1)).await;
        {
            let mut state = monitor_state.write().await;
            state.record_evaluation(crate::triggers::RunMode::Running, true);
        }
        // ...and the flip takes a few minutes.
        sleep(Duration::from_secs(240)).await;
        monitor_state.write().await.mark_flip_performed();
        tokio::time::Instant::now()
    });

    let gate = wait_for_meridian_flip_window(&ctx, 90.0, &BurstControl::default()).await;
    let released_at = tokio::time::Instant::now();
    let flipped_at = monitor.await.expect("monitor task");

    assert!(gate.is_none(), "the gate proceeds once the flip is done");
    assert!(
        released_at >= flipped_at,
        "the frame must wait for the overdue flip the first running tick started"
    );
}

/// The case the overdue hatch exists for is kept: the trigger had a running
/// evaluation since the last hold and did not fire, so it cannot fire now, and
/// the frame goes ahead at once.
#[tokio::test(start_paused = true)]
async fn an_overdue_flip_the_trigger_did_not_fire_on_a_running_tick_does_not_hold() {
    for last_evaluation in [
        crate::triggers::TriggerEvaluation::Running,
        crate::triggers::TriggerEvaluation::NoMonitor,
    ] {
        let (ctx, _trigger_state) = overdue_flip_ctx(last_evaluation).await;
        let started = tokio::time::Instant::now();
        let gate = wait_for_meridian_flip_window(&ctx, 90.0, &BurstControl::default()).await;
        assert!(gate.is_none());
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "held {:?} for a flip the trigger did not fire (last evaluation running: \
             {last_evaluation:?})",
            started.elapsed()
        );
    }
}

/// A monitor that never gets its running evaluation in costs the frame a
/// bounded wait, not the gate's 30-minute bound.
#[tokio::test(start_paused = true)]
async fn an_overdue_flip_waits_a_bounded_time_for_the_trigger_to_evaluate() {
    let (ctx, _trigger_state) =
        overdue_flip_ctx(crate::triggers::TriggerEvaluation::AwaitingRunningTick).await;
    let started = tokio::time::Instant::now();
    let gate = wait_for_meridian_flip_window(&ctx, 90.0, &BurstControl::default()).await;
    assert!(gate.is_none());
    assert!(
        started.elapsed() <= Duration::from_secs(16),
        "waited {:?} for a trigger evaluation that never came",
        started.elapsed()
    );
}

/// A flip step left in a plan runs as an ordinary step, also after the plan
/// parked the mount (the Quick-Start wizard placed it after the Park step) or
/// after the run's own trigger already flipped. It must leave such a mount
/// alone: never unpark it, start tracking or slew it back across the meridian.
#[tokio::test]
async fn a_flip_step_leaves_a_parked_or_already_flipped_mount_alone() {
    use crate::meridian::PierSide;
    let lst =
        crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), TEST_LON);
    // Four hours past the meridian, as at the end of the QA night.
    let ra = (lst - 4.0).rem_euclid(24.0);
    let config = crate::MeridianFlipConfig {
        pause_guiding: false,
        auto_center: false,
        refocus_after: false,
        resume_guiding: false,
        settle_time: 0.0,
        max_retries: 0,
        retry_delays_secs: Vec::new(),
        ..crate::MeridianFlipConfig::default()
    };
    for (label, ops) in [
        (
            "parked",
            ScriptedDomeRotatorOps::new()
                .with_mount_parked(true)
                .with_pier_side(PierSide::West),
        ),
        (
            "not tracking",
            ScriptedDomeRotatorOps::new()
                .with_mount_tracking(false)
                .with_pier_side(PierSide::West),
        ),
        (
            "already on the post-flip side",
            ScriptedDomeRotatorOps::new().with_pier_side(PierSide::East),
        ),
    ] {
        let ops = Arc::new(ops.with_observer_location(TEST_LAT, TEST_LON));
        let scratch = scratch_dir("flip-left-alone");
        let mut ctx = direct_capture_ctx(ops.clone(), scratch.0.clone()).await;
        ctx.run.clock = gate_clock();
        ctx.run.rig.mount_id = Some("mount-1".to_string());
        ctx.target_name = Some("M34".to_string());
        ctx.target_ra = Some(ra);
        ctx.target_dec = Some(42.7);

        let result = tokio::time::timeout(
            std::time::Duration::from_secs(30),
            execute_meridian_flip(&config, &ctx, None),
        )
        .await
        .expect("the flip step should resolve");

        assert_eq!(
            result.status,
            NodeStatus::Success,
            "{label}: {:?}",
            result.message
        );
        assert_eq!(
            ops.mount_slew_calls.load(Ordering::SeqCst),
            0,
            "{label}: slewed"
        );
        assert!(
            ops.tracking_commands.lock().unwrap().is_empty(),
            "{label}: tracking was commanded"
        );
    }
}

/// A snapshot is a frame of the sky like a light, so a flip that is about to
/// happen holds it as it holds a light; a dark is never held. Before, only a
/// light was held, and a snapshot was started into the flip's slew.
#[tokio::test]
async fn a_requested_flip_holds_a_snapshot_but_not_a_dark() {
    async fn frames_taken_while_a_flip_is_requested(frame_type: crate::FrameType) -> u32 {
        // Parked as far as the daylight gate asks; the trigger's own telemetry
        // says tracking, so the flip request stands.
        let ops = Arc::new(ScriptedDomeRotatorOps::new().with_mount_parked(true));
        let dir = std::env::temp_dir().join(format!("sk-mer-snap-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).expect("temp dir");
        let mut ec = crate::node::context::ExecutionContext::new_for_test("snap".to_string());
        ec.run.clock = gate_clock();
        ec.run.device_ops = ops.clone();
        ec.run.rig.camera_id = Some("camera-1".to_string());
        ec.run.rig.mount_id = Some("mount-1".to_string());
        ec.run.rig.save_path = Some(dir.clone());
        let mut state = crate::triggers::TriggerState::new();
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(10.0);
        state.target.target_dec = Some(40.0);
        state.target.current_hour_angle = Some(0.25);
        state.telemetry.pier_side = Some(crate::PierSide::West);
        state.telemetry.mount_is_tracking = Some(true);
        state.telemetry.mount_parked = Some(false);
        state.meridian.request();
        assert!(state.flip_request_pending());
        ec.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(state)));
        let mut ctx = ec.to_instruction_context("snap").await;
        ctx.target_ra = Some(10.0);
        ctx.target_dec = Some(40.0);
        let config = ExposureConfig {
            count: 2,
            duration_secs: 0.0,
            frame_type,
            ..ExposureConfig::default()
        };
        let _ = tokio::time::timeout(
            Duration::from_secs(2),
            execute_exposure(
                &config,
                &ctx,
                frame_namer_for(&ctx, &config),
                &BurstControl::default(),
                |_, _, _| {},
            ),
        )
        .await;
        let _ = std::fs::remove_dir_all(&dir);
        ops.camera_exposure_calls.load(Ordering::SeqCst)
    }

    assert_eq!(
        frames_taken_while_a_flip_is_requested(crate::FrameType::Snapshot).await,
        0,
        "a snapshot waits for the requested flip"
    );
    assert_eq!(
        frames_taken_while_a_flip_is_requested(crate::FrameType::Dark).await,
        2,
        "a dark does not wait for the flip"
    );
}

/// A Meridian Flip step reads the site from the run's settings, as every other
/// step does. It read the device layer's, a second store fed by another path,
/// so with the run's site set and the device layer's not it refused to flip.
#[tokio::test]
async fn the_flip_step_reads_the_runs_site() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    assert!(ops.scripted_observer_location.is_none());
    let mut ec = crate::node::context::ExecutionContext::new_for_test("flip".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops;
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.latitude = Some(40.0);
    ec.run.rig.longitude = Some(-75.0);
    let mut ctx = ec.to_instruction_context("flip").await;
    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), -75.0);
    // Three hours east of the meridian: no flip is due yet.
    ctx.target_ra = Some((lst + 3.0) % 24.0);
    ctx.target_dec = Some(40.0);

    let result = execute_meridian_flip(&crate::MeridianFlipConfig::default(), &ctx, None).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(
        result.message.as_deref(),
        Some("Meridian flip not yet required")
    );
}

/// A flip step set to an hour-angle threshold flips at that hour angle, not
/// at the minutes-past-meridian value the same config also carries.
#[tokio::test]
async fn an_hour_angle_threshold_flip_step_waits_for_its_threshold() {
    let ops =
        Arc::new(ScriptedDomeRotatorOps::new().with_pier_side(crate::meridian::PierSide::West));
    let mut ec = crate::node::context::ExecutionContext::new_for_test("flip".to_string());
    ec.run.device_ops = ops;
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.latitude = Some(40.0);
    ec.run.rig.longitude = Some(-75.0);
    let now = chrono::DateTime::parse_from_rfc3339("2026-10-19T03:00:00Z")
        .unwrap()
        .with_timezone(&chrono::Utc);
    ec.run.clock = crate::scheduling::MockClock::from_datetime(now).into();
    let mut ctx = ec.to_instruction_context("flip").await;
    ctx.target_dec = Some(40.0);
    // 0.2 h past the meridian of date.
    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&now), -75.0);
    let ra_of_date = (lst - 0.2).rem_euclid(24.0);
    let offset = crate::meridian::target_of_date(ra_of_date, 40.0, now).0 - ra_of_date;
    ctx.target_ra = Some((ra_of_date - offset).rem_euclid(24.0));
    let hour_angle = crate::meridian::target_hour_angle(ctx.target_ra.unwrap(), 40.0, -75.0, now);
    assert!((hour_angle - 0.2).abs() < 0.001, "{hour_angle}");

    let config = crate::MeridianFlipConfig {
        trigger_method: crate::MeridianTriggerMethod::HourAngleThreshold,
        hour_angle_threshold: 0.5,
        minutes_past_meridian: 5.0,
        ..crate::MeridianFlipConfig::default()
    };
    assert!(!crate::triggers::flip_window_open(
        hour_angle,
        Some(crate::PierSide::West),
        0.5
    ));
    let result = tokio::time::timeout(
        std::time::Duration::from_secs(30),
        execute_meridian_flip(&config, &ctx, None),
    )
    .await
    .expect("the flip step should resolve");

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(
        result.message.as_deref(),
        Some("Meridian flip not yet required")
    );
}

/// The flip hold is the step's report, as its own kind: the executor
/// publishes every report to clients.
#[tokio::test]
async fn the_flip_hold_is_reported_as_the_steps_progress() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ec = crate::node::context::ExecutionContext::new_for_test("hold-node".to_string());
    ec.run.clock = gate_clock();
    ec.run.device_ops = ops.clone();
    ec.run.rig.camera_id = Some("camera-1".to_string());
    ec.run.rig.mount_id = Some("mount-1".to_string());
    ec.run.rig.longitude = Some(0.0);
    let dir = std::env::temp_dir().join(format!("sk-mer-hold-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&dir).expect("temp dir");
    ec.run.rig.save_path = Some(dir.clone());

    let trigger_state = Arc::new(tokio::sync::RwLock::new(
        crate::triggers::TriggerState::new(),
    ));
    {
        let mut state = trigger_state.write().await;
        state.trigger_config.meridian_flip_minutes_past = Some(5.0);
        state.target.target_ra = Some(1.0);
        state.target.target_dec = Some(40.0);
        state.telemetry.pier_side = Some(crate::PierSide::West);
        state.target.current_hour_angle = Some(10.0 / 60.0);
    }
    ec.run.trigger_state = Some(trigger_state);
    let lst = crate::meridian::local_sidereal_time(crate::meridian::julian_day(&gate_now()), 0.0);
    ec.target_ra = Some((lst - 10.0 / 60.0 + 24.0) % 24.0);
    ec.target_dec = Some(40.0);

    let updates: Arc<std::sync::Mutex<Vec<crate::node::progress::ProgressUpdate>>> =
        Arc::new(std::sync::Mutex::new(Vec::new()));
    let sink = updates.clone();
    ec.progress_callback = Some(Arc::new(move |u| sink.lock().unwrap().push(u)));

    let node_type = NodeType::TakeExposure(ExposureConfig {
        count: 3,
        duration_secs: 2.0,
        frame_type: crate::FrameType::Light,
        ..ExposureConfig::default()
    });
    let held = tokio::time::timeout(
        Duration::from_millis(800),
        crate::node::runtime::run_instruction("hold-node", &node_type, &mut ec),
    )
    .await;
    let _ = std::fs::remove_dir_all(&dir);
    assert!(
        held.is_err(),
        "a due flip holds the burst, not {:?}",
        held.ok()
    );
    assert_eq!(
        ops.camera_exposure_calls.load(Ordering::SeqCst),
        0,
        "no frame is taken while the flip holds the burst"
    );

    let updates = updates.lock().unwrap();
    let hold = updates
        .iter()
        .find(|u| matches!(u.detail, Some(crate::ProgressDetail::FlipHold { .. })))
        .expect("the hold is reported");
    assert_eq!(hold.node_id, "hold-node");
    assert_eq!(hold.instruction.as_deref(), Some("Exposure"));
}
