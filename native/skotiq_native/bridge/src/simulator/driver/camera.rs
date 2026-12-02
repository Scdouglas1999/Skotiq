//! The simulated camera as a [`CameraDriver`], for
//! [`crate::device_manager::rig::camera::driver::DriverCamera`].
//!
//! The camera is the simulator's state for the device id; a driver value holds
//! none, so one made for an id that never went through connect answers exactly
//! as the connected one does, and the simulated camera's own `connected` flag
//! says whether it is connected. Every operation consults the fault registry
//! first (`<prefix>.<operation>`, see [`crate::simulator::faults`]).

use super::refuse;
use crate::device::CameraStatus;
use crate::device_manager::error::DeviceOpError;
use crate::simulator::camera::{get_sim_camera_for, sim_camera_fault_prefix};
use crate::simulator::faults;
use crate::simulator::gate::not_connected;
use async_trait::async_trait;
use skotiq_device::{
    CameraCapabilities, CameraDescription, CameraDriver, CameraReport, DeviceDriver, DriverError,
    ExposureParams, ImageData, SensorInfo, SubFrame, Vendor,
};
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Debug)]
pub(crate) struct SimCameraDriver {
    device_id: String,
    /// Whether the camera was connected at its last status read; see
    /// [`DeviceDriver::is_connected`].
    connected: AtomicBool,
}

impl SimCameraDriver {
    pub(crate) fn new(device_id: &str) -> Self {
        let connected = get_sim_camera_for(device_id)
            .try_read()
            .is_ok_and(|camera| camera.status.connected);
        Self {
            device_id: device_id.to_string(),
            connected: AtomicBool::new(connected),
        }
    }

    fn fault_key(&self, operation: &str) -> String {
        format!("{}.{operation}", sim_camera_fault_prefix(&self.device_id))
    }

    /// The camera's status now, with its cooler moved toward its setpoint
    /// and its state read from the exposure clock.
    async fn read_status(&self) -> Result<CameraStatus, DeviceOpError> {
        let device_id = self.device_id.as_str();
        let key = self.fault_key("status");
        if let Err(e) = faults::check(&key).await {
            if let Some(reorder) = faults::take_unplug(&key) {
                crate::simulator::camera::unplug_sim_camera(device_id, reorder).await;
            }
            return Err(e);
        }
        // A stalled cooler never reaches its setpoint while every read
        // still succeeds.
        if !faults::is_stalled(&self.fault_key("cooler")) {
            crate::simulator::camera::advance_sim_cooler(device_id).await;
        }
        let state = crate::simulator::camera::sim_camera_state(device_id).await;
        let camera = get_sim_camera_for(device_id).read().await;
        if !camera.status.connected {
            return Err(not_connected("camera"));
        }
        let mut status = camera.status.clone();
        status.state = state;
        self.connected.store(true, Ordering::Relaxed);
        Ok(status)
    }

    async fn require_connected(&self) -> Result<(), DeviceOpError> {
        faults::check(&self.fault_key("command")).await?;
        if !get_sim_camera_for(&self.device_id)
            .read()
            .await
            .status
            .connected
        {
            return Err(not_connected("camera"));
        }
        Ok(())
    }

    async fn start(&self, params: ExposureParams) -> Result<(), DeviceOpError> {
        let device_id = self.device_id.as_str();
        faults::check("camera.start").await?;
        self.require_connected().await?;
        crate::simulator::camera::begin_sim_exposure_for(
            device_id,
            crate::simulator::camera::SimExposureRequest {
                secs: params.duration_secs,
                frame_type: params.frame_type,
                subframe: params
                    .subframe
                    .as_ref()
                    .map(|r| (r.start_x, r.start_y, r.width, r.height)),
            },
        )
        .await;
        let camera = get_sim_camera_for(device_id);
        let mut camera = camera.write().await;
        // A camera without the control ignores the request.
        if let Some(gain) = params.gain.filter(|_| camera.status.can_set_gain) {
            camera.status.gain = Some(gain);
        }
        if let Some(offset) = params.offset.filter(|_| camera.status.can_set_offset) {
            camera.status.offset = Some(offset);
        }
        camera.status.bin_x = params.bin_x;
        camera.status.bin_y = params.bin_y;
        tracing::info!("camera_start_exposure: Simulator exposure started");
        Ok(())
    }

    async fn read_frame(&self) -> Result<ImageData, DeviceOpError> {
        let device_id = self.device_id.as_str();
        let sim = self.read_status().await?;
        faults::check(&self.fault_key("download")).await?;
        if !get_sim_camera_for(device_id).read().await.status.connected {
            return Err(not_connected("camera"));
        }
        let request = crate::simulator::camera::get_sim_last_exposure_for(device_id)
            .read()
            .await
            .clone();
        // Claiming the frame refuses a download mid-exposure or after an
        // abort, and returns the camera to idle.
        crate::simulator::camera::take_sim_exposure_for_download(device_id)
            .await
            .map_err(|detail| DeviceOpError::hardware(Some(device_id.to_string()), detail))?;
        let frame = crate::simulator::capture::render_sim_frame(
            crate::simulator::capture::SimCaptureRequest {
                exposure_secs: request.secs,
                sensor_width: sim.sensor_width.max(1),
                sensor_height: sim.sensor_height.max(1),
                pixel_size_um: sim.pixel_size_x,
                gain: crate::simulator::camera::sim_render_gain(device_id, sim.gain.unwrap_or(0)),
                offset: sim.offset.unwrap_or(0),
                bin_x: sim.bin_x.max(1) as u32,
                bin_y: sim.bin_y.max(1) as u32,
                subframe: request.subframe,
                frame_type: request.frame_type,
                max_adu: sim.max_adu.clamp(1, u32::from(u16::MAX)) as u16,
                optics: crate::simulator::capture::SimOptics::for_camera(device_id),
            },
        )
        .await;
        Ok(ImageData {
            width: frame.width,
            height: frame.height,
            data: frame.data,
            bits_per_pixel: 16,
            bayer_pattern: None,
            metadata: skotiq_device::ImageMetadata {
                exposure_time: request.secs,
                gain: sim.gain,
                offset: sim.offset,
                bin_x: sim.bin_x,
                bin_y: sim.bin_y,
                temperature: sim.sensor_temp,
                subframe: request
                    .subframe
                    .map(|(start_x, start_y, width, height)| SubFrame {
                        start_x,
                        start_y,
                        width,
                        height,
                    }),
                ..Default::default()
            },
        })
    }

    /// Applies `change` to the connected camera's status.
    async fn command(
        &self,
        change: impl FnOnce(&mut CameraStatus) -> Result<(), DeviceOpError>,
    ) -> Result<(), DriverError> {
        let camera = get_sim_camera_for(&self.device_id);
        let mut camera = camera.write().await;
        if !camera.status.connected {
            return Err(refuse(not_connected("camera")));
        }
        change(&mut camera.status).map_err(refuse)
    }
}

fn device_status(status: &CameraStatus) -> skotiq_device::CameraStatus {
    skotiq_device::CameraStatus {
        state: status.state,
        sensor_temp: status.sensor_temp,
        cooler_power: status.cooler_power,
        target_temp: status.target_temp,
        cooler_on: status.cooler_on,
        gain: status.gain,
        offset: status.offset,
        bin_x: status.bin_x,
        bin_y: status.bin_y,
    }
}

#[async_trait]
impl DeviceDriver for SimCameraDriver {
    fn id(&self) -> &str {
        &self.device_id
    }

    fn name(&self) -> &str {
        "Simulated Camera"
    }

    fn vendor(&self) -> Vendor {
        Vendor::Other("Simulator".to_string())
    }

    fn is_connected(&self) -> bool {
        self.connected.load(Ordering::Relaxed)
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        get_sim_camera_for(&self.device_id)
            .write()
            .await
            .status
            .connected = true;
        Ok(())
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        get_sim_camera_for(&self.device_id)
            .write()
            .await
            .status
            .connected = false;
        tracing::info!("Simulator disconnected: id={} type=Camera", self.device_id);
        Ok(())
    }
}

#[async_trait]
impl CameraDriver for SimCameraDriver {
    async fn retrieve_capture(
        &mut self,
        _location: &str,
    ) -> Result<skotiq_device::CameraFile, DriverError> {
        Err(refuse(DeviceOpError::unsupported(
            "This camera keeps no captures to retrieve",
        )))
    }

    fn capabilities(&self) -> CameraCapabilities {
        crate::simulator::capabilities::camera_description(&self.device_id).capabilities
    }

    async fn describe(&self) -> CameraDescription {
        crate::simulator::capabilities::camera_description(&self.device_id)
    }

    async fn heartbeat(&self) -> Result<bool, DriverError> {
        Ok(get_sim_camera_for(&self.device_id)
            .read()
            .await
            .status
            .connected)
    }

    async fn report(&self) -> Result<CameraReport, DriverError> {
        let status = self.read_status().await.map_err(refuse)?;
        Ok(CameraReport {
            status: device_status(&status),
            sensor: SensorInfo {
                width: status.sensor_width,
                height: status.sensor_height,
                pixel_size_x: status.pixel_size_x,
                pixel_size_y: status.pixel_size_y,
                max_adu: status.max_adu,
                saturation_adu: status.saturation_adu,
                ..self.get_sensor_info()
            },
            can_cool: status.can_cool,
            can_set_gain: status.can_set_gain,
            can_set_offset: status.can_set_offset,
        })
    }

    async fn get_status(&self) -> Result<skotiq_device::CameraStatus, DriverError> {
        let status = self.read_status().await.map_err(refuse)?;
        Ok(device_status(&status))
    }

    async fn start_exposure(&mut self, params: ExposureParams) -> Result<(), DriverError> {
        #[cfg(test)]
        crate::simulator::assert_sim_singleton_held("the simulated camera's exposure");
        self.start(params).await.map_err(refuse)
    }

    async fn abort_exposure(&mut self) -> Result<(), DriverError> {
        self.require_connected().await.map_err(refuse)?;
        // A download after the abort has no frame to hand back and says so.
        crate::simulator::camera::abort_sim_exposure(&self.device_id).await;
        Ok(())
    }

    async fn is_exposure_complete(&self) -> Result<bool, DriverError> {
        faults::check("camera.exposure_status")
            .await
            .map_err(refuse)?;
        self.require_connected().await.map_err(refuse)?;
        Ok(crate::simulator::camera::sim_exposure_is_complete(&self.device_id).await)
    }

    async fn download_image(&mut self) -> Result<ImageData, DriverError> {
        self.read_frame().await.map_err(refuse)
    }

    async fn set_cooler(
        &mut self,
        enabled: bool,
        target_temp: Option<f64>,
    ) -> Result<(), DriverError> {
        self.command(|status| {
            status.cooler_on = Some(enabled);
            if let Some(target) = target_temp {
                status.target_temp = Some(target);
            }
            Ok(())
        })
        .await
    }

    async fn get_temperature(&self) -> Result<f64, DriverError> {
        let status = self.read_status().await.map_err(refuse)?;
        status.sensor_temp.ok_or(DriverError::NotSupported)
    }

    async fn get_cooler_power(&self) -> Result<f64, DriverError> {
        let status = self.read_status().await.map_err(refuse)?;
        status.cooler_power.ok_or(DriverError::NotSupported)
    }

    async fn set_gain(&mut self, gain: i32) -> Result<(), DriverError> {
        let accepted = crate::simulator::camera::sim_camera_accepted_gain(&self.device_id, gain);
        self.command(|status| {
            if !status.can_set_gain {
                return Err(DeviceOpError::unsupported(
                    "This simulated camera has no gain control",
                ));
            }
            status.gain = Some(accepted);
            Ok(())
        })
        .await
    }

    async fn set_offset(&mut self, offset: i32) -> Result<(), DriverError> {
        self.command(|status| {
            if !status.can_set_offset {
                return Err(DeviceOpError::unsupported(
                    "This simulated camera has no offset control",
                ));
            }
            status.offset = Some(offset);
            Ok(())
        })
        .await
    }

    async fn set_binning(&mut self, bin_x: i32, bin_y: i32) -> Result<(), DriverError> {
        self.command(|status| {
            status.bin_x = bin_x;
            status.bin_y = bin_y;
            Ok(())
        })
        .await
    }

    async fn set_subframe(&mut self, _subframe: Option<SubFrame>) -> Result<(), DriverError> {
        self.command(|_| Ok(())).await
    }

    fn get_sensor_info(&self) -> SensorInfo {
        crate::simulator::capabilities::camera_description(&self.device_id).sensor
    }
}

#[cfg(test)]
mod fault_injection_tests {
    use super::*;
    use crate::simulator::camera::get_sim_camera;
    use crate::simulator::faults::{Effect, FaultSpec, Trigger};

    async fn connected_camera() -> tokio::sync::MutexGuard<'static, ()> {
        let guard = crate::simulator::sim_singleton_test_lock().lock().await;
        faults::clear_all();
        get_sim_camera().write().await.status.connected = true;
        guard
    }

    fn camera() -> SimCameraDriver {
        SimCameraDriver::new("sim_camera_1")
    }

    #[tokio::test]
    async fn an_armed_fault_reaches_the_camera_status_read() {
        let _guard = connected_camera().await;
        faults::arm("camera.status", FaultSpec::not_implemented());

        let err = camera()
            .read_status()
            .await
            .expect_err("an armed fault must surface, not be swallowed");
        assert!(
            err.to_string().contains("0x80020009"),
            "the driver's own message must reach the app verbatim so the user is \
             not told something generic: {err}"
        );

        faults::clear_all();
        assert!(
            camera().read_status().await.is_ok(),
            "clearing the registry must restore normal behaviour"
        );
    }

    #[tokio::test]
    async fn a_transient_fault_lets_the_retry_through() {
        let _guard = connected_camera().await;
        faults::arm("camera.status", FaultSpec::transient("USB stall"));

        assert!(
            camera().read_status().await.is_err(),
            "first call must fail"
        );
        assert!(
            camera().read_status().await.is_ok(),
            "the retry must succeed, or 'retry once' can never be verified"
        );
        faults::clear_all();
    }

    #[tokio::test]
    async fn a_stalled_cooler_keeps_answering_while_never_cooling() {
        let _guard = connected_camera().await;
        {
            let mut cam = get_sim_camera().write().await;
            cam.status.target_temp = Some(-10.0);
            cam.status.sensor_temp = Some(20.0);
            cam.status.cooler_on = Some(true);
        }
        faults::arm(
            "camera.cooler",
            FaultSpec::new(Trigger::Always, Effect::Stall),
        );
        faults::check("camera.cooler")
            .await
            .expect("stall latching should not fail the status read");

        let first = camera().read_status().await.expect("reads keep succeeding");
        for _ in 0..5 {
            camera().read_status().await.expect("reads keep succeeding");
        }
        let last = camera().read_status().await.expect("reads keep succeeding");

        assert_eq!(
            first.sensor_temp, last.sensor_temp,
            "a stalled cooler must not drift toward setpoint; if it does, the \
             app can never be tested against warm darks"
        );
        let sensor = last
            .sensor_temp
            .expect("the sim reports a sensor temperature");
        let target = last.target_temp.expect("the sim reports a setpoint");
        assert!(
            (sensor - target).abs() > 1.0,
            "the sensor reached setpoint ({sensor}C vs {target}C) despite a stalled cooler"
        );
        faults::clear_all();
    }

    #[tokio::test]
    async fn a_mid_session_disconnect_is_reported_as_a_disconnect() {
        let _guard = connected_camera().await;
        faults::arm(
            "camera.status",
            FaultSpec::new(Trigger::Always, Effect::NotConnected),
        );
        let err = camera().read_status().await.expect_err("must fail");
        assert!(
            matches!(err, DeviceOpError::NotConnected { .. }),
            "a lost handle must read as a disconnection: {err:?}"
        );
        faults::clear_all();
    }
}
