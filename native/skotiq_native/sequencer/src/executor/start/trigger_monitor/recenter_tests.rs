//! The Drift Limit recenter as the field test of 2026-12-16 ran it: M42 on a
//! drifting NYX-101, guided by PHD2 that the operator had started again by
//! hand, so the run's own guiding was not armed.

use super::dispatch::{Dispatcher, Flow};
use super::*;
use crate::executor::scenario_sim_tests::{ScriptedDeviceOps, SimMount};

/// M42, where the run centered that night (degrees).
pub(super) const M42_RA_DEG: f64 = 83.7144;
pub(super) const M42_DEC_DEG: f64 = -5.4759;

/// One arcsecond, in degrees.
const ARCSEC: f64 = 1.0 / 3600.0;

pub(super) struct Recenter {
    pub(super) dispatcher: Dispatcher,
    pub(super) ops: Arc<ScriptedDeviceOps>,
    events: broadcast::Receiver<ExecutorEvent>,
    pub(super) run: RunControl,
}

/// A running run on the scripted rig, aimed at M42, whose guider is guiding
/// though the run's guiding is not armed (the operator restarted it by hand
/// after the 22:26 autofocus left it stopped).
pub(super) async fn recenter_rig() -> Recenter {
    let ops = Arc::new(ScriptedDeviceOps::new());
    ops.guider_follows_commands.store(true, Ordering::SeqCst);
    ops.guiding.store(true, Ordering::SeqCst);
    ops.attach_sim_mount(SimMount::tracking_at(M42_RA_DEG / 15.0, M42_DEC_DEG));
    let (events_tx, events) = broadcast::channel(512);
    let mut run = Run::detached(
        ops.clone(),
        RunCell::starting_in(events_tx, ExecutorState::Running),
    );
    run.rig = RunRig {
        camera_id: Some("camera".into()),
        mount_id: Some("mount".into()),
        ..RunRig::default()
    };
    let mut manager = TriggerManager::new();
    manager.create_standard_triggers();
    {
        let lock = manager.state();
        let mut state = lock.write().await;
        state.set_target(M42_RA_DEG, M42_DEC_DEG);
        state.target.current_target_name = Some("M42".to_string());
        state.telemetry.weather_safe = true;
        assert!(
            !state.guiding.is_enabled(),
            "the run's guiding is not armed"
        );
    }
    run.triggers = Arc::new(RwLock::new(manager));
    let (requests, _) = mpsc::channel(4);
    let context = run
        .build_context(std::time::Instant::now(), requests.clone())
        .await;
    let control = run.control.clone();
    let dispatcher = Dispatcher::new(&run, context, requests).await;
    Recenter {
        dispatcher,
        ops,
        events,
        run: control,
    }
}

impl Recenter {
    /// Fire the drift trigger's recenter and run it to the end.
    async fn recenter(&mut self) {
        let flow = self
            .dispatcher
            .run_synthetic(
                "drift_limit",
                "Recenter after drift",
                FiredTriggerAction {
                    action: RecoveryAction::Recenter,
                    end_without_parking: false,
                    notify_only: false,
                },
            )
            .await;
        assert!(matches!(flow, Flow::Next));
    }

    /// Each solve lands this far north of where the mount was sent.
    fn solves_off_by_arcsec(&self, offsets: &[f64]) {
        self.ops
            .solve_dec_offsets_deg
            .lock()
            .unwrap()
            .extend(offsets.iter().map(|arcsec| arcsec * ARCSEC));
    }

    fn events(&mut self) -> Vec<ExecutorEvent> {
        let mut seen = Vec::new();
        while let Ok(event) = self.events.try_recv() {
            seen.push(event);
        }
        seen
    }

    async fn run_guiding_armed(&self) -> bool {
        self.dispatcher
            .rig
            .trigger_state
            .read()
            .await
            .guiding
            .is_enabled()
    }
}

fn is_pause(event: &ExecutorEvent) -> bool {
    matches!(
        event,
        ExecutorEvent::StateChanged(ExecutorState::Paused) | ExecutorEvent::RunHeld { .. }
    )
}

/// Finding 41: the 23:00:58 recenter ended 15.6" from M42, inside its
/// tolerance, and the guider stayed stopped ("Guiding paused while the mount
/// moves") until it was restarted by hand at 23:03:38.
#[tokio::test(start_paused = true)]
async fn a_successful_recenter_restarts_guiding_on_a_fresh_star() {
    let mut rig = recenter_rig().await;
    rig.solves_off_by_arcsec(&[15.6]);

    rig.recenter().await;

    let calls = rig.ops.calls();
    let stopped = calls.iter().position(|c| c == "guider_stop");
    let fresh_star = calls.iter().rposition(|c| c == "guider_select_fresh_star");
    let started = calls.iter().rposition(|c| c == "guider_start");
    assert!(
        stopped.is_some(),
        "the recenter stops the guider; calls={calls:?}"
    );
    assert!(
        fresh_star.is_some() && started.is_some() && stopped < fresh_star && fresh_star < started,
        "guiding is started again on a fresh star after the recenter; calls={calls:?}"
    );
    assert!(rig.ops.guiding.load(Ordering::SeqCst), "the guider guides");
    assert!(
        rig.run_guiding_armed().await,
        "the run's guiding is armed again, so a lost star is noticed"
    );
    assert!(!rig.events().iter().any(is_pause), "nothing pauses the run");
}

/// Finding 37: the 22:34 recenter solved 66" and then 30.6" off with a 15"
/// tolerance, gave up after 3 attempts, said the run continues, and released
/// the camera with guiding stopped. OIII_0016 and 0017 were shot unguided.
#[tokio::test(start_paused = true)]
async fn a_recenter_that_does_not_converge_still_restarts_guiding() {
    let mut rig = recenter_rig().await;
    rig.solves_off_by_arcsec(&[66.2, 45.0, 30.6]);

    rig.recenter().await;

    let calls = rig.ops.calls();
    assert_eq!(
        rig.ops.call_count("plate_solve"),
        3,
        "three attempts; calls={calls:?}"
    );
    assert!(
        calls.iter().any(|c| c == "guider_start"),
        "guiding is started again after a recenter that did not converge; calls={calls:?}"
    );
    assert!(rig.ops.guiding.load(Ordering::SeqCst), "the guider guides");
    assert!(rig.run_guiding_armed().await);
    assert!(!rig.events().iter().any(is_pause), "nothing pauses the run");
}

/// A guider that cannot find a star after the recenter is a notice: the run
/// images on unguided and tries again later, and nothing pauses it.
#[tokio::test(start_paused = true)]
async fn a_guider_that_does_not_come_back_is_a_notice_and_the_run_goes_on() {
    let mut rig = recenter_rig().await;
    rig.solves_off_by_arcsec(&[15.6]);
    rig.ops.no_guide_star.store(true, Ordering::SeqCst);

    rig.recenter().await;

    let events = rig.events();
    assert!(!events.iter().any(is_pause), "nothing pauses the run");
    assert!(
        events.iter().any(|event| matches!(
            event,
            ExecutorEvent::NoticedWarning { message, .. } if message.contains("unguided")
        )),
        "the operator is told the run images unguided; events={events:?}"
    );
    assert!(
        rig.dispatcher
            .rig
            .trigger_state
            .read()
            .await
            .guiding
            .is_unguided(),
        "the run images unguided and retries guiding before later frames"
    );
}

/// Finding 45: paused at 23:25:15, the recenter took another exposure at
/// 23:25:23 and could have slewed again had it solved. A pause ends the
/// recenter before its next frame or correction, and the run stays paused
/// without a recenter failure.
#[tokio::test(start_paused = true)]
async fn a_pause_stops_the_recenter_before_its_next_frame_or_slew() {
    let mut rig = recenter_rig().await;
    rig.solves_off_by_arcsec(&[420.0, 420.0, 420.0]);
    let ops = rig.ops.clone();
    let run = rig.run.clone();
    // The operator pauses while the first attempt's frame is being solved.
    let pauser = tokio::spawn(async move {
        while ops.call_count("plate_solve") == 0 {
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
        run.pause_from(Some("operator"));
    });

    rig.recenter().await;
    pauser.await.unwrap();

    let calls = rig.ops.calls();
    assert_eq!(
        rig.ops.call_count("camera_exposure"),
        1,
        "no frame after the pause; calls={calls:?}"
    );
    assert_eq!(
        rig.ops.call_count("mount_slew"),
        0,
        "no correction slew after the pause; calls={calls:?}"
    );
    assert!(
        !rig.events().iter().any(|event| matches!(
            event,
            ExecutorEvent::RunHeld { message } if message.contains("recenter failed")
        )),
        "a pause is not a failed recenter"
    );
    assert!(
        rig.dispatcher
            .rig
            .trigger_state
            .read()
            .await
            .guiding
            .resume_pending(),
        "guiding starts again before the first light frame after the resume"
    );
}

/// Finding 44: at 23:23:44 a 7' recenter slew turned the NYX-101 from west to
/// east of the pier, 50 minutes before the planned flip. No flip handling
/// ran, the flip count stayed 0 and centering carried on. A side change the
/// run did not plan is counted as a flip, and the run solves, recenters and
/// restarts guiding as after one.
#[tokio::test(start_paused = true)]
async fn a_recenter_that_turns_the_mount_over_is_handled_as_a_flip() {
    let mut rig = recenter_rig().await;
    rig.ops.flip_on_slew.store(true, Ordering::SeqCst);
    rig.solves_off_by_arcsec(&[420.0]);

    rig.recenter().await;

    let events = rig.events();
    assert!(
        events.iter().any(|event| matches!(
            event,
            ExecutorEvent::MeridianFlipOutcome {
                outcome: crate::meridian_flip_executor::FlipOutcome::PierChanged,
                ..
            }
        )),
        "the side change is counted as the run's flip; events={events:?}"
    );
    assert!(
        events.iter().any(|event| matches!(
            event,
            ExecutorEvent::Warning { message } if message.contains("pier")
        )),
        "the operator is told the mount changed sides; events={events:?}"
    );
    assert!(!events.iter().any(is_pause), "nothing pauses the run");
    let calls = rig.ops.calls();
    let flipped_at = calls
        .iter()
        .position(|c| c == "mount_slew:mount")
        .expect("the correction slew");
    assert!(
        calls[flipped_at..].iter().any(|c| c == "plate_solve"),
        "the run solves where the mount points on its new side; calls={calls:?}"
    );
    assert!(
        calls[flipped_at..].iter().any(|c| c == "guider_start"),
        "guiding is started again; calls={calls:?}"
    );
    assert!(rig.run_guiding_armed().await);
}

/// Finding 44, before the slew: the NYX-101 says a correction slew to M42
/// would end east of the pier while it is west. The 7' error is corrected by
/// guide pulses, which never change sides, and the next solve confirms it.
#[tokio::test(start_paused = true)]
async fn a_correction_that_would_turn_the_mount_over_is_made_by_guide_pulses() {
    let mut rig = recenter_rig().await;
    rig.ops.flip_on_slew.store(true, Ordering::SeqCst);
    *rig.ops.destination_side.lock().unwrap() = Some(crate::meridian::PierSide::East);
    rig.solves_off_by_arcsec(&[420.0, 5.0]);

    rig.recenter().await;

    let calls = rig.ops.calls();
    assert_eq!(
        rig.ops.call_count("mount_slew"),
        0,
        "no slew that would turn the mount over; calls={calls:?}"
    );
    let pulsed_ms: u32 = calls
        .iter()
        .filter_map(|c| c.strip_prefix("mount_pulse_guide:mount:South:"))
        .map(|ms| ms.parse::<u32>().unwrap())
        .sum();
    // 70% of 420" at half sidereal (7.52"/s): 39.1 s.
    assert!(
        (38_000..=40_000).contains(&pulsed_ms),
        "the mount is pulsed south toward the target, {pulsed_ms} ms; calls={calls:?}"
    );
    assert_eq!(
        rig.ops.call_count("plate_solve"),
        2,
        "the next frame confirms it"
    );
    let events = rig.events();
    assert!(
        !events
            .iter()
            .any(|event| matches!(event, ExecutorEvent::MeridianFlipOutcome { .. })),
        "the mount stays on its side; events={events:?}"
    );
    assert!(rig.ops.guiding.load(Ordering::SeqCst), "guiding is back");
}

/// Finding 38: the three solves of the 22:34 recenter (66.2", 45.0", 30.6")
/// against a 15" tolerance. Each correction lost most of its gain to the
/// mount's drift during the next 40 s frame and solve, and the attempts ran
/// out at 30.6". With a close-enough multiple of 3 (45") the pointing is
/// accepted with a note instead of failing.
#[tokio::test(start_paused = true)]
async fn a_recenter_that_stops_closing_in_close_enough_is_accepted_with_a_note() {
    let mut rig = recenter_rig().await;
    rig.dispatcher.rig.runtime_config.edit(|config| {
        config.centering_tolerance_arcsec = 15.0;
        config.centering_close_enough_multiple = 3.0;
    });
    rig.solves_off_by_arcsec(&[66.2, 45.0, 30.6]);

    rig.recenter().await;

    let events = rig.events();
    assert!(
        events.iter().any(|event| matches!(
            event,
            ExecutorEvent::Warning { message }
                if message.contains("close enough") && message.contains("30.6")
        )),
        "the operator is told the pointing was accepted as close enough; events={events:?}"
    );
    assert!(
        !events.iter().any(|event| matches!(
            event,
            ExecutorEvent::NoticedWarning { message, .. } if message.contains("did not")
        )),
        "a close-enough recenter is no failure; events={events:?}"
    );
    assert_eq!(rig.ops.call_count("plate_solve"), 3);
    assert_eq!(
        rig.ops.call_count("mount_slew"),
        2,
        "no correction after the third solve"
    );
}

/// Off by default: the same solves still end as a recenter that did not
/// converge, as on the night.
#[tokio::test(start_paused = true)]
async fn close_enough_is_off_by_default() {
    let mut rig = recenter_rig().await;
    rig.dispatcher.rig.runtime_config.edit(|config| {
        config.centering_tolerance_arcsec = 15.0;
    });
    rig.solves_off_by_arcsec(&[66.2, 45.0, 30.6]);

    rig.recenter().await;

    let events = rig.events();
    assert!(
        !events.iter().any(|event| matches!(
            event,
            ExecutorEvent::Warning { message } if message.contains("close enough")
        )),
        "events={events:?}"
    );
}

/// Finding 13: five attempts on M42, of which 2, 4 and 5 did not solve. The
/// failure names the attempts made and how many solved, once.
#[tokio::test(start_paused = true)]
async fn a_failed_centering_counts_its_attempts_once() {
    let rig = recenter_rig().await;
    rig.ops
        .solve_misses
        .lock()
        .unwrap()
        .extend([false, true, false, true, true]);
    rig.solves_off_by_arcsec(&[1200.0, 961.9]);
    let target = rig.dispatcher.rig.target().await;
    let ctx = rig.dispatcher.rig.instruction_context(target, &rig.run);
    let config = crate::CenterConfig {
        max_attempts: 5,
        accuracy_arcsec: Some(15.0),
        ..crate::CenterConfig::run_recenter(true)
    };

    let result = crate::instructions::execute_center(&config, &ctx, None).await;

    let message = result.message.unwrap_or_default();
    assert!(
        message.contains("after 5 attempts, 2 of which solved"),
        "the failure says how many attempts ran and how many solved: {message}"
    );
    assert_eq!(rig.ops.call_count("plate_solve"), 5);
}

/// The frame watch's recenter, to the first frame's solved place rather than
/// the catalog target (the 22:33 recenter on the night came this way): it
/// starts guiding again too.
#[tokio::test(start_paused = true)]
async fn a_frame_watch_recenter_to_the_reference_restarts_guiding() {
    let mut rig = recenter_rig().await;
    rig.solves_off_by_arcsec(&[15.6]);

    let flow = rig
        .dispatcher
        .run_frame_recenter(
            "frame_watch_drift",
            "Frame watch drift",
            super::actions::recenter::FrameReference {
                target_ra_deg: M42_RA_DEG,
                target_dec_deg: M42_DEC_DEG,
                ra_deg: M42_RA_DEG,
                dec_deg: M42_DEC_DEG + 20.0 * ARCSEC,
            },
        )
        .await;
    assert!(matches!(flow, Flow::Next));

    let calls = rig.ops.calls();
    let slew = calls
        .iter()
        .position(|c| c.starts_with("mount_slew"))
        .expect("the recenter slews");
    assert!(
        calls[slew..].iter().any(|c| c == "guider_start"),
        "guiding is started again after the reference recenter; calls={calls:?}"
    );
    assert!(rig.run_guiding_armed().await);
}

/// The owner's rule for solves: a blind solve is only the backup. Every
/// frame of a recenter is solved first around the target, whatever the
/// operator's Blind solve setting says (the bridge's ladder widens and goes
/// blind only when the hinted rungs fail). On 2026-12-16 the rig had Blind
/// solve on.
#[tokio::test(start_paused = true)]
async fn every_recenter_solve_is_hinted_at_the_target() {
    let mut rig = recenter_rig().await;
    rig.solves_off_by_arcsec(&[66.2, 45.0, 30.6]);

    rig.recenter().await;

    let hints = rig.ops.solve_hints.lock().unwrap().clone();
    assert_eq!(hints.len(), 3);
    for (ra, dec) in hints {
        let (ra, dec) = (ra.expect("an RA hint"), dec.expect("a Dec hint"));
        assert!(
            (ra - M42_RA_DEG).abs() < 1e-6 && (dec - M42_DEC_DEG).abs() < 1e-6,
            "hinted at ({ra}, {dec}), not M42"
        );
    }
}

/// The recenter after a long weather hold had the same gap as the drift
/// recenter: a guider the operator had started by hand (the run's guiding not
/// armed) was stopped by the Center's move and never started again.
#[tokio::test(start_paused = true)]
async fn the_recenter_after_a_weather_hold_restarts_guiding() {
    let rig = recenter_rig().await;
    rig.solves_off_by_arcsec(&[15.6]);
    let trigger_mgr = rig.dispatcher.trigger_manager.clone();
    let (event_tx, _events) = broadcast::channel(64);

    super::super::recovery_driver::prepare_imaging_after_weather_hold(
        super::super::recovery_driver::WeatherHoldExit {
            held_secs: crate::executor::WEATHER_HOLD_RECENTER_AFTER_SECS + 60.0,
            shared: &rig.dispatcher.rig.shared,
            trigger_mgr: &trigger_mgr,
            is_canceled: &rig.run.is_canceled,
            event_tx: &event_tx,
        },
    )
    .await;

    let calls = rig.ops.calls();
    let slew = calls
        .iter()
        .position(|c| c.starts_with("mount_slew"))
        .expect("the weather-hold recenter slews");
    assert!(
        calls[slew..].iter().any(|c| c == "guider_start"),
        "guiding is started again after the weather-hold recenter; calls={calls:?}"
    );
    assert!(rig.ops.guiding.load(Ordering::SeqCst));
    assert!(rig.run_guiding_armed().await);
}

fn south_pulse_ms(calls: &[String]) -> u32 {
    calls
        .iter()
        .filter_map(|c| c.strip_prefix("mount_pulse_guide:mount:South:"))
        .map(|ms| ms.parse::<u32>().unwrap())
        .sum()
}

/// Pulses are timed at the guide rate the mount reports. At 1x sidereal
/// (15.04"/s) 70% of the 7' error is 19.5 s of pulses, half what the assumed
/// half-sidereal rate would send.
#[tokio::test(start_paused = true)]
async fn guide_pulses_are_timed_at_the_mounts_own_guide_rate() {
    let mut rig = recenter_rig().await;
    rig.ops.flip_on_slew.store(true, Ordering::SeqCst);
    *rig.ops.destination_side.lock().unwrap() = Some(crate::meridian::PierSide::East);
    let sidereal_deg_per_sec = 15.041 / 3600.0;
    *rig.ops.pulse_support.lock().unwrap() = crate::PulseGuideSupport {
        can_pulse_guide: Some(true),
        guide_rates_deg_per_sec: Some((sidereal_deg_per_sec, sidereal_deg_per_sec)),
    };
    rig.solves_off_by_arcsec(&[420.0, 5.0]);

    rig.recenter().await;

    let calls = rig.ops.calls();
    let pulsed = south_pulse_ms(&calls);
    assert!(
        (19_000..=20_000).contains(&pulsed),
        "pulsed {pulsed} ms at the reported rate; calls={calls:?}"
    );
    assert_eq!(rig.ops.call_count("mount_slew"), 0);
}

/// A mount that reports CanPulseGuide false is not pulsed: the correction
/// slews, the operator is told it may turn the mount over, and a side change
/// is handled as a flip.
#[tokio::test(start_paused = true)]
async fn a_mount_that_cannot_pulse_guide_slews_and_says_it_may_turn_over() {
    let mut rig = recenter_rig().await;
    rig.ops.flip_on_slew.store(true, Ordering::SeqCst);
    *rig.ops.destination_side.lock().unwrap() = Some(crate::meridian::PierSide::East);
    *rig.ops.pulse_support.lock().unwrap() = crate::PulseGuideSupport {
        can_pulse_guide: Some(false),
        guide_rates_deg_per_sec: None,
    };
    rig.solves_off_by_arcsec(&[420.0, 5.0, 5.0]);

    rig.recenter().await;

    let calls = rig.ops.calls();
    assert_eq!(south_pulse_ms(&calls), 0, "no pulses; calls={calls:?}");
    assert!(
        rig.ops.call_count("mount_slew") >= 1,
        "the correction slews"
    );
    let events = rig.events();
    assert!(
        events.iter().any(|event| matches!(
            event,
            ExecutorEvent::Warning { message } if message.contains("does not take guide pulses")
        )),
        "events={events:?}"
    );
    assert!(
        events
            .iter()
            .any(|event| matches!(event, ExecutorEvent::MeridianFlipOutcome { .. })),
        "the side change is handled as a flip; events={events:?}"
    );
}
