//! What each simulated rig device answers through its handle, against a
//! recorded trace.
//!
//! One script per device runs every operation connected, after a disconnect,
//! and with each of the device's fault keys armed to fire on the operation's
//! first check and on a second one. The trace is the operation and its
//! answer (the error's kind and words). `SKOTIQ_SIM_TRACE=update` rewrites the
//! files in `golden/`; record them only on a commit whose simulator behavior
//! is the reference.

use crate::device::{CameraStatus, DeviceInfo, DeviceKind, DriverType, MountStatus};
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::handle::DeviceHandle;
use crate::device_manager::rig::camera::Camera;
use crate::device_manager::rig::filter_wheel::FilterWheel;
use crate::device_manager::rig::focuser::Focuser;
use crate::device_manager::rig::mount::Mount;
use crate::error::SkotiqError;
use crate::simulator::faults::{self, Effect, FaultSpec, Trigger};
use skotiq_device::{FrameType, GuideDirection, SubFrame};
use std::fmt::Debug;
use std::sync::Arc;
use std::time::{Duration, Instant};

fn info(id: &str, device_type: DeviceKind) -> DeviceInfo {
    DeviceInfo {
        id: id.to_string(),
        name: id.to_string(),
        device_type,
        driver_type: DriverType::Simulator,
        description: String::new(),
        driver_version: String::new(),
        serial_number: None,
        unique_id: None,
        display_name: id.to_string(),
    }
}

/// An error as the application sees it: the FFI error a device operation
/// becomes, and the failure the run is told about.
trait Observed {
    fn observed(self) -> String;
}

impl Observed for DeviceOpError {
    fn observed(self) -> String {
        let run = crate::device_manager::capture::sequencer_error::<DeviceOpError>(
            skotiq_sequencer::DeviceKind::Camera,
        )(self.clone());
        let run = format!("{run:?}");
        let run = run
            .split(['(', ' '])
            .next()
            .expect("a split has a first piece")
            .to_string();
        format!("{:?} run={run}", SkotiqError::from(self))
    }
}

impl Observed for SkotiqError {
    fn observed(self) -> String {
        format!("{self:?}")
    }
}

impl Observed for skotiq_device::DriverError {
    fn observed(self) -> String {
        format!("{:?}: {self}", self.kind())
    }
}

impl Observed for String {
    fn observed(self) -> String {
        self
    }
}

fn answer<T: Debug, E: Observed>(result: Result<T, E>) -> String {
    match result {
        Ok(value) => format!("ok {value:?}"),
        Err(error) => format!("err {}", error.observed()),
    }
}

/// An answer and whether it took a second or more.
async fn timed<F: std::future::Future<Output = String>>(call: F) -> String {
    let started = Instant::now();
    let answer = match tokio::time::timeout(Duration::from_secs(5), call).await {
        Ok(answer) => answer,
        Err(_) => "still running after 5 s".to_string(),
    };
    if started.elapsed() >= Duration::from_secs(1) {
        format!("{answer} [slow]")
    } else {
        answer
    }
}

fn arm(key: &str, first: bool) {
    let trigger = if first {
        Trigger::Times(1)
    } else {
        Trigger::AfterCalls(1)
    };
    faults::arm(
        key,
        FaultSpec::new(trigger, Effect::Error(format!("injected {key}"))),
    );
}

fn check(name: &str, golden: &str, trace: &[String]) {
    let recorded = trace.join("\n") + "\n";
    if std::env::var("SKOTIQ_SIM_TRACE").as_deref() == Ok("update") {
        let path = format!(
            "{}/src/simulator/driver/golden/{name}",
            env!("CARGO_MANIFEST_DIR")
        );
        std::fs::write(&path, &recorded).expect("write the simulator trace");
        println!("wrote {path}");
        return;
    }
    let golden = golden.replace("\r\n", "\n");
    if recorded != golden {
        for (number, (now, then)) in recorded.lines().zip(golden.lines()).enumerate() {
            if now != then {
                panic!(
                    "{name}: line {} differs\n  recorded: {now}\n  golden:   {then}\nfull trace:\n{recorded}",
                    number + 1
                );
            }
        }
        panic!("{name}: the traces differ in length\nfull trace:\n{recorded}");
    }
}

/// The fault keys a script arms, each before each operation, and the
/// operation's answer.
async fn fault_matrix<Op, Fut, Prep, PrepFut>(
    trace: &mut Vec<String>,
    keys: &[&str],
    ops: &[&'static str],
    prepare: Prep,
    run: Op,
) where
    Prep: Fn(&'static str) -> PrepFut,
    PrepFut: std::future::Future<Output = ()>,
    Op: Fn(&'static str) -> Fut,
    Fut: std::future::Future<Output = String>,
{
    for key in keys {
        for first in [true, false] {
            for op in ops {
                faults::clear_all();
                prepare(op).await;
                arm(key, first);
                let which = if first { "first" } else { "second" };
                trace.push(format!("{key} {which} > {op}: {}", timed(run(op)).await));
            }
        }
    }
    faults::clear_all();
}

fn camera_status(s: &CameraStatus) -> String {
    format!(
        "connected={} state={:?} cooler_on={:?} target={:?} temp_known={} gain={:?} \
         offset={:?} bin={}x{} sensor={}x{} px={}x{} max_adu={} sat={:?} can_cool={} \
         gain_ctl={} offset_ctl={}",
        s.connected,
        s.state,
        s.cooler_on,
        s.target_temp,
        s.sensor_temp.is_some(),
        s.gain,
        s.offset,
        s.bin_x,
        s.bin_y,
        s.sensor_width,
        s.sensor_height,
        s.pixel_size_x,
        s.pixel_size_y,
        s.max_adu,
        s.saturation_adu,
        s.can_cool,
        s.can_set_gain,
        s.can_set_offset,
    )
}

const CAMERA: &str = crate::simulator::camera::SIM_IMAGING_CAMERA_ID;

async fn reset_camera(connected: bool) {
    use crate::simulator::camera::{
        get_sim_camera_for, sim_imaging_camera_traits, SimulatedCamera,
    };
    crate::simulator::camera::reset_sim_camera_bus();
    crate::simulator::camera::clear_sim_exposure().await;
    let mut camera = SimulatedCamera::imaging_camera(sim_imaging_camera_traits());
    camera.status.connected = connected;
    *get_sim_camera_for(CAMERA).write().await = camera;
}

fn camera_handle() -> Arc<dyn Camera> {
    match crate::simulator::driver::handle(&info(CAMERA, DeviceKind::Camera)) {
        Some(DeviceHandle::Camera(camera)) => camera,
        _ => panic!("a simulated camera handle"),
    }
}

async fn start(camera: &dyn Camera) -> String {
    answer(
        camera
            .start_exposure(
                0.05,
                Some(150),
                Some(15),
                2,
                2,
                Some(SubFrame {
                    start_x: 0,
                    start_y: 0,
                    width: 64,
                    height: 64,
                }),
                FrameType::Light,
            )
            .await,
    )
}

async fn download(camera: &dyn Camera) -> String {
    match crate::device_manager::rig::camera::download(
        camera,
        CAMERA,
        &crate::device_manager::rig::camera::ExposureAborts::new(),
    )
    .await
    {
        Ok(frame) => {
            let meta = &frame.metadata;
            format!(
                "ok {}x{} bits={} bayer={:?} exptime={} gain={:?} offset={:?} bin={}x{} \
                 subframe={:?} temp_known={}",
                frame.width,
                frame.height,
                frame.bits_per_pixel,
                frame.bayer_pattern,
                meta.exposure_time,
                meta.gain,
                meta.offset,
                meta.bin_x,
                meta.bin_y,
                meta.subframe,
                meta.temperature.is_some(),
            )
        }
        Err(error) => format!("err {}", error.observed()),
    }
}

async fn camera_op(camera: &dyn Camera, op: &str) -> String {
    match op {
        "heartbeat" => answer(camera.heartbeat().await.map_err(|e| e.to_string())),
        "identity" => format!("{:?}", camera.identity().await),
        "status" => answer(camera.status().await.map(|s| camera_status(&s))),
        "describe" => answer(camera.describe(CAMERA).await),
        "recommended_settings" => answer(camera.recommended_settings().await),
        "set_gain" => answer(camera.set_gain(200).await),
        "set_offset" => answer(camera.set_offset(20).await),
        "use_readout_mode" => answer(camera.use_readout_mode("Fast").await),
        "set_cooler" => answer(camera.set_cooler(true, Some(-10.0)).await),
        "start" => start(camera).await,
        "is_exposure_complete" => answer(camera.is_exposure_complete().await),
        "download" => download(camera).await,
        "abort" => answer(
            crate::device_manager::rig::camera::abort(
                camera,
                &crate::device_manager::rig::camera::ExposureAborts::new(),
            )
            .await,
        ),
        "capture_preview" => answer(camera.capture_preview().await.map(|bytes| bytes.len())),
        "take_notices" => format!("{:?}", camera.take_notices().await),
        "retained_captures" => format!("{:?}", camera.retained_captures().await),
        "retrieve_capture" => answer(camera.retrieve_capture("DCIM/1.RAF").await.map(|_| ())),
        other => panic!("no camera op {other}"),
    }
}

const CAMERA_OPS: &[&str] = &[
    "heartbeat",
    "identity",
    "status",
    "describe",
    "recommended_settings",
    "set_gain",
    "set_offset",
    "use_readout_mode",
    "set_cooler",
    "start",
    "is_exposure_complete",
    "download",
    "abort",
    "capture_preview",
    "take_notices",
    "retained_captures",
    "retrieve_capture",
];

#[tokio::test]
async fn the_simulated_camera_answers_as_recorded() {
    let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
    faults::clear_all();
    let mut trace = Vec::new();
    let camera = camera_handle();

    trace.push("# connected".to_string());
    reset_camera(true).await;
    for op in CAMERA_OPS {
        trace.push(format!("> {op}: {}", camera_op(&*camera, op).await));
    }
    trace.push("# an exposure".to_string());
    reset_camera(true).await;
    trace.push(format!("> start: {}", start(&*camera).await));
    trace.push(format!(
        "> status: {}",
        answer(camera.status().await.map(|s| camera_status(&s)))
    ));
    trace.push(format!(
        "> is_exposure_complete: {}",
        camera_op(&*camera, "is_exposure_complete").await
    ));
    trace.push(format!("> download early: {}", download(&*camera).await));
    tokio::time::sleep(Duration::from_millis(120)).await;
    trace.push(format!(
        "> is_exposure_complete: {}",
        camera_op(&*camera, "is_exposure_complete").await
    ));
    trace.push(format!("> download: {}", download(&*camera).await));
    trace.push(format!("> download again: {}", download(&*camera).await));
    trace.push(format!("> start: {}", start(&*camera).await));
    trace.push(format!("> abort: {}", camera_op(&*camera, "abort").await));
    trace.push(format!("> download: {}", download(&*camera).await));

    trace.push("# never connected".to_string());
    reset_camera(false).await;
    for op in CAMERA_OPS {
        trace.push(format!("> {op}: {}", camera_op(&*camera, op).await));
    }
    trace.push("# disconnected".to_string());
    reset_camera(true).await;
    trace.push(format!(
        "> disconnect: {}",
        answer(camera.disconnect().await)
    ));
    for op in CAMERA_OPS {
        trace.push(format!("> {op}: {}", camera_op(&*camera, op).await));
    }

    trace.push("# faults".to_string());
    let prepare = |op: &'static str| {
        let camera = Arc::clone(&camera);
        async move {
            reset_camera(true).await;
            if op == "download" || op == "abort" || op == "is_exposure_complete" {
                start(&*camera).await;
                tokio::time::sleep(Duration::from_millis(120)).await;
            }
        }
    };
    let run = |op: &'static str| {
        let camera = Arc::clone(&camera);
        async move { camera_op(&*camera, op).await }
    };
    fault_matrix(
        &mut trace,
        &[
            "camera.start",
            "camera.exposure_status",
            "camera.status",
            "camera.download",
            "camera.command",
        ],
        CAMERA_OPS,
        prepare,
        run,
    )
    .await;

    trace.push("# unplugged".to_string());
    reset_camera(true).await;
    faults::arm(
        "camera.status",
        FaultSpec::new(Trigger::Times(1), Effect::Unplug { reorder: false }),
    );
    for op in ["status", "heartbeat", "status"] {
        trace.push(format!("> {op}: {}", camera_op(&*camera, op).await));
    }
    trace.push("# lost its handle".to_string());
    reset_camera(true).await;
    faults::arm(
        "camera.status",
        FaultSpec::new(Trigger::Times(1), Effect::NotConnected),
    );
    trace.push(format!("> status: {}", camera_op(&*camera, "status").await));

    faults::clear_all();
    reset_camera(false).await;
    check("camera.txt", include_str!("golden/camera.txt"), &trace);
}

fn mount_status(s: &MountStatus) -> String {
    let mut availability: Vec<String> = s
        .availability
        .iter()
        .map(|(key, value)| format!("{key}={value:?}"))
        .collect();
    availability.sort();
    format!(
        "connected={} tracking={} slewing={} parked={} at_home={:?} pier={:?} ra={:.1} \
         dec={:.1} alt_known={} az_known={} lst_known={} rate={:?} can_park={} can_slew={} \
         can_sync={} can_pulse={} can_rate={} availability=[{}]",
        s.connected,
        s.tracking,
        s.slewing,
        s.parked,
        s.at_home,
        s.side_of_pier,
        s.right_ascension,
        s.declination,
        s.altitude.is_some(),
        s.azimuth.is_some(),
        s.sidereal_time.is_some(),
        s.tracking_rate,
        s.can_park,
        s.can_slew,
        s.can_sync,
        s.can_pulse_guide,
        s.can_set_tracking_rate,
        availability.join(" "),
    )
}

const MOUNT: &str = "sim_mount_1";

async fn reset_mount(connected: bool, parked: bool) {
    use crate::simulator::mount::{get_sim_mount, SimulatedMount};
    crate::simulator::mount::cancel_sim_slew().await;
    crate::simulator::mount::clear_sim_park_position();
    crate::simulator::guiding::reset_sim_guide_offset().await;
    let mut mount = SimulatedMount::default();
    mount.status.connected = connected;
    mount.status.parked = parked;
    *get_sim_mount().write().await = mount;
}

fn mount_handle() -> Arc<dyn Mount> {
    match crate::simulator::driver::handle(&info(MOUNT, DeviceKind::Mount)) {
        Some(DeviceHandle::Mount(mount)) => mount,
        _ => panic!("a simulated mount handle"),
    }
}

async fn mount_op(mount: &dyn Mount, op: &str) -> String {
    match op {
        "heartbeat" => answer(mount.heartbeat().await.map_err(|e| e.to_string())),
        "identity" => format!("{:?}", mount.identity().await),
        "status" => answer(mount.status().await.map(|s| mount_status(&s))),
        "coordinates" => answer(
            mount
                .coordinates()
                .await
                .map(|(ra, dec)| format!("{ra:.3} {dec:.3}")),
        ),
        "slew" => answer(mount.slew(1.0, 10.0).await),
        "slew_alt_az" => answer(mount.slew_alt_az(45.0, 180.0).await),
        "abort" => answer(mount.abort().await),
        "move_axis" => answer(mount.move_axis(0, 0.5).await),
        "move_axis stop" => answer(mount.move_axis(0, 0.0).await),
        "park" => answer(mount.park().await),
        "unpark" => answer(mount.unpark().await),
        "find_home" => answer(mount.find_home().await),
        "can_find_home" => answer(mount.can_find_home().await),
        "set_park" => answer(mount.set_park().await),
        "can_set_park" => answer(mount.can_set_park().await),
        "sync" => answer(mount.sync(2.0, 20.0).await),
        "set_tracking" => answer(mount.set_tracking(true).await),
        "set_tracking off" => answer(mount.set_tracking(false).await),
        "pulse_guide" => answer(mount.pulse_guide(GuideDirection::North, 1500).await),
        "set_tracking_rate" => answer(mount.set_tracking_rate(1).await),
        "set_tracking_rate 9" => answer(mount.set_tracking_rate(9).await),
        "site" => answer(mount.site().await),
        "set_site" => answer(
            mount
                .set_site(crate::device::MountSite {
                    latitude_deg: 40.0,
                    longitude_deg: -75.0,
                    elevation_m: Some(100.0),
                })
                .await,
        ),
        "time" => answer(mount.time().await.map(|t| t.utc_offset_hours)),
        "set_time" => answer(
            mount
                .set_time(crate::device::MountTimeInfo {
                    utc_unix_seconds: 1_794_000_000,
                    utc_offset_hours: -5.0,
                })
                .await,
        ),
        "site_capabilities" => answer(mount.site_capabilities().await),
        "capabilities" => answer(mount.capabilities(MOUNT).await),
        other => panic!("no mount op {other}"),
    }
}

const MOUNT_OPS: &[&str] = &[
    "heartbeat",
    "identity",
    "status",
    "coordinates",
    "unpark",
    "slew",
    "slew",
    "sync",
    "park",
    "set_park",
    "find_home",
    "abort",
    "status",
    "set_tracking",
    "set_tracking_rate",
    "set_tracking_rate 9",
    "status",
    "move_axis",
    "status",
    "move_axis stop",
    "pulse_guide",
    "sync",
    "coordinates",
    "can_find_home",
    "can_set_park",
    "set_park",
    "slew_alt_az",
    "site",
    "set_site",
    "time",
    "set_time",
    "site_capabilities",
    "capabilities",
    "set_tracking off",
    "abort",
    "park",
    "status",
];

const MOUNT_FAULT_OPS: &[&str] = &[
    "status",
    "coordinates",
    "slew",
    "slew_alt_az",
    "abort",
    "move_axis",
    "park",
    "unpark",
    "find_home",
    "can_find_home",
    "set_park",
    "can_set_park",
    "sync",
    "set_tracking",
    "pulse_guide",
    "set_tracking_rate",
    "set_tracking_rate 9",
    "site",
    "capabilities",
];

#[tokio::test]
async fn the_simulated_mount_answers_as_recorded() {
    let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
    faults::clear_all();
    let state = crate::state::get_state();
    let site = state.get_observer_location().ok().flatten();
    state
        .set_observer_location(None)
        .expect("clear the observer site");
    let mut trace = Vec::new();
    let mount = mount_handle();

    trace.push("# connected".to_string());
    reset_mount(true, true).await;
    for op in MOUNT_OPS {
        trace.push(format!("> {op}: {}", timed(mount_op(&*mount, op)).await));
    }
    trace.push("# never connected".to_string());
    reset_mount(false, false).await;
    for op in MOUNT_OPS {
        trace.push(format!("> {op}: {}", timed(mount_op(&*mount, op)).await));
    }
    trace.push("# disconnected".to_string());
    reset_mount(true, false).await;
    trace.push(format!(
        "> disconnect: {}",
        answer(mount.disconnect().await)
    ));
    for op in [
        "heartbeat",
        "status",
        "slew",
        "abort",
        "pulse_guide",
        "capabilities",
    ] {
        trace.push(format!("> {op}: {}", timed(mount_op(&*mount, op)).await));
    }

    trace.push("# faults".to_string());
    let prepare = |_op: &'static str| async move { reset_mount(true, false).await };
    let run = |op: &'static str| {
        let mount = Arc::clone(&mount);
        async move { mount_op(&*mount, op).await }
    };
    fault_matrix(
        &mut trace,
        &["mount.command", "mount.status"],
        MOUNT_FAULT_OPS,
        prepare,
        run,
    )
    .await;

    trace.push("# unplugged".to_string());
    reset_mount(true, false).await;
    faults::arm(
        "mount.status",
        FaultSpec::new(Trigger::Times(1), Effect::Unplug { reorder: false }),
    );
    for op in ["status", "heartbeat", "status"] {
        trace.push(format!("> {op}: {}", mount_op(&*mount, op).await));
    }

    faults::clear_all();
    reset_mount(false, true).await;
    state
        .set_observer_location(site)
        .expect("restore the observer site");
    check("mount.txt", include_str!("golden/mount.txt"), &trace);
}

const FOCUSER: &str = "sim_focuser_1";

async fn reset_focuser(connected: bool) {
    use crate::simulator::focuser::{get_sim_focuser, SimulatedFocuser};
    crate::simulator::focuser::set_sim_focuser_steps_per_sec(None);
    let mut focuser = SimulatedFocuser::default();
    focuser.status.connected = connected;
    *get_sim_focuser().write().await = focuser;
}

fn focuser_handle() -> Arc<dyn Focuser> {
    match crate::simulator::driver::handle(&info(FOCUSER, DeviceKind::Focuser)) {
        Some(DeviceHandle::Focuser(focuser)) => focuser,
        _ => panic!("a simulated focuser handle"),
    }
}

async fn focuser_op(focuser: &dyn Focuser, op: &str) -> String {
    match op {
        "heartbeat" => answer(focuser.heartbeat().await.map_err(|e| e.to_string())),
        "identity" => format!("{:?}", focuser.identity().await),
        "move_to" => answer(focuser.move_to(26000).await),
        "move_to back" => answer(focuser.move_to(25500).await),
        "move_by" => answer(focuser.move_by(-500).await),
        "halt" => answer(focuser.halt().await),
        "position" => answer(focuser.position().await),
        "is_moving" => answer(focuser.is_moving().await),
        "is_absolute" => answer(focuser.is_absolute().await),
        "temperature" => answer(focuser.temperature().await),
        "travel" => answer(focuser.travel().await),
        "capabilities" => answer(focuser.capabilities(FOCUSER).await),
        other => panic!("no focuser op {other}"),
    }
}

const FOCUSER_OPS: &[&str] = &[
    "heartbeat",
    "identity",
    "position",
    "is_moving",
    "is_absolute",
    "temperature",
    "travel",
    "capabilities",
    "move_to",
    "position",
    "move_by",
    "position",
    "move_to back",
    "position",
    "halt",
    "capabilities",
];

#[tokio::test]
async fn the_simulated_focuser_answers_as_recorded() {
    let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
    faults::clear_all();
    let mut trace = Vec::new();
    let focuser = focuser_handle();

    trace.push("# connected".to_string());
    reset_focuser(true).await;
    for op in FOCUSER_OPS {
        trace.push(format!("> {op}: {}", focuser_op(&*focuser, op).await));
    }
    trace.push("# no travel".to_string());
    reset_focuser(true).await;
    {
        let mut sim = crate::simulator::focuser::get_sim_focuser().write().await;
        sim.status.max_position = None;
    }
    for op in ["travel", "capabilities"] {
        trace.push(format!("> {op}: {}", focuser_op(&*focuser, op).await));
    }
    trace.push("# never connected".to_string());
    reset_focuser(false).await;
    for op in FOCUSER_OPS {
        trace.push(format!("> {op}: {}", focuser_op(&*focuser, op).await));
    }
    trace.push("# disconnected".to_string());
    reset_focuser(true).await;
    trace.push(format!(
        "> disconnect: {}",
        answer(focuser.disconnect().await)
    ));
    for op in ["heartbeat", "position", "move_to", "capabilities"] {
        trace.push(format!("> {op}: {}", focuser_op(&*focuser, op).await));
    }

    trace.push("# faults".to_string());
    let ops: &[&'static str] = &[
        "move_to",
        "move_by",
        "halt",
        "position",
        "is_moving",
        "is_absolute",
        "temperature",
        "travel",
        "capabilities",
    ];
    let prepare = |_op: &'static str| async move { reset_focuser(true).await };
    let run = |op: &'static str| {
        let focuser = Arc::clone(&focuser);
        async move { focuser_op(&*focuser, op).await }
    };
    fault_matrix(
        &mut trace,
        &["focuser.move", "focuser.status", "focuser.command"],
        ops,
        prepare,
        run,
    )
    .await;

    trace.push("# stalled".to_string());
    reset_focuser(true).await;
    faults::arm(
        "focuser.move",
        FaultSpec::new(Trigger::Always, Effect::Stall),
    );
    faults::check("focuser.move")
        .await
        .expect("a stall latches");
    for op in ["move_to", "position", "move_by", "position"] {
        trace.push(format!("> {op}: {}", focuser_op(&*focuser, op).await));
    }
    trace.push("# backlash".to_string());
    reset_focuser(true).await;
    faults::arm(
        "focuser.move",
        FaultSpec::new(Trigger::Always, Effect::Backlash(30)),
    );
    faults::check("focuser.move")
        .await
        .expect("a backlash latches");
    for op in [
        "move_to",
        "position",
        "move_to back",
        "position",
        "move_by",
        "position",
    ] {
        trace.push(format!("> {op}: {}", focuser_op(&*focuser, op).await));
    }

    faults::clear_all();
    reset_focuser(false).await;
    check("focuser.txt", include_str!("golden/focuser.txt"), &trace);
}

const WHEEL: &str = "sim_filterwheel_1";

async fn reset_wheel(connected: bool) {
    use crate::simulator::filter_wheel::{get_sim_filterwheel, SimulatedFilterWheel};
    let mut wheel = SimulatedFilterWheel::default();
    wheel.status.connected = connected;
    *get_sim_filterwheel().write().await = wheel;
}

fn wheel_handle() -> Arc<dyn FilterWheel> {
    match crate::simulator::driver::handle(&info(WHEEL, DeviceKind::FilterWheel)) {
        Some(DeviceHandle::FilterWheel(wheel)) => wheel,
        _ => panic!("a simulated filter wheel handle"),
    }
}

async fn wheel_op(wheel: &dyn FilterWheel, op: &str) -> String {
    match op {
        "heartbeat" => answer(wheel.heartbeat().await.map_err(|e| e.to_string())),
        "identity" => format!("{:?}", wheel.identity().await),
        "move_to_slot" => answer(wheel.move_to_slot(3).await),
        "position" => answer(wheel.position().await),
        "is_moving" => answer(wheel.is_moving().await),
        "is_moving_at" => answer(wheel.is_moving_at(3).await),
        "config" => answer(wheel.config().await),
        "set_names" => answer(
            wheel
                .set_names(vec!["Lum".to_string(), "Red".to_string()])
                .await,
        ),
        "set_names long" => answer(wheel.set_names(vec!["X".to_string(); 9]).await),
        "capabilities" => answer(wheel.capabilities(WHEEL).await),
        other => panic!("no filter wheel op {other}"),
    }
}

const WHEEL_OPS: &[&str] = &[
    "heartbeat",
    "identity",
    "position",
    "is_moving",
    "is_moving_at",
    "config",
    "capabilities",
    "move_to_slot",
    "position",
    "set_names",
    "config",
    "set_names long",
    "config",
    "capabilities",
];

#[tokio::test]
async fn the_simulated_filter_wheel_answers_as_recorded() {
    let _serialized = crate::simulator::sim_singleton_test_lock().lock().await;
    faults::clear_all();
    let mut trace = Vec::new();
    let wheel = wheel_handle();

    trace.push("# connected".to_string());
    reset_wheel(true).await;
    for op in WHEEL_OPS {
        trace.push(format!("> {op}: {}", timed(wheel_op(&*wheel, op)).await));
    }
    trace.push("# never connected".to_string());
    reset_wheel(false).await;
    for op in WHEEL_OPS {
        trace.push(format!("> {op}: {}", timed(wheel_op(&*wheel, op)).await));
    }
    trace.push("# disconnected".to_string());
    reset_wheel(true).await;
    trace.push(format!(
        "> disconnect: {}",
        answer(wheel.disconnect().await)
    ));
    for op in ["heartbeat", "position", "move_to_slot", "capabilities"] {
        trace.push(format!("> {op}: {}", timed(wheel_op(&*wheel, op)).await));
    }

    trace.push("# faults".to_string());
    let ops: &[&'static str] = &[
        "move_to_slot",
        "position",
        "is_moving",
        "is_moving_at",
        "config",
        "set_names",
        "capabilities",
    ];
    let prepare = |_op: &'static str| async move { reset_wheel(true).await };
    let run = |op: &'static str| {
        let wheel = Arc::clone(&wheel);
        async move { wheel_op(&*wheel, op).await }
    };
    fault_matrix(
        &mut trace,
        &["filterwheel.set_position", "filterwheel.status"],
        ops,
        prepare,
        run,
    )
    .await;

    trace.push("# stalled".to_string());
    reset_wheel(true).await;
    faults::arm(
        "filterwheel.set_position",
        FaultSpec::new(Trigger::Always, Effect::Stall),
    );
    faults::check("filterwheel.set_position")
        .await
        .expect("a stall latches");
    for op in ["move_to_slot", "position"] {
        trace.push(format!("> {op}: {}", timed(wheel_op(&*wheel, op)).await));
    }

    faults::clear_all();
    reset_wheel(false).await;
    check(
        "filter_wheel.txt",
        include_str!("golden/filter_wheel.txt"),
        &trace,
    );
}
