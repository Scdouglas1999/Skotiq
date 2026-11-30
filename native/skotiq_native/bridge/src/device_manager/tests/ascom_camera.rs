//! What an ASCOM camera over COM answers where the recorded traces do not
//! look.

use crate::ascom_wrapper::camera::scripted_camera_wrapper;
use crate::ascom_wrapper::fake_com::{camera, refused};
use crate::device_manager::rig::camera::driver::DriverCamera;
use crate::device_manager::rig::camera::Camera;
use skotiq_device::DeviceDriver;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

const ID: &str = "ascom:Ops.Camera";

/// A connected camera over the scripted driver; once `refuse_size` is set
/// the driver refuses `CameraXSize`.
async fn connected(refuse: &'static [&'static str], refuse_size: Arc<AtomicBool>) -> impl Camera {
    let mut inner = camera(refuse);
    let mut wrapper = scripted_camera_wrapper(
        move |call| {
            if call.member == "CameraXSize" && refuse_size.load(Ordering::SeqCst) {
                return Err(refused(call, "the camera is busy"));
            }
            inner(call)
        },
        |_| {},
    );
    wrapper.connect().await.expect("connect");
    DriverCamera::ascom(ID, wrapper)
}

/// A read mode the driver refuses is reported with the mode asked for, as
/// over every other protocol.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_refused_read_mode_says_which_mode_was_asked() {
    let camera = connected(&["put:ReadoutMode"], Arc::default()).await;
    let error = camera
        .use_readout_mode("Fast")
        .await
        .expect_err("a refused read mode");
    assert!(
        error
            .to_string()
            .starts_with("Failed to put ASCOM camera ascom:Ops.Camera in read mode Fast: "),
        "{error}"
    );
}

/// A capability re-read the driver refuses mid-session leaves the camera
/// described by what connect read, as a snapshot over any protocol is.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_refused_capability_read_describes_what_connect_read() {
    let refuse_size = Arc::new(AtomicBool::new(false));
    let camera = connected(&[], Arc::clone(&refuse_size)).await;
    refuse_size.store(true, Ordering::SeqCst);
    let description = camera.describe(ID).await.expect("a description");
    assert_eq!(
        (description.sensor.width, description.sensor.height),
        (64, 48)
    );
    assert_eq!(description.readout_modes.len(), 2);
}
