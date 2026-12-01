//! What each ASCOM camera operation asks of the driver over COM, against a
//! recorded trace.
//!
//! One script of every camera operation runs against the real STA command
//! pump over a scripted camera (`ascom_wrapper::fake_com::camera`). The trace
//! is every COM call the driver saw, in order, under the operation that made
//! it, with the operation's answer. `SKOTIQ_CAMERA_TRACE=update` rewrites the
//! files in `golden/`; record them only on a commit whose camera behavior is
//! the reference.

use crate::ascom_wrapper::camera::build_recording_camera_wrapper;
use crate::device_manager::rig::camera::driver::DriverCamera;
use crate::device_manager::rig::camera::Camera;
use crate::device_manager::rig::RigDriver;
use skotiq_device::{DeviceDriver, FrameType, ImageData, SubFrame};
use std::sync::{Arc, Mutex};

type Trace = Arc<Mutex<Vec<String>>>;

const ID: &str = "ascom:Trace.Camera";

fn push(trace: &Trace, line: impl Into<String>) {
    trace.lock().expect("lock trace").push(line.into());
}

fn answer<T: std::fmt::Debug, E: std::fmt::Display>(result: Result<T, E>) -> String {
    match result {
        Ok(value) => format!("< ok {value:?}"),
        Err(error) => format!("< err {error}"),
    }
}

fn frame_line(frame: ImageData) -> String {
    let meta = &frame.metadata;
    format!(
        "{}x{} bits={} bayer={:?} first={:?} exptime={} gain={:?} offset={:?} bin={}x{} \
         temp={:?} mode={:?}",
        frame.width,
        frame.height,
        frame.bits_per_pixel,
        frame.bayer_pattern,
        &frame.data[..frame.data.len().min(3)],
        meta.exposure_time,
        meta.gain,
        meta.offset,
        meta.bin_x,
        meta.bin_y,
        meta.temperature,
        meta.readout_mode,
    )
}

/// Every camera operation once, in the order a night uses them.
async fn drive(refuse: &'static [&'static str]) -> Vec<String> {
    let trace: Trace = Default::default();
    macro_rules! op {
        ($name:expr, $call:expr) => {{
            push(&trace, format!("> {}", $name));
            let result = $call.await;
            push(&trace, answer(result));
        }};
    }
    let recorder = Arc::clone(&trace);
    let mut wrapper =
        build_recording_camera_wrapper(refuse, move |line| push(&recorder, format!("  {line}")));
    op!("connect", wrapper.connect());
    let camera = DriverCamera::ascom(ID, wrapper);
    op!("heartbeat", camera.heartbeat());
    op!("identity", async {
        Ok::<_, String>(camera.identity().await)
    });
    op!("status", camera.status());
    op!("describe", camera.describe(ID));
    op!("set_gain 200", camera.set_gain(200));
    op!("set_offset 20", camera.set_offset(20));
    op!("use_readout_mode Fast", camera.use_readout_mode("Fast"));
    op!("set_cooler on -10", camera.set_cooler(true, Some(-10.0)));
    op!(
        "start light 2 s gain 150 offset 15 bin 2",
        camera.start_exposure(2.0, Some(150), Some(15), 2, 2, None, FrameType::Light)
    );
    op!("is_exposure_complete", camera.is_exposure_complete());
    op!("read_frame", async {
        camera.read_frame().await.map(frame_line)
    });
    op!("status", camera.status());
    op!(
        "start dark 1 s subframe 8,8 16x16",
        camera.start_exposure(
            1.0,
            None,
            None,
            1,
            1,
            Some(SubFrame {
                start_x: 8,
                start_y: 8,
                width: 16,
                height: 16,
            }),
            FrameType::Dark,
        )
    );
    op!("stop_exposure", camera.stop_exposure());
    op!("read_frame", async {
        camera.read_frame().await.map(frame_line)
    });
    op!("set_cooler off", camera.set_cooler(false, None));
    op!("disconnect", camera.disconnect());
    // Dropping the camera ends its STA pump, which disconnects the driver once
    // more from the pump thread at a moment of its own: the trace ends here.
    let recorded = trace.lock().expect("lock trace").clone();
    recorded
}

fn check(name: &str, golden: &str, trace: &[String]) {
    let recorded = trace.join("\n") + "\n";
    if std::env::var("SKOTIQ_CAMERA_TRACE").as_deref() == Ok("update") {
        let path = format!(
            "{}/src/device_manager/tests/golden/{name}",
            env!("CARGO_MANIFEST_DIR")
        );
        std::fs::write(&path, &recorded).expect("write the camera trace");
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

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn an_ascom_camera_is_sent_the_recorded_calls() {
    let trace = drive(&[]).await;
    check(
        "camera_trace_ascom.txt",
        include_str!("golden/camera_trace_ascom.txt"),
        &trace,
    );
}

/// The same script against a camera that refuses the members a busy or
/// half-working driver refuses: the operator reads these sentences.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_refusing_ascom_camera_answers_in_the_recorded_words() {
    let trace = drive(&[
        "ImageArray",
        "CoolerOn",
        "Gain",
        "StartExposure",
        "AbortExposure",
        "ImageReady",
        "LastExposureDuration",
    ])
    .await;
    check(
        "camera_trace_ascom_refusing.txt",
        include_str!("golden/camera_trace_ascom_refusing.txt"),
        &trace,
    );
}

/// A camera that takes the exposure but will not read back what it was
/// taken with: the frame keeps what was commanded.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_frame_the_camera_will_not_describe_keeps_what_was_commanded() {
    let trace = drive(&[
        "get:LastExposureDuration",
        "get:Gain",
        "get:Offset",
        "get:BinX",
        "get:BinY",
        "get:CCDTemperature",
        "get:ReadoutMode",
    ])
    .await;
    check(
        "camera_trace_ascom_unreadable.txt",
        include_str!("golden/camera_trace_ascom_unreadable.txt"),
        &trace,
    );
}
