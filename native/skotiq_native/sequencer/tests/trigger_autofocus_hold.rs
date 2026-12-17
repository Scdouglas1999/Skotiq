//! What a trigger-fired autofocus does to the run when it fails, driven
//! through a whole executor.

use async_trait::async_trait;
use skotiq_sequencer::{
    AutofocusConfig, DelayConfig, DeviceResult, ExecutorEvent, ExecutorState, ExposureRequest,
    GuidingStatus, ImageData, NodeDefinition, NodeType, NullDeviceOps, SequenceDefinition,
    SequenceExecutor, TriggerState,
};
use skotiq_sequencer::{CameraOps, CoverCalibratorOps, DomeOps, FocuserOps, GuiderOps, MountOps};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// A rig whose guider loses its lock when stopped and never gets it back, the
/// state the 2026-09-14 run was in after its autofocus. Records the calls that
/// matter; everything else answers as `NullDeviceOps` does.
struct DeadGuiderRig {
    inner: NullDeviceOps,
    calls: Mutex<Vec<String>>,
    guiding: AtomicBool,
    loses_star_after_restart: bool,
    /// How long a focuser position read takes, in milliseconds. Zero answers
    /// at once; a real focuser answers over USB or ASCOM in tens to hundreds.
    focuser_read_ms: std::sync::atomic::AtomicU64,
}

impl DeadGuiderRig {
    fn new() -> Self {
        Self {
            inner: NullDeviceOps,
            calls: Mutex::new(Vec::new()),
            guiding: AtomicBool::new(true),
            loses_star_after_restart: false,
            focuser_read_ms: std::sync::atomic::AtomicU64::new(0),
        }
    }

    /// A rig whose guider is not guiding, so a sweep never touches it.
    fn unguided() -> Self {
        let rig = Self::new();
        rig.guiding.store(false, Ordering::SeqCst);
        rig
    }

    fn record(&self, call: impl Into<String>) {
        self.calls.lock().unwrap().push(call.into());
    }

    fn calls(&self) -> Vec<String> {
        self.calls.lock().unwrap().clone()
    }
}

#[async_trait]
impl MountOps for DeadGuiderRig {
    async fn mount_park(&self, id: &str) -> DeviceResult<()> {
        self.record(format!("mount_park:{id}"));
        Ok(())
    }

    // Everything below answers as `NullDeviceOps`.

    async fn mount_slew_to_coordinates(&self, id: &str, ra: f64, dec: f64) -> DeviceResult<()> {
        self.inner.mount_slew_to_coordinates(id, ra, dec).await
    }
    async fn mount_abort_slew(&self, id: &str) -> DeviceResult<()> {
        self.inner.mount_abort_slew(id).await
    }
    async fn mount_get_coordinates(&self, id: &str) -> DeviceResult<(f64, f64)> {
        self.inner.mount_get_coordinates(id).await
    }
    async fn mount_sync(&self, id: &str, ra: f64, dec: f64) -> DeviceResult<()> {
        self.inner.mount_sync(id, ra, dec).await
    }
    async fn mount_unpark(&self, id: &str) -> DeviceResult<()> {
        self.inner.mount_unpark(id).await
    }
    async fn mount_is_slewing(&self, id: &str) -> DeviceResult<bool> {
        self.inner.mount_is_slewing(id).await
    }
    async fn mount_is_parked(&self, id: &str) -> DeviceResult<bool> {
        self.inner.mount_is_parked(id).await
    }
    async fn mount_can_flip(&self, id: &str) -> DeviceResult<bool> {
        self.inner.mount_can_flip(id).await
    }
    async fn mount_side_of_pier(
        &self,
        id: &str,
    ) -> DeviceResult<skotiq_sequencer::meridian::PierSide> {
        self.inner.mount_side_of_pier(id).await
    }
    async fn mount_is_tracking(&self, id: &str) -> DeviceResult<bool> {
        self.inner.mount_is_tracking(id).await
    }
    async fn mount_set_tracking(&self, id: &str, enabled: bool) -> DeviceResult<()> {
        self.inner.mount_set_tracking(id, enabled).await
    }
}

#[async_trait]
impl CameraOps for DeadGuiderRig {
    async fn camera_start_exposure(&self, request: ExposureRequest<'_>) -> DeviceResult<ImageData> {
        let ExposureRequest {
            camera_id: id,
            duration_secs: d,
            ..
        } = request;
        self.record(format!("camera_start_exposure:{id}:{d}"));
        self.inner.camera_start_exposure(request).await
    }
    async fn camera_abort_exposure(&self, id: &str) -> DeviceResult<()> {
        self.inner.camera_abort_exposure(id).await
    }
    async fn camera_set_cooler(&self, id: &str, e: bool, t: f64) -> DeviceResult<()> {
        self.inner.camera_set_cooler(id, e, t).await
    }
    async fn camera_get_temperature(&self, id: &str) -> DeviceResult<f64> {
        self.inner.camera_get_temperature(id).await
    }
    async fn camera_get_cooler_power(&self, id: &str) -> DeviceResult<f64> {
        self.inner.camera_get_cooler_power(id).await
    }
}

#[async_trait]
impl FocuserOps for DeadGuiderRig {
    async fn focuser_move_to(&self, id: &str, p: i32) -> DeviceResult<()> {
        self.inner.focuser_move_to(id, p).await
    }
    async fn focuser_get_position(&self, id: &str) -> DeviceResult<i32> {
        let delay = self.focuser_read_ms.load(Ordering::SeqCst);
        if delay > 0 {
            tokio::time::sleep(Duration::from_millis(delay)).await;
        }
        self.inner.focuser_get_position(id).await
    }
    async fn focuser_is_moving(&self, id: &str) -> DeviceResult<bool> {
        self.inner.focuser_is_moving(id).await
    }
    async fn focuser_get_temperature(&self, id: &str) -> DeviceResult<Option<f64>> {
        self.inner.focuser_get_temperature(id).await
    }
    async fn focuser_halt(&self, id: &str) -> DeviceResult<()> {
        self.inner.focuser_halt(id).await
    }
}

#[async_trait]
impl GuiderOps for DeadGuiderRig {
    async fn guider_get_status(&self) -> DeviceResult<GuidingStatus> {
        let guiding = self.guiding.load(Ordering::SeqCst);
        self.record(format!("guider_get_status->{guiding}"));
        Ok(GuidingStatus {
            is_guiding: guiding,
            stop_reason: None,
            rms_ra: 0.5,
            rms_dec: 0.4,
            rms_total: 0.64,
            pixel_scale: None,
            shown_rms: None,
        })
    }
    async fn guider_start(
        &self,
        _sp: f64,
        _st: f64,
        _sto: f64,
    ) -> DeviceResult<skotiq_sequencer::GuiderStart> {
        self.record("guider_start");
        if self.loses_star_after_restart {
            // The star is held outside the settle bar when the restart answers
            // and lost before the next status read.
            Ok(skotiq_sequencer::GuiderStart::HeldWithoutSettling { rms_pixels: None })
        } else {
            Err(skotiq_sequencer::DeviceError::Timeout(
                "The guider never resumed guiding".into(),
            ))
        }
    }
    async fn guider_stop(&self) -> DeviceResult<()> {
        self.record("guider_stop");
        self.guiding.store(false, Ordering::SeqCst);
        Ok(())
    }
    async fn guider_dither(
        &self,
        p: f64,
        sp: f64,
        st: f64,
        sto: f64,
        ra: bool,
    ) -> DeviceResult<()> {
        self.inner.guider_dither(p, sp, st, sto, ra).await
    }
}

#[async_trait]
impl DomeOps for DeadGuiderRig {
    async fn dome_close(&self, id: &str) -> DeviceResult<()> {
        self.record(format!("dome_close:{id}"));
        Ok(())
    }
    async fn dome_open(&self, id: &str) -> DeviceResult<()> {
        self.inner.dome_open(id).await
    }
    async fn dome_park(&self, id: &str) -> DeviceResult<()> {
        self.inner.dome_park(id).await
    }
    async fn dome_get_shutter_status(&self, id: &str) -> DeviceResult<String> {
        self.inner.dome_get_shutter_status(id).await
    }
}

#[async_trait]
impl CoverCalibratorOps for DeadGuiderRig {
    async fn cover_calibrator_close_cover(&self, id: &str) -> DeviceResult<()> {
        self.record(format!("cover_close:{id}"));
        Ok(())
    }
    async fn cover_calibrator_open_cover(&self, id: &str) -> DeviceResult<()> {
        self.inner.cover_calibrator_open_cover(id).await
    }
    async fn cover_calibrator_halt_cover(&self, id: &str) -> DeviceResult<()> {
        self.inner.cover_calibrator_halt_cover(id).await
    }
    async fn cover_calibrator_calibrator_on(&self, id: &str, b: i32) -> DeviceResult<()> {
        self.inner.cover_calibrator_calibrator_on(id, b).await
    }
    async fn cover_calibrator_calibrator_off(&self, id: &str) -> DeviceResult<()> {
        self.inner.cover_calibrator_calibrator_off(id).await
    }
    async fn cover_calibrator_get_cover_state(&self, id: &str) -> DeviceResult<i32> {
        self.inner.cover_calibrator_get_cover_state(id).await
    }
    async fn cover_calibrator_get_calibrator_state(&self, id: &str) -> DeviceResult<i32> {
        self.inner.cover_calibrator_get_calibrator_state(id).await
    }
    async fn cover_calibrator_get_brightness(&self, id: &str) -> DeviceResult<i32> {
        self.inner.cover_calibrator_get_brightness(id).await
    }
    async fn cover_calibrator_get_max_brightness(&self, id: &str) -> DeviceResult<i32> {
        self.inner.cover_calibrator_get_max_brightness(id).await
    }
}

skotiq_sequencer::forward_device_ops!(DeadGuiderRig => inner: FilterWheelOps, RotatorOps, SafetyOps, PlateSolveOps, FrameStoreOps, OperatorNotifyOps, ConnectionOps, SiteOps);

/// What the run looked like once the arm had acted on the sweep's verdict.
struct Outcome {
    state: ExecutorState,
    calls: Vec<String>,
    messages: Vec<String>,
}

/// A long run on `rig` with the shipped autofocus failure policy, started,
/// with a listener collecting its Error and Warning messages and noting when a
/// trigger-fired autofocus has been judged.
struct Run {
    executor: SequenceExecutor,
    rig: Arc<DeadGuiderRig>,
    messages: Arc<Mutex<Vec<String>>>,
    judged: Arc<AtomicBool>,
    listener: tokio::task::JoinHandle<()>,
}

impl Run {
    async fn start(rig: Arc<DeadGuiderRig>, exposure_duration: f64) -> Self {
        Self::start_with(
            rig,
            exposure_duration,
            NodeType::Delay(DelayConfig { seconds: 600.0 }),
        )
        .await
    }

    /// [`Self::start`] running `node` instead of a long wait.
    async fn start_with(rig: Arc<DeadGuiderRig>, exposure_duration: f64, node: NodeType) -> Self {
        let mut executor = SequenceExecutor::new();
        executor.set_device_ops(rig.clone());
        // Frames are handed to the rig's save_fits, which writes nothing.
        executor.set_save_path(Some(std::env::temp_dir().join("trigger-autofocus-hold")));
        executor.set_devices(skotiq_sequencer::AssignedDevices {
            camera_id: Some("cam-1".to_string()),
            mount_id: Some("mount-1".to_string()),
            focuser_id: Some("focuser-1".to_string()),
            ..Default::default()
        });
        // Library defaults except what keeps the test short. Guiding is
        // stopped for the sweep (the owner's setting); the failure action and
        // the HFR tolerance stay at their shipped defaults.
        executor
            .handle()
            .update_run_config(|config| {
                config.autofocus = Some(AutofocusConfig {
                    disable_guiding_during_af: true,
                    number_of_attempts: 1,
                    steps_out: 2,
                    exposure_duration,
                    focuser_settle_time_ms: 0,
                    ..AutofocusConfig::default()
                })
            })
            .await
            .unwrap();
        let mut sequence = SequenceDefinition::new("Trigger autofocus".to_string());
        sequence.nodes.push(NodeDefinition {
            id: "wait".to_string(),
            name: "Long wait".to_string(),
            node_type: node,
            enabled: true,
            children: vec![],
        });
        sequence.root_node_id = Some("wait".to_string());
        executor.load_sequence(sequence).expect("sequence loads");
        let mut events = executor.handle().subscribe();
        executor.start().await.expect("run starts");

        let messages = Arc::new(Mutex::new(Vec::new()));
        let judged = Arc::new(AtomicBool::new(false));
        let listener = {
            let messages = messages.clone();
            let judged = judged.clone();
            tokio::spawn(async move {
                loop {
                    match events.recv().await {
                        Ok(ExecutorEvent::NodeCompleted { id, .. })
                            if id.starts_with("trigger:") && id.ends_with(":autofocus") =>
                        {
                            judged.store(true, Ordering::SeqCst);
                        }
                        Ok(ExecutorEvent::Error { message })
                        | Ok(ExecutorEvent::RunHeld { message })
                        | Ok(ExecutorEvent::StepProblem { message })
                        | Ok(
                            ExecutorEvent::Warning { message }
                            | ExecutorEvent::NoticedWarning { message, .. },
                        ) => {
                            messages.lock().unwrap().push(message);
                        }
                        Ok(_) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                        Err(_) => break,
                    }
                }
            })
        };
        Run {
            executor,
            rig,
            messages,
            judged,
            listener,
        }
    }

    /// Wait until the monitor has polled the guider twice, so a guider that
    /// reports guiding is armed before a refocus is forced.
    async fn wait_for_guider_polls(&self) {
        wait_until(
            Duration::from_secs(10),
            "monitor never polled the guider",
            || {
                self.rig
                    .calls()
                    .iter()
                    .filter(|c| c.starts_with("guider_get_status"))
                    .count()
                    >= 2
            },
        )
        .await;
    }

    async fn wait_until_judged(&self) {
        // A guider that never comes back is given two minutes to settle
        // before the sweep is judged.
        wait_until(
            Duration::from_secs(180),
            "the trigger autofocus never finished",
            || self.judged.load(Ordering::SeqCst),
        )
        .await;
        // Let the arm act on the verdict.
        tokio::time::sleep(Duration::from_secs(3)).await;
    }

    async fn finish(mut self) -> Outcome {
        let state = self.executor.get_state().await;
        let calls = self.rig.calls();
        let _ = self.executor.stop().await;
        self.listener.abort();
        let messages = self.messages.lock().unwrap().clone();
        Outcome {
            state,
            calls,
            messages,
        }
    }
}

async fn wait_until(timeout: Duration, what: &str, done: impl Fn() -> bool) {
    let deadline = tokio::time::Instant::now() + timeout;
    while !done() {
        assert!(tokio::time::Instant::now() < deadline, "{what}");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

/// Force a trigger-fired autofocus on a guiding run with `seed` applied to the
/// trigger state, and report what the run did once the sweep was judged.
async fn run_trigger_autofocus(
    rig: Arc<DeadGuiderRig>,
    seed: impl FnOnce(&mut TriggerState) + Send + 'static,
) -> Outcome {
    let run = Run::start(rig, 0.01).await;
    run.wait_for_guider_polls().await;
    run.executor.handle().update_trigger_state(seed).await;
    run.wait_until_judged().await;
    run.finish().await
}

fn parked_or_closed(calls: &[String]) -> bool {
    calls.iter().any(|c| {
        c.starts_with("mount_park") || c.starts_with("cover_close") || c.starts_with("dome_close")
    })
}

fn is_guiding_not_back_notice(message: &str) -> bool {
    message.contains("Guiding did not come back after autofocus")
}

/// A trigger autofocus that cannot restart the guider tells the operator and
/// the run carries on: a guiding problem notifies and never pauses a run
/// (owner rule). On 2026-12-16 this hold paused a run after a sweep that had
/// found focus, while PHD2 was guiding as well as before it.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_dead_guider_after_trigger_autofocus_is_told_and_the_run_carries_on() {
    let rig = Arc::new(DeadGuiderRig::new());
    let outcome = run_trigger_autofocus(rig, |ts| {
        // Force the HFR trigger, then give it the reference an HFR-degraded
        // firing has: frames 1.2x soft, well inside the 1.6x keep-imaging
        // tolerance. (Invalidation clears the baseline, so it goes first.)
        ts.invalidate_autofocus("test: force a refocus");
        ts.latches.baseline_hfr = Some(2.0);
        ts.latches.current_hfr = Some(2.4);
    })
    .await;
    let Outcome {
        state,
        calls,
        messages,
    } = outcome;
    assert!(
        calls.iter().any(|c| c == "guider_stop"),
        "the sweep never stopped the guider, so this test proves nothing; messages={messages:?} \
         calls={calls:?}"
    );
    assert!(
        messages.iter().any(|m| is_guiding_not_back_notice(m)),
        "the operator was not told; messages={messages:?}"
    );
    assert_eq!(
        state,
        ExecutorState::Running,
        "messages={messages:?} calls={calls:?}"
    );
}

/// The same failure with no HFR reference must not park: a dead guider says
/// nothing about who is at the telescope, and the owner forbids parking he did
/// not ask for.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_dead_guider_after_trigger_autofocus_never_parks() {
    let rig = Arc::new(DeadGuiderRig::new());
    let outcome = run_trigger_autofocus(rig, |ts| {
        ts.invalidate_autofocus("test: force a refocus");
    })
    .await;
    let Outcome {
        state,
        calls,
        messages,
    } = outcome;
    assert!(
        calls.iter().any(|c| c == "guider_stop"),
        "the sweep never stopped the guider, so this test proves nothing; messages={messages:?} \
         calls={calls:?}"
    );
    assert!(
        !parked_or_closed(&calls),
        "a dead guider parked the rig; messages={messages:?} calls={calls:?}"
    );
    assert_eq!(
        state,
        ExecutorState::Running,
        "messages={messages:?} calls={calls:?}"
    );
}

/// An operator Stop in the middle of a trigger-fired autofocus is a stop. It
/// must not be judged as a failed autofocus: the operator asked the run
/// to end, not the rig to be parked and closed.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn stopping_during_a_trigger_autofocus_never_parks() {
    let rig = Arc::new(DeadGuiderRig::unguided());
    let mut run = Run::start(rig.clone(), 2.0).await;
    run.executor
        .handle()
        .update_trigger_state(|ts| ts.invalidate_autofocus("test: force a refocus"))
        .await;
    wait_until(
        Duration::from_secs(20),
        "the sweep never took an exposure",
        || {
            rig.calls()
                .iter()
                .any(|c| c.starts_with("camera_start_exposure"))
        },
    )
    .await;
    let _ = run.executor.stop().await;
    // Give anything the arm starts after the stop time to reach the rig.
    tokio::time::sleep(Duration::from_secs(3)).await;
    let calls = rig.calls();
    let messages = run.messages.lock().unwrap().clone();
    run.listener.abort();
    assert!(
        !parked_or_closed(&calls),
        "an operator Stop parked the rig; messages={messages:?} calls={calls:?}"
    );
}

/// A refocus the trigger could not even start, because another autofocus (a
/// manual one, or a backlash calibration) held the camera and focuser, never
/// moved anything. It says nothing about focus and must not park the rig.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_trigger_autofocus_turned_away_at_the_gate_never_parks() {
    let rig = Arc::new(DeadGuiderRig::unguided());
    let run = Run::start(rig, 0.01).await;
    let held = run
        .executor
        .handle()
        .admissions()
        .try_admit(skotiq_sequencer::AdmissionClass::Focus)
        .expect("nothing else holds this executor's focus admission");
    run.executor
        .handle()
        .update_trigger_state(|ts| ts.invalidate_autofocus("test: force a refocus"))
        .await;
    wait_until(
        Duration::from_secs(20),
        "the trigger's refocus was not turned away by the held focus admission",
        || {
            run.messages
                .lock()
                .unwrap()
                .iter()
                .any(|m| m.contains("This refocus was skipped"))
        },
    )
    .await;
    // Let anything the arm does next reach the rig.
    tokio::time::sleep(Duration::from_secs(3)).await;
    drop(held);
    let Outcome {
        state,
        calls,
        messages,
    } = run.finish().await;
    assert!(
        !parked_or_closed(&calls),
        "a refocus that never started parked the rig; state={state:?} messages={messages:?} \
         calls={calls:?}"
    );
}

/// Lights carry on after a trigger autofocus leaves the guider dead, the run
/// imaging unguided until guiding is back.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn lights_carry_on_after_a_trigger_autofocus_leaves_the_guider_dead() {
    let rig = Arc::new(DeadGuiderRig::new());
    rig.focuser_read_ms.store(400, Ordering::SeqCst);
    let run = Run::start_with(
        rig.clone(),
        0.01,
        NodeType::TakeExposure(skotiq_sequencer::ExposureConfig {
            count: 500,
            duration_secs: 1.0,
            frame_type: skotiq_sequencer::FrameType::Light,
            ..Default::default()
        }),
    )
    .await;
    run.wait_for_guider_polls().await;
    wait_until(Duration::from_secs(20), "no light was ever taken", || {
        rig.calls()
            .iter()
            .any(|c| c == "camera_start_exposure:cam-1:1")
    })
    .await;
    run.executor
        .handle()
        .update_trigger_state(|ts| ts.invalidate_autofocus("test: force a refocus"))
        .await;
    run.wait_until_judged().await;
    let Outcome {
        state,
        calls,
        messages,
    } = run.finish().await;
    assert!(
        calls.iter().any(|c| c == "guider_stop"),
        "the sweep never stopped the guider, so this test proves nothing; messages={messages:?} \
         calls={calls:?}"
    );
    assert_eq!(state, ExecutorState::Running, "messages={messages:?}");
    let last_sweep_frame = calls
        .iter()
        .rposition(|c| c == "camera_start_exposure:cam-1:0.01")
        .expect("the sweep took frames");
    assert!(
        calls[last_sweep_frame..]
            .iter()
            .any(|c| c == "camera_start_exposure:cam-1:1"),
        "no light started after the sweep; messages={messages:?} calls={calls:?}"
    );
    assert!(
        messages.iter().any(|m| is_guiding_not_back_notice(m)),
        "the operator was not told; messages={messages:?}"
    );
}

/// A Stop pressed while a trigger autofocus waits for the guider to settle
/// after its sweep must stop the run promptly. The run's end waits for the
/// trigger action to finish, and the wait for a guider that never comes back
/// ran its full two minutes first, holding the operator's Stop the whole time.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn stopping_while_the_guider_is_awaited_after_a_sweep_is_prompt() {
    let rig = Arc::new(DeadGuiderRig {
        loses_star_after_restart: true,
        ..DeadGuiderRig::new()
    });
    let mut run = Run::start(rig.clone(), 0.01).await;
    run.wait_for_guider_polls().await;
    run.executor
        .handle()
        .update_trigger_state(|ts| ts.invalidate_autofocus("test: force a refocus"))
        .await;
    wait_until(
        Duration::from_secs(60),
        "the sweep never tried to restart the guider",
        || rig.calls().iter().any(|c| c == "guider_start"),
    )
    .await;
    wait_until(
        Duration::from_secs(10),
        "the sweep never waited for the unsettled guider after restart",
        || {
            rig.calls()
                .split(|call| call == "guider_start")
                .next_back()
                .is_some_and(|after| after.iter().any(|call| call == "guider_get_status->false"))
        },
    )
    .await;

    let started = std::time::Instant::now();
    let stopped = tokio::time::timeout(Duration::from_secs(60), run.executor.stop()).await;
    let took = started.elapsed();
    run.listener.abort();
    let calls = rig.calls();
    assert!(stopped.is_ok(), "Stop had not returned after 60 s");
    assert!(
        took < Duration::from_secs(15),
        "Stop took {took:?} while the autofocus cleanup waited for the guider"
    );
    assert!(
        !parked_or_closed(&calls),
        "an operator Stop parked the rig; calls={calls:?}"
    );
}
