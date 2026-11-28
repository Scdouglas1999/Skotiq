use super::*;
use crate::device::DriverType;

// Hot-plug reconnect: re-apply essential device state.
//
// After a reconnect `connect_device_internal` re-applies the camera cooling
// setpoint and the mount tracking the device held: the driver comes back in
// power-on defaults and would otherwise silently warm the sensor or leave the
// mount still while the sequence "resumes". A manual disconnect and connect
// keeps them too (keep_state.rs).

/// Setting tracking records the held tracking; an Error->reconnect replays it.
#[tokio::test]
async fn reconnect_reapplies_mount_tracking() {
    use crate::simulator::mount::get_sim_mount;

    let _guard = simulator_singleton_test_lock().lock().await;
    let manager = build_device_manager();
    let device_id = "sim_mount_reapply";
    let info = build_sim_info(device_id, DeviceType::Mount);
    manager.register_device(info.clone(), false).await;
    manager
        .connect_device(device_id)
        .await
        .expect("initial connect should succeed");
    // A tracking mount is unparked; the simulator starts parked, and a
    // reconnect never switches tracking on for a parked mount.
    get_sim_mount().write().await.status.parked = false;

    // Operator/sequencer commands tracking on; this records desired state.
    manager
        .mount_set_tracking(device_id, true)
        .await
        .expect("set_tracking should succeed on connected sim mount");
    assert_eq!(
        manager
            .devices
            .read()
            .await
            .get(device_id)
            .unwrap()
            .held_tracking
            .map(|held| held.tracking),
        Some(true),
        "successful set_tracking must record the held tracking"
    );

    // Simulate a heartbeat-lost disconnect: device goes to Error and the
    // driver loses tracking (sim singleton flipped off).
    manager.mark_lost(device_id, true, "simulated yank").await;
    get_sim_mount().write().await.status.tracking = false;
    assert_eq!(
        manager
            .devices
            .read()
            .await
            .get(device_id)
            .unwrap()
            .connection_state,
        ConnectionState::Error
    );

    // Reconnect via the public path (routes through connect_device_internal).
    manager
        .connect_device(device_id)
        .await
        .expect("reconnect should succeed");

    // Essential state must have been replayed onto the driver.
    assert!(
        get_sim_mount().read().await.status.tracking,
        "reconnect must re-apply mount tracking that was active before the disconnect"
    );

    get_sim_mount().write().await.status.tracking = false;
    get_sim_mount().write().await.status.parked = true;
    get_sim_mount().write().await.status.connected = false;
}

/// Setting the cooler records `desired_cooler`; an Error->reconnect replays it.
#[tokio::test]
async fn reconnect_reapplies_camera_cooler() {
    use crate::simulator::camera::get_sim_camera;

    let _guard = simulator_singleton_test_lock().lock().await;
    let manager = build_device_manager();
    let device_id = "sim_camera_reapply";
    let info = build_sim_info(device_id, DeviceType::Camera);
    manager.register_device(info.clone(), false).await;
    manager
        .connect_device(device_id)
        .await
        .expect("initial connect should succeed");

    manager
        .camera_set_cooler(device_id, true, Some(-12.0))
        .await
        .expect("set_cooler should succeed on connected sim camera");
    assert_eq!(
        manager
            .devices
            .read()
            .await
            .get(device_id)
            .unwrap()
            .desired_cooler,
        Some((true, Some(-12.0))),
        "successful set_cooler must record desired_cooler"
    );

    // Heartbeat-lost: Error state + driver loses cooler (sim defaults).
    manager.mark_lost(device_id, true, "simulated yank").await;
    {
        let mut cam = get_sim_camera().write().await;
        cam.status.cooler_on = Some(false);
        cam.status.target_temp = None;
    }

    manager
        .connect_device(device_id)
        .await
        .expect("reconnect should succeed");

    {
        let cam = get_sim_camera().read().await;
        assert_eq!(
            cam.status.cooler_on,
            Some(true),
            "reconnect must re-enable the cooler"
        );
        assert_eq!(
            cam.status.target_temp,
            Some(-12.0),
            "reconnect must restore the cooling setpoint"
        );
    }

    let mut cam = get_sim_camera().write().await;
    cam.status.connected = false;
}

// Cooler setpoint: what actually reaches the driver

/// A native camera that records every `set_cooler` argument it is handed.
///
/// The point of the recording is the second element: whether a setpoint
/// reached the driver at all.
#[derive(Debug, Clone, Default)]
struct RecordingCoolerCamera {
    calls: Arc<std::sync::Mutex<Vec<(bool, Option<f64>)>>>,
    /// Captures the camera kept, with the bytes a retrieve hands over.
    retained: Vec<(skotiq_device::RetainedCapture, Vec<u8>)>,
    notices: Vec<skotiq_device::DriverNotice>,
    /// What a retrieve fails with instead of handing over the file.
    retrieve_error: Option<fn() -> skotiq_device::DriverError>,
}

#[async_trait::async_trait]
impl skotiq_device::DeviceDriver for RecordingCoolerCamera {
    fn id(&self) -> &str {
        "native:test:cooler"
    }
    fn name(&self) -> &str {
        "Recording Cooler Camera"
    }
    fn vendor(&self) -> skotiq_device::Vendor {
        skotiq_device::Vendor::Other("Test".to_string())
    }
    fn is_connected(&self) -> bool {
        true
    }
    async fn connect(&mut self) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn disconnect(&mut self) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
}

#[async_trait::async_trait]
impl skotiq_device::CameraDriver for RecordingCoolerCamera {
    fn take_notices(&mut self) -> Vec<skotiq_device::DriverNotice> {
        std::mem::take(&mut self.notices)
    }

    fn retained_captures(&self) -> Vec<skotiq_device::RetainedCapture> {
        self.retained.iter().map(|(kept, _)| kept.clone()).collect()
    }

    async fn retrieve_capture(
        &mut self,
        location: &str,
    ) -> Result<skotiq_device::CameraFile, skotiq_device::DriverError> {
        if let Some(error) = self.retrieve_error {
            let error = error();
            if matches!(error, skotiq_device::DriverError::FileGone(_)) {
                self.retained
                    .retain(|(kept, _)| !(kept.location == location && kept.in_camera_memory));
            }
            return Err(error);
        }
        let index = self
            .retained
            .iter()
            .position(|(kept, _)| kept.location == location)
            .ok_or_else(|| skotiq_device::DriverError::FileGone(format!("{location} not found")))?;
        let (kept, bytes) = self.retained.remove(index);
        Ok(skotiq_device::CameraFile {
            file_name: kept.location.rsplit('/').next().unwrap().to_string(),
            bytes: Arc::new(bytes),
        })
    }

    fn capabilities(&self) -> skotiq_device::CameraCapabilities {
        skotiq_device::CameraCapabilities {
            can_cool: true,
            ..Default::default()
        }
    }
    async fn get_status(&self) -> Result<skotiq_device::CameraStatus, skotiq_device::DriverError> {
        Ok(skotiq_device::CameraStatus {
            state: skotiq_device::CameraState::Idle,
            sensor_temp: Some(-10.0),
            cooler_power: Some(0.0),
            target_temp: Some(-10.0),
            cooler_on: Some(false),
            gain: Some(0),
            offset: Some(0),
            bin_x: 1,
            bin_y: 1,
            exposure_remaining: None,
        })
    }
    async fn start_exposure(
        &mut self,
        _params: skotiq_device::ExposureParams,
    ) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn abort_exposure(&mut self) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn is_exposure_complete(&self) -> Result<bool, skotiq_device::DriverError> {
        Ok(true)
    }
    async fn download_image(
        &mut self,
    ) -> Result<skotiq_device::ImageData, skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
    async fn set_cooler(
        &mut self,
        enabled: bool,
        target_temp: Option<f64>,
    ) -> Result<(), skotiq_device::DriverError> {
        self.calls
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push((enabled, target_temp));
        Ok(())
    }
    async fn get_temperature(&self) -> Result<f64, skotiq_device::DriverError> {
        Ok(-10.0)
    }
    async fn get_cooler_power(&self) -> Result<f64, skotiq_device::DriverError> {
        Ok(0.0)
    }
    async fn set_gain(&mut self, _gain: i32) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn get_gain(&self) -> Result<i32, skotiq_device::DriverError> {
        Ok(0)
    }
    async fn set_offset(&mut self, _offset: i32) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn get_offset(&self) -> Result<i32, skotiq_device::DriverError> {
        Ok(0)
    }
    async fn set_binning(
        &mut self,
        _bin_x: i32,
        _bin_y: i32,
    ) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn get_binning(&self) -> Result<(i32, i32), skotiq_device::DriverError> {
        Ok((1, 1))
    }
    async fn set_subframe(
        &mut self,
        _subframe: Option<skotiq_device::SubFrame>,
    ) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    fn get_sensor_info(&self) -> skotiq_device::SensorInfo {
        skotiq_device::SensorInfo {
            width: 4656,
            height: 3520,
            pixel_size_x: 3.8,
            pixel_size_y: 3.8,
            max_adu: 65535,
            bit_depth: 16,
            color: false,
            bayer_pattern: None,
            saturation_adu: None,
        }
    }
    async fn get_readout_modes(
        &self,
    ) -> Result<Vec<skotiq_device::ReadoutMode>, skotiq_device::DriverError> {
        Ok(Vec::new())
    }
    async fn set_readout_mode(
        &mut self,
        _mode: &skotiq_device::ReadoutMode,
    ) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn get_vendor_features(
        &self,
    ) -> Result<skotiq_device::VendorFeatures, skotiq_device::DriverError> {
        Ok(skotiq_device::VendorFeatures::default())
    }
    async fn get_gain_range(&self) -> Result<(i32, i32), skotiq_device::DriverError> {
        Ok((0, 600))
    }
    async fn get_offset_range(&self) -> Result<(i32, i32), skotiq_device::DriverError> {
        Ok((0, 255))
    }
}

fn build_native_camera_info(id: &str) -> DeviceInfo {
    DeviceInfo {
        id: id.to_string(),
        name: "Recording Cooler Camera".to_string(),
        device_type: DeviceType::Camera,
        driver_type: DriverType::Native,
        description: "Native camera under test".to_string(),
        driver_version: "1.0".to_string(),
        serial_number: None,
        unique_id: None,
        display_name: "Recording Cooler Camera".to_string(),
    }
}

#[tokio::test]
async fn a_queued_background_reconnect_leaves_an_already_restored_camera_untouched() {
    let manager = build_device_manager();
    let id = "native:test:cooler";
    let info = build_native_camera_info(id);
    manager.register_connected_device(info.clone()).await;
    let camera = RecordingCoolerCamera::default();
    let calls = camera.calls.clone();
    manager.hold_vendor_camera(id, Box::new(camera));

    // The queued attempt's stale Error snapshot predates the restored connection.
    manager.attempt_reconnect(id, &info).await;

    assert!(
        manager.is_connected(id).await,
        "a new native open would fail for this fake vendor"
    );
    assert_eq!(
        manager
            .devices
            .read()
            .await
            .get(id)
            .unwrap()
            .reconnect_attempts,
        0
    );
    manager
        .camera_set_cooler(id, true, Some(-12.0))
        .await
        .unwrap();
    assert_eq!(*calls.lock().unwrap(), [(true, Some(-12.0))]);
}

/// A capture whose download failed is recorded with where it is, the user is
/// told, and neither a reconnect nor the next exposure waits for it. Asking
/// for it later reads it off the camera and saves the camera's file.
#[tokio::test]
async fn a_capture_kept_on_the_camera_is_listed_blocks_no_reconnect_and_is_retrieved_on_request() {
    let manager = build_device_manager();
    let id = "native:test:retained_raw";
    let info = build_native_camera_info(id);
    manager.register_connected_device(info.clone()).await;
    let raw = b"the camera's own raw file".to_vec();
    manager.hold_vendor_camera(
        id,
        Box::new(RecordingCoolerCamera {
            retained: vec![(
                skotiq_device::RetainedCapture {
                    location: "/store/DCIM/FRAME.CR2".to_string(),
                    in_camera_memory: false,
                    in_hand: false,
                    reason: "the download failed".to_string(),
                },
                raw.clone(),
            )],
            notices: vec![skotiq_device::DriverNotice {
                title: "Camera refused bulb".to_string(),
                message: "taken with 30 s".to_string(),
            }],
            ..Default::default()
        }),
    );
    let mut events = manager.app_state.event_bus.subscribe();

    // What reading a frame does after the driver answers.
    let camera = manager.camera(id).await.unwrap();
    manager.relay_camera_reports(id, camera.as_ref()).await;
    manager.relay_camera_reports(id, camera.as_ref()).await;

    let kept = manager.camera_retained_captures();
    assert_eq!(kept.len(), 1, "one record however often it is reported");
    assert_eq!(kept[0].location, "/store/DCIM/FRAME.CR2");
    assert_eq!(kept[0].device_id, id);
    let mut titles = Vec::new();
    while let Ok(event) = events.try_recv() {
        if let crate::event::bus::EventPayload::System(
            crate::event::system::SystemEvent::Notification { title, .. },
        ) = event.payload
        {
            titles.push(title);
        }
    }
    assert_eq!(
        titles,
        ["Camera refused bulb", "Capture kept on the camera"]
    );

    // A reconnect is not held for it: it reaches the vendor open (this fake
    // has no SDK), and the record outlives the driver it came from.
    manager.mark_lost(id, true, "lost connection").await;
    let error = manager.connect_device(id).await.unwrap_err();
    assert!(error.contains("Unknown native camera vendor"), "{error}");
    assert_eq!(manager.camera_retained_captures().len(), 1);

    // The camera is back with the file still on its card.
    manager.register_connected_device(info).await;
    manager.hold_vendor_camera(
        id,
        Box::new(RecordingCoolerCamera {
            retained: vec![(
                skotiq_device::RetainedCapture {
                    location: "/store/DCIM/FRAME.CR2".to_string(),
                    in_camera_memory: false,
                    in_hand: false,
                    reason: String::new(),
                },
                raw.clone(),
            )],
            ..Default::default()
        }),
    );
    let saved = manager
        .camera_retrieve_retained_capture(id, "/store/DCIM/FRAME.CR2")
        .await
        .unwrap();
    assert!(saved.ends_with("_FRAME.CR2"), "{saved}");
    assert_eq!(std::fs::read(&saved).unwrap(), raw);
    std::fs::remove_file(&saved).unwrap();
    assert!(manager.camera_retained_captures().is_empty());
}

/// A camera holding one capture it could not download, whose retrieve fails
/// with `error`, and the record the device manager keeps of it.
async fn manager_keeping_a_capture(
    id: &str,
    in_camera_memory: bool,
    error: fn() -> skotiq_device::DriverError,
) -> Arc<DeviceManager> {
    let manager = build_device_manager();
    manager
        .register_connected_device(build_native_camera_info(id))
        .await;
    manager.hold_vendor_camera(
        id,
        Box::new(RecordingCoolerCamera {
            retained: vec![(
                skotiq_device::RetainedCapture {
                    location: "/store_00010001/capt0000.cr2".to_string(),
                    in_camera_memory,
                    in_hand: false,
                    reason: "the download failed".to_string(),
                },
                Vec::new(),
            )],
            retrieve_error: Some(error),
            ..Default::default()
        }),
    );
    let camera = manager.camera(id).await.unwrap();
    manager.relay_camera_reports(id, camera.as_ref()).await;
    assert_eq!(manager.camera_retained_captures().len(), 1);
    manager
}

fn retained_counts_published(
    events: &mut tokio::sync::broadcast::Receiver<crate::event::bus::SkotiqEvent>,
) -> Vec<u32> {
    let mut counts = Vec::new();
    while let Ok(event) = events.try_recv() {
        if let crate::event::bus::EventPayload::Equipment(
            crate::event::equipment::EquipmentEvent::CameraRetainedCapturesChanged {
                count, ..
            },
        ) = event.payload
        {
            counts.push(count);
        }
    }
    counts
}

/// A capture in the camera's memory that the camera no longer has (the
/// memory was cleared) leaves the list when a retrieve finds it gone, with
/// the error gPhoto2 raises for a missing file.
#[tokio::test]
async fn a_memory_capture_the_camera_no_longer_has_leaves_the_list() {
    let id = "native:test:retained_gone";
    let manager = manager_keeping_a_capture(id, true, || {
        skotiq_native::vendor::gphoto2::gp_error(
            skotiq_native::vendor::gphoto2::GP_ERROR_FILE_NOT_FOUND,
            "reading /store_00010001/capt0000.cr2",
        )
    })
    .await;
    let mut events = manager.app_state.event_bus.subscribe();

    let error = manager
        .camera_retrieve_retained_capture(id, "/store_00010001/capt0000.cr2")
        .await
        .unwrap_err();

    assert!(
        error.to_string().contains("no longer has the file"),
        "{error}"
    );
    assert!(manager.camera_retained_captures().is_empty());
    assert_eq!(retained_counts_published(&mut events), [0]);

    // The next frame's report does not bring it back.
    let camera = manager.camera(id).await.unwrap();
    manager.relay_camera_reports(id, camera.as_ref()).await;
    assert!(manager.camera_retained_captures().is_empty());
    assert!(retained_counts_published(&mut events).is_empty());
}

/// A capture on the camera's card stays listed when a retrieve cannot find
/// it: the card may be out of the camera and back later.
#[tokio::test]
async fn a_card_capture_stays_listed_when_a_retrieve_cannot_find_it() {
    let id = "native:test:retained_card";
    let manager = manager_keeping_a_capture(id, false, || {
        skotiq_native::vendor::gphoto2::gp_error(
            skotiq_native::vendor::gphoto2::GP_ERROR_FILE_NOT_FOUND,
            "reading /store_00010001/capt0000.cr2",
        )
    })
    .await;

    manager
        .camera_retrieve_retained_capture(id, "/store_00010001/capt0000.cr2")
        .await
        .unwrap_err();

    assert_eq!(manager.camera_retained_captures().len(), 1);
}

/// A memory capture stays listed when its retrieve fails because the
/// camera's USB port went away: the camera is gone, not the file, and a
/// retrieve after the camera is back says whether the file is still there.
#[tokio::test]
async fn a_memory_capture_stays_listed_when_the_camera_port_is_gone() {
    let id = "native:test:retained_port_gone";
    let manager = manager_keeping_a_capture(id, true, || {
        skotiq_native::vendor::gphoto2::gp_error(
            skotiq_native::vendor::gphoto2::GP_ERROR_UNKNOWN_PORT,
            "reading /store_00010001/capt0000.cr2",
        )
    })
    .await;

    let error = manager
        .camera_retrieve_retained_capture(id, "/store_00010001/capt0000.cr2")
        .await
        .unwrap_err();

    assert!(error.to_string().contains("USB port is gone"), "{error}");
    assert_eq!(manager.camera_retained_captures().len(), 1);
}

/// A raw file that was read and could not be decoded is saved as the camera
/// made it at once, and is not left for the user to retrieve.
#[tokio::test]
async fn an_undecodable_camera_file_is_saved_at_once() {
    let manager = build_device_manager();
    let id = "native:test:undecodable_raw";
    manager
        .register_connected_device(build_native_camera_info(id))
        .await;
    let raw = b"read but not decodable".to_vec();
    manager.hold_vendor_camera(
        id,
        Box::new(RecordingCoolerCamera {
            retained: vec![(
                skotiq_device::RetainedCapture {
                    location: "/DCIM/BAD.RAF".to_string(),
                    in_camera_memory: false,
                    in_hand: true,
                    reason: "the raw file could not be decoded".to_string(),
                },
                raw.clone(),
            )],
            ..Default::default()
        }),
    );
    let mut events = manager.app_state.event_bus.subscribe();
    let camera = manager.camera(id).await.unwrap();
    manager.relay_camera_reports(id, camera.as_ref()).await;

    assert!(manager.camera_retained_captures().is_empty());
    let mut saved = None;
    while let Ok(event) = events.try_recv() {
        if let crate::event::bus::EventPayload::System(
            crate::event::system::SystemEvent::Notification { title, message, .. },
        ) = event.payload
        {
            assert_eq!(title, "Camera file saved");
            saved = message
                .split("saved at ")
                .nth(1)
                .map(|rest| rest.trim_end_matches(". The run goes on.").to_string());
        }
    }
    let saved = saved.expect("the notice names the saved file");
    assert_eq!(std::fs::read(&saved).unwrap(), raw);
    std::fs::remove_file(&saved).unwrap();
}

/// `POST /api/camera/cooling {"enabled":false}` carries no setpoint, and the
/// device layer must not substitute one. A fabricated `SetCCDTemperature`
/// throws on a camera reporting `CanSetCCDTemperature = False`, so the cooler
/// cannot be turned off at all — which is what end-of-night warm-up and the
/// safe-rig shutdown both need to do.
#[tokio::test]
async fn turning_the_cooler_off_sends_no_setpoint_to_the_driver() {
    let manager = build_device_manager();
    let device_id = "native:test:cooler_off";
    manager
        .register_device(build_native_camera_info(device_id), false)
        .await;

    let camera = RecordingCoolerCamera::default();
    let calls = camera.calls.clone();
    manager.hold_vendor_camera(device_id, Box::new(camera));

    // The exact request the warm-up controller and safe_rig both issue.
    manager
        .camera_set_cooler(device_id, false, None)
        .await
        .expect("turning a cooler off must not fail");

    let recorded = calls.lock().unwrap_or_else(|e| e.into_inner()).clone();
    assert_eq!(
        recorded,
        vec![(false, None)],
        "a cooler-off command must reach the driver with no setpoint; \
             a fabricated default here is what failed on the rig"
    );
}

/// Even a caller that does name a temperature while switching off must not
/// cause a setpoint write: the driver is being told to stop, and on ASCOM
/// the write is a separate property that may not exist.
#[tokio::test]
async fn a_setpoint_supplied_with_a_cooler_off_command_is_dropped() {
    let manager = build_device_manager();
    let device_id = "native:test:cooler_off_with_target";
    manager
        .register_device(build_native_camera_info(device_id), false)
        .await;

    let camera = RecordingCoolerCamera::default();
    let calls = camera.calls.clone();
    manager.hold_vendor_camera(device_id, Box::new(camera));

    // The sequencer's WarmCamera instruction ends with exactly this shape:
    // `camera_set_cooler(id, false, 20.0)`.
    manager
        .camera_set_cooler(device_id, false, Some(20.0))
        .await
        .expect("turning a cooler off must not fail");

    let recorded = calls.lock().unwrap_or_else(|e| e.into_inner()).clone();
    assert_eq!(recorded, vec![(false, None)]);

    // …and the recorded desired state (replayed after a USB reconnect)
    // must not resurrect a setpoint the operator never asked for.
    assert_eq!(
        manager
            .devices
            .read()
            .await
            .get(device_id)
            .unwrap()
            .desired_cooler,
        Some((false, None))
    );
}

/// The enable direction is unchanged: the caller's setpoint is passed
/// through verbatim, and an absent one is still not invented.
#[tokio::test]
async fn enabling_passes_the_callers_setpoint_through_unchanged() {
    let manager = build_device_manager();
    let device_id = "native:test:cooler_on";
    manager
        .register_device(build_native_camera_info(device_id), false)
        .await;

    let camera = RecordingCoolerCamera::default();
    let calls = camera.calls.clone();
    manager.hold_vendor_camera(device_id, Box::new(camera));

    manager
        .camera_set_cooler(device_id, true, Some(-15.0))
        .await
        .expect("enabling the cooler should succeed");
    manager
        .camera_set_cooler(device_id, true, None)
        .await
        .expect("enabling without a setpoint should succeed");

    let recorded = calls.lock().unwrap_or_else(|e| e.into_inner()).clone();
    assert_eq!(
        recorded,
        vec![(true, Some(-15.0)), (true, None)],
        "no -10C (or any other) default may be substituted for an absent setpoint"
    );
}

/// A pseudo-terminal answering like an OnStep mount: every `#`-terminated
/// command gets `OnStep#`. Returns the slave path the mount opens.
#[cfg(target_os = "linux")]
fn spawn_fake_onstep_pty() -> String {
    use std::io::{Read, Write};
    use std::os::fd::FromRawFd;

    let mut master: libc::c_int = 0;
    let mut slave: libc::c_int = 0;
    // SAFETY: openpty writes two descriptors into the provided ints; the
    // optional name, termios and winsize arguments are null.
    let rc = unsafe {
        libc::openpty(
            &mut master,
            &mut slave,
            std::ptr::null_mut(),
            std::ptr::null(),
            std::ptr::null(),
        )
    };
    assert_eq!(rc, 0, "openpty failed");
    let mut name = [0 as libc::c_char; 256];
    // SAFETY: `name` is a writable buffer of the length passed.
    let rc = unsafe { libc::ttyname_r(slave, name.as_mut_ptr(), name.len()) };
    assert_eq!(rc, 0, "ttyname_r failed");
    // SAFETY: ttyname_r succeeded, so `name` holds a NUL-terminated string.
    let path = unsafe { std::ffi::CStr::from_ptr(name.as_ptr()) }
        .to_string_lossy()
        .into_owned();
    // The slave descriptor stays open (leaked) for the life of the test so the
    // pty survives the mount closing its own handle.

    // SAFETY: `master` is a fresh descriptor this function owns.
    let mut port = unsafe { std::fs::File::from_raw_fd(master) };
    std::thread::spawn(move || {
        let mut buf = [0u8; 64];
        loop {
            match port.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    for _ in buf[..n].iter().filter(|b| **b == b'#') {
                        if port.write_all(b"OnStep#").is_err() {
                            return;
                        }
                    }
                }
            }
        }
    });
    path
}

/// After a heartbeat loss the reconnection loop dispatches a fresh connect.
/// Serial ports open exclusively, so for a native serial mount that connect
/// can only succeed if the instance from before the loss has let go of the
/// port; otherwise every attempt fails against Skotiq's own handle and the
/// mount stays in Error although it is fine.
#[cfg(target_os = "linux")]
#[tokio::test]
async fn a_native_serial_mount_reconnects_after_a_heartbeat_loss() {
    let path = spawn_fake_onstep_pty();
    let manager = build_device_manager();
    let device_id = format!("native:onstep:{}:9600", path);
    let info = build_mount_info(&device_id, DriverType::Native);
    manager.register_device(info.clone(), false).await;

    manager
        .connect_native(&info)
        .await
        .expect("first connect to the fake mount");

    manager
        .mark_lost(&device_id, true, "Device not responding")
        .await;

    let reconnect = manager.connect_native(&info).await;
    assert!(
        reconnect.is_ok(),
        "the reconnect after a heartbeat loss failed: {:?}",
        reconnect
    );
}

/// A manager that keeps its device records in `file`, as the app's keeps
/// them under the data root.
fn manager_keeping_records_in(file: &std::path::Path) -> Arc<DeviceManager> {
    let manager = build_device_manager();
    manager.positions.keep_in_file(file.to_path_buf());
    manager
}

fn scratch_records_file(name: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!("skotiq-cooler-{name}-{}", std::process::id()));
    if dir.exists() {
        std::fs::remove_dir_all(&dir).expect("clear the scratch directory");
    }
    dir.join("device_positions.json")
}

async fn connect_sim_camera_reading_cooler_off(manager: &DeviceManager, device_id: &str) {
    {
        let mut cam = crate::simulator::camera::get_sim_camera().write().await;
        cam.status.cooler_on = Some(false);
        cam.status.target_temp = None;
    }
    manager
        .register_device(build_sim_info(device_id, DeviceType::Camera), false)
        .await;
    manager.connect_device(device_id).await.expect("connect");
}

/// A cooler the operator set by hand (no Cool step) outlives a host crash:
/// the host that starts next puts it back when the camera connects.
#[tokio::test]
async fn a_hand_set_cooler_comes_back_after_a_host_crash() {
    use crate::simulator::camera::get_sim_camera;

    let _guard = simulator_singleton_test_lock().lock().await;
    let file = scratch_records_file("crash");
    let device_id = "sim_camera_crash";
    {
        let crashed = manager_keeping_records_in(&file);
        connect_sim_camera_reading_cooler_off(&crashed, device_id).await;
        crashed
            .camera_set_cooler(device_id, true, Some(-10.0))
            .await
            .expect("set the cooler");
        // The host dies here: no disconnect, nothing switched off.
    }

    let next = manager_keeping_records_in(&file);
    connect_sim_camera_reading_cooler_off(&next, device_id).await;

    {
        let cam = get_sim_camera().read().await;
        assert_eq!(cam.status.cooler_on, Some(true), "the cooler is on again");
        assert_eq!(
            cam.status.target_temp,
            Some(-10.0),
            "at the set-point it had"
        );
    }
    get_sim_camera().write().await.status.connected = false;
    let _ = std::fs::remove_dir_all(file.parent().unwrap());
}

/// A cooler switched off (a Warm step, or the app's own disconnect) stays
/// off when the next host connects the camera.
#[tokio::test]
async fn a_cooler_switched_off_stays_off_on_the_next_host() {
    use crate::simulator::camera::get_sim_camera;

    let _guard = simulator_singleton_test_lock().lock().await;
    let file = scratch_records_file("off");
    let device_id = "sim_camera_off";
    {
        let first = manager_keeping_records_in(&file);
        connect_sim_camera_reading_cooler_off(&first, device_id).await;
        first
            .camera_set_cooler(device_id, true, Some(-10.0))
            .await
            .expect("set the cooler");
        first
            .camera_set_cooler(device_id, false, None)
            .await
            .expect("switch the cooler off");
    }

    let next = manager_keeping_records_in(&file);
    connect_sim_camera_reading_cooler_off(&next, device_id).await;

    assert_eq!(
        get_sim_camera().read().await.status.cooler_on,
        Some(false),
        "a cooler switched off is not switched on by a later connect"
    );
    get_sim_camera().write().await.status.connected = false;
    let _ = std::fs::remove_dir_all(file.parent().unwrap());
}
