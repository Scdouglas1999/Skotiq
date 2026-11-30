//! The simulated camera. The camera itself is the simulator's state for the
//! device id; this handle holds none, so one built for an id that never went
//! through connect answers exactly as the connected one does, and the
//! simulator's own gate says whether the camera is connected.

use crate::device_manager::rig::camera::{Camera, ExposureAborts};
use crate::device_manager::rig::RigDriver;
use crate::dispatch::error::DeviceOpError;
use crate::error::SkotiqError;
use crate::simulator::camera::get_sim_camera_for;
use async_trait::async_trait;
use skotiq_device::{DriverError, ImageData, SubFrame};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

pub(crate) struct SimCamera {
    device_id: String,
    aborts: Arc<ExposureAborts>,
}

impl SimCamera {
    fn failed(&self, what: String, error: DeviceOpError) -> DeviceOpError {
        DeviceOpError::caused_by(
            Some(self.device_id.clone()),
            format!("{what}: {error}"),
            error,
        )
    }

    async fn download(&self) -> Result<ImageData, DeviceOpError> {
        let device_id = self.device_id.as_str();
        // Project gain/offset/bin/temperature from the singleton so a
        // simulated download reflects whatever the test or UI
        // configured via set_gain / set_offset / set_binning /
        // set_cooler, and take the frame geometry from the SAME sensor
        // declaration the camera advertised.
        let sim = crate::simulator::gate::read_camera_status(device_id).await?;
        let request = crate::simulator::gate::read_camera_last_exposure(device_id).await?;
        // Claim the finished frame, which both refuses a download the
        // camera cannot honestly satisfy and returns it to idle so a
        // caller that polls completion afterwards is not told to keep
        // waiting. Ungated, this synthesized a full frame stamped with
        // the requested EXPTIME mid-exposure and after an abort, so a
        // cancelled or raced capture still produced a saved light frame.
        crate::simulator::camera::take_sim_exposure_for_download(device_id)
            .await
            .map_err(|detail| DeviceOpError::hardware(Some(device_id.to_string()), detail))?;
        // Synthetic download: an electron-domain frame whose star PSF
        // tracks focuser defocus, painting the sky the mount is actually
        // on. `crate::simulator::capture` is the single renderer for this path
        // and for the Imaging screen's manual capture, so a simulated
        // frame is plate-solvable however it was taken.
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
        let (width, height) = (frame.width, frame.height);
        Ok(ImageData {
            width,
            height,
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
                subframe: request.subframe.map(|(start_x, start_y, width, height)| {
                    skotiq_device::SubFrame {
                        start_x,
                        start_y,
                        width,
                        height,
                    }
                }),
                ..Default::default()
            },
        })
    }

    async fn apply_gain(&self, gain: i32) -> Result<(), DeviceOpError> {
        let device_id = self.device_id.as_str();
        // Mutate the singleton so a subsequent `camera_get_status` /
        // `camera_download_image` reflects the new gain. A real driver
        // wouldn't silently drop the value; the simulator must not
        // either.
        let cam = crate::simulator::camera::get_sim_camera_for(device_id);
        let mut cam = cam.write().await;
        if !cam.status.connected {
            return Err(DeviceOpError::not_connected(
                None,
                crate::simulator::gate::not_connected_camera(),
            ));
        }
        if !cam.status.can_set_gain {
            return Err(DeviceOpError::unsupported(
                "This simulated camera has no gain control",
            ));
        }
        cam.status.gain = Some(crate::simulator::camera::sim_camera_accepted_gain(
            device_id, gain,
        ));
        Ok(())
    }

    async fn apply_offset(&self, offset: i32) -> Result<(), DeviceOpError> {
        let device_id = self.device_id.as_str();
        let cam = crate::simulator::camera::get_sim_camera_for(device_id);
        let mut cam = cam.write().await;
        if !cam.status.connected {
            return Err(DeviceOpError::not_connected(
                None,
                crate::simulator::gate::not_connected_camera(),
            ));
        }
        if !cam.status.can_set_offset {
            return Err(DeviceOpError::unsupported(
                "This simulated camera has no offset control",
            ));
        }
        cam.status.offset = Some(offset);
        Ok(())
    }

    async fn apply_cooler(
        &self,
        enabled: bool,
        target_temp: Option<f64>,
    ) -> Result<(), DeviceOpError> {
        let device_id = self.device_id.as_str();
        let cam = crate::simulator::camera::get_sim_camera_for(device_id);
        let mut cam = cam.write().await;
        if !cam.status.connected {
            return Err(DeviceOpError::not_connected(
                None,
                crate::simulator::gate::not_connected_camera(),
            ));
        }
        cam.status.cooler_on = Some(enabled);
        if let Some(t) = target_temp {
            cam.status.target_temp = Some(t);
        }
        Ok(())
    }

    pub(crate) fn new(device_id: &str) -> Self {
        // Per device id, like the camera's own state, so every handle of one
        // simulated camera announces and hears the same aborts.
        static ABORTS: OnceLock<Mutex<HashMap<String, Arc<ExposureAborts>>>> = OnceLock::new();
        let aborts = ABORTS
            .get_or_init(Default::default)
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .entry(device_id.to_string())
            .or_insert_with(|| Arc::new(ExposureAborts::new()))
            .clone();
        Self {
            device_id: device_id.to_string(),
            aborts,
        }
    }
}

#[async_trait]
impl RigDriver for SimCamera {
    async fn disconnect(&self) -> Result<(), DriverError> {
        get_sim_camera_for(&self.device_id)
            .write()
            .await
            .status
            .connected = false;
        tracing::info!("Simulator disconnected: id={} type=Camera", self.device_id);
        Ok(())
    }

    async fn heartbeat(&self) -> Result<bool, crate::device_manager::failure::DeviceFailure> {
        Ok(get_sim_camera_for(&self.device_id)
            .read()
            .await
            .status
            .connected)
    }
}

#[async_trait]
impl Camera for SimCamera {
    fn aborts(&self) -> &ExposureAborts {
        &self.aborts
    }

    async fn start_exposure(
        &self,
        duration: f64,
        gain: Option<i32>,
        offset: Option<i32>,
        bin_x: i32,
        bin_y: i32,
        subframe: Option<SubFrame>,
        frame_type: skotiq_device::FrameType,
    ) -> Result<(), DeviceOpError> {
        let device_id = self.device_id.as_str();
        let start = async {
            crate::simulator::faults::check("camera.start").await?;
            crate::simulator::gate::require_camera_connected(device_id).await?;
            // Commit the requested settings to the singleton so the download
            // reports what this exposure was actually taken with. Skipping
            // this made the simulator answer with its defaults (gain 100 /
            // offset 10 / 1.0s) regardless of the request, so a simulated
            // run wrote FITS headers that contradicted the sequence — the
            // kind of disagreement that makes simulator testing worse than
            // no testing. `None` gain/offset still means "leave unchanged",
            // matching the real driver branches above.
            {
                // Starts the exposure CLOCK as well as recording the
                // duration: the simulator integrates for the time it was
                // asked for, so callers are paced the way real hardware
                // paces them.
                crate::simulator::camera::begin_sim_exposure_for(
                    device_id,
                    crate::simulator::camera::SimExposureRequest {
                        secs: duration,
                        frame_type,
                        subframe: subframe
                            .as_ref()
                            .map(|r| (r.start_x, r.start_y, r.width, r.height)),
                    },
                )
                .await;
                let sim = crate::simulator::camera::get_sim_camera_for(device_id);
                let mut guard = sim.write().await;
                // A camera without the control ignores the request.
                if let Some(g) = gain.filter(|_| guard.status.can_set_gain) {
                    guard.status.gain = Some(g);
                }
                if let Some(o) = offset.filter(|_| guard.status.can_set_offset) {
                    guard.status.offset = Some(o);
                }
                guard.status.bin_x = bin_x;
                guard.status.bin_y = bin_y;
            }
            tracing::info!("camera_start_exposure: Simulator exposure started");
            Ok(())
        };
        start.await.map_err(|e| {
            self.failed(
                format!("Failed to start simulator camera exposure on {device_id}"),
                e,
            )
        })
    }

    async fn is_exposure_complete(&self) -> Result<bool, DeviceOpError> {
        let device_id = self.device_id.as_str();
        // Complete only once the requested integration time has
        // elapsed, so the simulator paces a capture loop the way a real
        // camera does (see `SIM_EXPOSURE_START`). Refuse the call when
        // not connected, so callers can distinguish "nothing to expose"
        // from "no camera attached".
        crate::simulator::faults::check("camera.exposure_status").await?;
        crate::simulator::gate::require_camera_connected(device_id).await?;
        Ok(crate::simulator::camera::sim_exposure_is_complete(device_id).await)
    }

    async fn stop_exposure(&self) -> Result<(), DeviceOpError> {
        let device_id = self.device_id.as_str();
        crate::simulator::gate::require_camera_connected(device_id).await?;
        // Release a caller polling for completion, but remember that the
        // frame was abandoned: a download afterwards has nothing to
        // hand back and must say so.
        crate::simulator::camera::abort_sim_exposure(device_id).await;
        Ok(())
    }

    async fn read_frame(&self) -> Result<ImageData, DeviceOpError> {
        self.download().await.map_err(|e| {
            self.failed(
                format!(
                    "Failed to download image from simulator camera {}",
                    self.device_id
                ),
                e,
            )
        })
    }

    async fn capture_preview(&self) -> Result<Vec<u8>, DeviceOpError> {
        Err(DeviceOpError::unsupported(format!(
            "Live view preview is not supported for driver {:?} on camera {}",
            Some(crate::device::DriverType::Simulator),
            self.device_id
        )))
    }

    async fn status(&self) -> Result<crate::device::CameraStatus, DeviceOpError> {
        let device_id = self.device_id.as_str();
        crate::simulator::gate::read_camera_status(device_id).await
    }

    async fn recommended_settings(
        &self,
    ) -> Result<skotiq_device::CameraRecommendedSettings, DeviceOpError> {
        Ok(skotiq_device::CameraRecommendedSettings::default())
    }

    async fn set_gain(&self, gain: i32) -> Result<(), DeviceOpError> {
        self.apply_gain(gain).await.map_err(|e| {
            self.failed(
                format!(
                    "Failed to set simulator camera {} gain to {}",
                    self.device_id, gain
                ),
                e,
            )
        })
    }

    async fn set_offset(&self, offset: i32) -> Result<(), DeviceOpError> {
        self.apply_offset(offset).await
    }
    async fn use_readout_mode(
        &self,
        _name: &str,
    ) -> Result<crate::device_manager::rig::camera::ReadModeUse, DeviceOpError> {
        Ok(crate::device_manager::rig::camera::ReadModeUse::NoModes)
    }

    async fn set_cooler(
        &self,
        enabled: bool,
        target_temp: Option<f64>,
    ) -> Result<(), DeviceOpError> {
        self.apply_cooler(enabled, target_temp).await.map_err(|e| {
            let target = match target_temp {
                Some(t) => format!("{t}C"),
                None => "unchanged".to_string(),
            };
            self.failed(
                format!(
                    "Failed to set simulator camera {} cooler (enabled={enabled}, target={target})",
                    self.device_id
                ),
                e,
            )
        })
    }

    async fn describe(
        &self,
        device_id: &str,
    ) -> Result<skotiq_device::CameraDescription, SkotiqError> {
        Ok(crate::simulator::capabilities::camera_description(
            device_id,
        ))
    }
}
