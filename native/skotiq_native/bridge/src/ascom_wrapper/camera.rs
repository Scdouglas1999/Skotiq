//! ASCOM camera STA-thread wrapper.
//!
//! # `as`-cast policy
//!
//! Sensor and SAFEARRAY dimensions are ASCOM `int`s checked positive before
//! they become `u32`; image samples are clamped to `0..=65535` before `as u16`;
//! the readout-mode index and progress percent are small by construction.
//!
//! # `unwrap_or` policy
//!
//! ASCOM is a Win32 COM protocol where many `ICameraV3` / `ICameraV4`
//! properties are **optional** (the spec lets a driver throw
//! `PropertyNotImplemented` rather than implement them). The `skotiq_ascom`
//! crate surfaces those properties as `Result<T, AscomError>`. Where this
//! wrapper composes them into the cross-driver `CameraCapabilities` /
//! `CameraStatus` structs we substitute a *baseline value* defined by the
//! ASCOM Platform 7 conformance guide:
//!
//! * boolean Can*/Has* probes → `unwrap_or(false)` — "the driver did not
//!   declare support, treat as not-supported"
//! * integer dimensions (`camera_x_size`, `camera_y_size`, `max_bin_*`,
//!   `gain`, `offset`, `bin_x/y`) → `unwrap_or(1)` — the ASCOM minimum
//!   meaningful value (1×1 binning, single-pixel sensor); never zero so
//!   downstream image-math never divides by zero.
//! * `state` integer → `unwrap_or(0)` — `cameraIdle` (CameraStates enum).
//! * floats (`pixel_size_x/y`, exposure remaining) → `unwrap_or(0.0)` —
//!   "unknown to UI" rendering.
//! * `readout_modes()` / `supported_actions()` `Vec<String>` →
//!   `unwrap_or_default()` — empty list = driver did not expose the
//!   optional list, UI shows "no choice" picker.
//!
//! These are not fallbacks for hard failures: a failed call reaches its
//! caller as an error; only the optional properties above take a baseline.
use crate::ascom_wrapper::com::{CameraCom, Com};
use crate::ascom_wrapper::sta_device::StaDevice;
use crate::dispatch::error::DeviceOpError;
use crate::timeout_ops::Timeouts;
use skotiq_device::ascom::camera::{
    cooler_setpoint_to_write, exposes_to_light, readout_mode_name, CameraControl, CameraControls,
    Probe,
};
use skotiq_device::{
    CameraCapabilities, CameraDescription, CameraDriver, CameraState, CameraStatus, DeviceDriver,
    DriverError, ExposureParams, ImageData, ReadoutMode, SensorInfo, SubFrame, Vendor,
};
use skotiq_frame::ColorFilterArray;
use std::fmt::Debug;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLock};
use std::time::Duration;

use crate::ascom_exposure_apply::ExposureApplyTarget;

/// bridge the real ASCOM COM camera to the platform-independent
/// exposure-parameter apply function. Each method forwards to the matching
/// ICameraV3 property setter/getter on the underlying COM object.
impl ExposureApplyTarget for CameraCom {
    fn max_bin_x(&self) -> Result<i32, String> {
        CameraCom::max_bin_x(self).map_err(|e| e.to_string())
    }
    fn max_bin_y(&self) -> Result<i32, String> {
        CameraCom::max_bin_y(self).map_err(|e| e.to_string())
    }
    fn camera_x_size(&self) -> Result<i32, String> {
        CameraCom::camera_x_size(self).map_err(|e| e.to_string())
    }
    fn camera_y_size(&self) -> Result<i32, String> {
        CameraCom::camera_y_size(self).map_err(|e| e.to_string())
    }
    fn set_bin_x(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_bin_x(self, value).map_err(|e| e.to_string())
    }
    fn set_bin_y(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_bin_y(self, value).map_err(|e| e.to_string())
    }
    fn set_start_x(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_start_x(self, value).map_err(|e| e.to_string())
    }
    fn set_start_y(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_start_y(self, value).map_err(|e| e.to_string())
    }
    fn set_num_x(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_num_x(self, value).map_err(|e| e.to_string())
    }
    fn set_num_y(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_num_y(self, value).map_err(|e| e.to_string())
    }
    fn set_gain(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_gain(self, value).map_err(|e| e.to_string())
    }
    fn set_offset(&mut self, value: i32) -> Result<(), String> {
        CameraCom::set_offset(self, value).map_err(|e| e.to_string())
    }
}

/// The frame the camera holds, with what it says about it.
///
/// `ImageArray` is `[NumX][NumY]` and a SAFEARRAY stores its first dimension
/// fastest, so the copied samples are already row by row. EXPTIME is the
/// camera's `LastExposureDuration` where it has one. Gain and offset are read
/// back in the camera's mode; an unreadable setting is recorded as unknown so
/// the configured one stands in. A frame is never dropped for its metadata:
/// binning the camera will not read back is the binning the exposure was
/// started with. The read mode is the one in force, named as the camera
/// lists it.
fn download_frame(
    cam: &CameraCom,
    controls: &CameraControls,
    bayer_pattern: Option<ColorFilterArray>,
    commanded_secs: Option<f64>,
    commanded_bin: Option<(i32, i32)>,
) -> Result<ImageData, DriverError> {
    let (data, width, height) = cam
        .image_array()
        .map_err(|e| DriverError::SdkError(format!("Failed to download image: {e}")))?;
    let read_setting = |read: skotiq_ascom::AscomResult<i32>, control: &CameraControl| {
        read.ok().map(|wire| control.from_wire(wire))
    };
    Ok(ImageData {
        width: width as u32,
        height: height as u32,
        data: data.iter().map(|&v| v.clamp(0, 65535) as u16).collect(),
        bits_per_pixel: 16,
        bayer_pattern,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: cam
                .last_exposure_duration()
                .ok()
                .filter(|secs| *secs > 0.0)
                .or(commanded_secs)
                .unwrap_or(0.0),
            gain: read_setting(cam.gain(), &controls.gain),
            offset: read_setting(cam.offset(), &controls.offset),
            bin_x: bin_or_commanded("BinX", cam.bin_x(), commanded_bin.map(|bin| bin.0)),
            bin_y: bin_or_commanded("BinY", cam.bin_y(), commanded_bin.map(|bin| bin.1)),
            temperature: cam.ccd_temperature().ok(),
            readout_mode: readout_mode_name(cam.readout_mode().ok(), cam.readout_modes().ok()),
            ..Default::default()
        },
    })
}

/// One axis of a frame's binning: the camera's report, else the binning the
/// exposure was started with, else the 1 a camera connects at.
fn bin_or_commanded(
    what: &str,
    reported: skotiq_ascom::AscomResult<i32>,
    commanded: Option<i32>,
) -> i32 {
    reported.unwrap_or_else(|error| {
        tracing::warn!(
            "ASCOM camera did not report {what} for the frame: {error}. Recording the binning \
             the exposure was started with."
        );
        commanded.unwrap_or(1)
    })
}

/// ASCOM camera capabilities returned from the device
#[derive(Debug, Clone, Default)]
pub struct AscomCameraCapabilities {
    pub max_width: u32,
    pub max_height: u32,
    /// ADC resolution BUCKET (8/16/32) inferred from `MaxADU`. Precision only —
    /// never a full-scale divisor. Use [`AscomCameraCapabilities::max_adu`].
    pub bit_depth: u32,
    /// ASCOM `ICameraV3.MaxADU` verbatim: the largest value the driver can put in
    /// a pixel. This is the pixel-container full scale and the only field that
    /// may be used to scale percentages / saturation. Reconstructing it from
    /// `bit_depth` as `2^bit_depth - 1` is wrong in both directions: 65535 for a
    /// driver honestly reporting 4095, and see `SensorInfo::max_adu` for the
    /// left-justified case.
    pub max_adu: u32,
    pub has_shutter: bool,
    pub can_set_ccd_temperature: bool,
    pub can_bin: bool,
    pub max_bin_x: i32,
    pub max_bin_y: i32,
    pub can_abort_exposure: bool,
    pub can_stop_exposure: bool,
    /// How the camera offers gain and offset (`skotiq_device::ascom::camera`).
    pub controls: CameraControls,
    pub can_asymmetric_bin: bool,
    pub exposure_min: Option<f64>,
    pub exposure_max: Option<f64>,
    pub pixel_size_x: Option<f64>,
    pub pixel_size_y: Option<f64>,
    pub is_color: bool,
    pub bayer_pattern: Option<ColorFilterArray>,
    pub sensor_name: Option<String>,
    pub readout_modes: Vec<String>,
}

/// The camera's COM object on the STA worker, with what the worker keeps
/// between calls.
struct Worker {
    cam: CameraCom,
    /// How the camera offers gain and offset, and its Bayer pattern: read
    /// with the capabilities at connect, used by every later call.
    controls: CameraControls,
    bayer_pattern: Option<ColorFilterArray>,
    /// ASCOM has no "last commanded exposure duration" property: the one
    /// started with stands in for an unreadable `LastExposureDuration`.
    /// Cleared on abort, stop, download and disconnect.
    last_exposure_duration: Option<f64>,
    last_exposure_bin: Option<(i32, i32)>,
}

/// The driver is told `Connected = false` when the wrapper goes away; the
/// COM object is then released on the worker.
fn close(worker: &mut Worker) {
    if let Err(e) = worker.cam.disconnect() {
        tracing::warn!("ASCOM camera STA-worker shutdown disconnect failed: {}", e);
    }
}

impl Worker {
    fn over(cam: CameraCom) -> Self {
        Self {
            cam,
            controls: CameraControls::default(),
            bayer_pattern: None,
            last_exposure_duration: None,
            last_exposure_bin: None,
        }
    }

    /// A reconnect may reach another driver instance (another camera picked
    /// in SetupDialog): the in-flight exposure tracking does not carry over.
    fn disconnect(&mut self) -> Result<(), DriverError> {
        self.last_exposure_duration = None;
        self.cam.disconnect().map_err(super::ascom_error)
    }

    fn status(&self) -> CameraStatus {
        let cam = &self.cam;
        let full_status = cam.get_full_status();
        // The ASCOM numbering, as the Alpaca path reads it.
        let state = full_status
            .state
            .map_or(CameraState::Idle, CameraState::from);
        if let Some(temp) = full_status.thermal.temperature {
            tracing::debug!("ASCOM camera temperature: {}C", temp);
        }
        if let Some(power) = full_status.thermal.cooler_power {
            tracing::debug!("ASCOM cooler power: {}%", power);
        }
        // The driver's own setpoint: SetCCDTemperature is readable.
        let target_temp = if full_status.thermal.can_set_temperature.unwrap_or(false) {
            cam.ccd_temperature_setpoint().ok()
        } else {
            None
        };
        CameraStatus {
            state,
            sensor_temp: full_status.thermal.temperature,
            cooler_power: full_status.thermal.cooler_power,
            target_temp,
            cooler_on: full_status.thermal.cooler_on,
            gain: Some(
                full_status
                    .exposure_settings
                    .gain
                    .map_or(0, |wire| self.controls.gain.from_wire(wire)),
            ),
            offset: Some(
                full_status
                    .exposure_settings
                    .offset
                    .map_or(0, |wire| self.controls.offset.from_wire(wire)),
            ),
            bin_x: full_status.exposure_settings.bin_x.unwrap_or(1),
            bin_y: full_status.exposure_settings.bin_y.unwrap_or(1),
        }
    }

    /// Sensor size and `MaxADU` are load-bearing for every image operation:
    /// a failed or nonsensical read fails the whole read instead of making
    /// up a 1x1 sensor or a bit depth.
    fn capabilities(&mut self) -> Result<AscomCameraCapabilities, DriverError> {
        let cam = &self.cam;
        let sensor_config = cam.get_sensor_config();
        let width = match sensor_config.width {
            Some(w) if w > 0 => w as u32,
            Some(w) => {
                return Err(DriverError::SdkError(format!(
                    "ASCOM camera reported invalid CameraXSize={}",
                    w
                )))
            }
            None => {
                return Err(DriverError::SdkError(
                    "ASCOM camera CameraXSize property failed".to_string(),
                ))
            }
        };
        let height = match sensor_config.height {
            Some(h) if h > 0 => h as u32,
            Some(h) => {
                return Err(DriverError::SdkError(format!(
                    "ASCOM camera reported invalid CameraYSize={}",
                    h
                )))
            }
            None => {
                return Err(DriverError::SdkError(
                    "ASCOM camera CameraYSize property failed".to_string(),
                ))
            }
        };
        let max_adu = cam.max_adu().map_err(|e| {
            DriverError::SdkError(format!("ASCOM camera MaxADU property failed: {}", e))
        })?;
        let bit_depth = if max_adu > 65535 {
            32
        } else if max_adu > 255 {
            16
        } else {
            8
        };

        // Colour and Bayer order are independent answers: a direct-colour
        // sensor (SensorType 1) is colour with no BAYERPAT at all. An
        // unreadable SensorType reads monochrome, because debayering a mono
        // frame is a no-op while a wrong debayer is not.
        let sensor_type = sensor_config.sensor_type.unwrap_or(0);
        let is_color = skotiq_device::ascom::sensor_type::is_colour_sensor(sensor_type);
        self.bayer_pattern = skotiq_device::ascom::sensor_type::bayer_pattern_from_sensor(
            sensor_type,
            sensor_config.bayer_offset_x,
            sensor_config.bayer_offset_y,
        )
        .map(ColorFilterArray::from);

        // A colour sensor with no nameable Bayer order is left undebayered.
        // This read happens once per connect, so it is named here once; the
        // capabilities carry the same fact (`is_color` beside no
        // `bayer_pattern`).
        if let Some(reason) = skotiq_device::ascom::sensor_type::debayer_skip_reason(sensor_type) {
            tracing::warn!("ASCOM camera reports a {}", reason);
        }

        // ReadoutModes is optional in ICameraV3: absent is no list.
        let readout_modes = cam.readout_modes().unwrap_or_default();
        fn probe<T>(read: skotiq_ascom::AscomResult<T>) -> Probe<T> {
            Probe::from(read.map_err(super::ascom_error))
        }
        self.controls = CameraControls {
            gain: CameraControl::detect(
                probe(cam.gain()),
                probe(cam.gains()),
                probe(cam.gain_min()),
                probe(cam.gain_max()),
            ),
            offset: CameraControl::detect(
                probe(cam.offset()),
                probe(cam.offsets()),
                probe(cam.offset_min()),
                probe(cam.offset_max()),
            ),
        };
        let can_asymmetric_bin =
            skotiq_device::ascom::optional(cam.can_asymmetric_bin().map_err(super::ascom_error))?
                .unwrap_or(false);
        Ok(AscomCameraCapabilities {
            max_width: width,
            max_height: height,
            bit_depth,
            max_adu: u32::try_from(max_adu).unwrap_or(65535),
            has_shutter: cam.has_shutter().unwrap_or(false),
            can_set_ccd_temperature: cam.can_set_ccd_temperature().unwrap_or(false),
            can_bin: sensor_config.max_bin_x.unwrap_or(1) > 1,
            max_bin_x: sensor_config.max_bin_x.unwrap_or(1),
            max_bin_y: sensor_config.max_bin_y.unwrap_or(1),
            can_abort_exposure: cam.can_abort_exposure().unwrap_or(false),
            can_stop_exposure: cam.can_stop_exposure().unwrap_or(false),
            controls: self.controls.clone(),
            can_asymmetric_bin,
            exposure_min: cam.exposure_min().ok(),
            exposure_max: cam.exposure_max().ok(),
            pixel_size_x: sensor_config.pixel_size_x,
            pixel_size_y: sensor_config.pixel_size_y,
            is_color,
            bayer_pattern: self.bayer_pattern,
            sensor_name: cam.sensor_name().ok(),
            readout_modes,
        })
    }

    /// The frame's binning, gain, offset and geometry are applied before the
    /// exposure starts (`ascom_exposure_apply`); any setter that fails fails
    /// the start, so a frame is never shot at the camera's previous settings.
    fn start_exposure(&mut self, params: ExposureParams) -> Result<(), DriverError> {
        tracing::info!(
            "ASCOM: StartExposure called with duration={} bin={}x{} gain={:?} offset={:?}",
            params.duration_secs,
            params.bin_x,
            params.bin_y,
            params.gain,
            params.offset
        );
        if let Err(e) = crate::ascom_exposure_apply::apply_exposure_params(
            &mut self.cam,
            params.bin_x,
            params.bin_y,
            params.gain,
            params.offset,
            &params.subframe,
            &self.controls,
        ) {
            tracing::error!("ASCOM: failed to apply exposure params: {}", e);
            return Err(DriverError::SdkError(format!(
                "Failed to apply exposure parameters: {}",
                e
            )));
        }
        let light = exposes_to_light(params.frame_type);
        match self.cam.start_exposure(params.duration_secs, light) {
            Ok(_) => {
                tracing::info!("ASCOM: start_exposure succeeded");
                self.last_exposure_duration = Some(params.duration_secs);
                self.last_exposure_bin = Some((params.bin_x, params.bin_y));
                Ok(())
            }
            Err(e) => {
                tracing::error!("ASCOM: start_exposure failed: {}", e);
                Err(DriverError::SdkError(format!(
                    "Failed to start exposure: {}",
                    e
                )))
            }
        }
    }

    fn abort_exposure(&mut self) -> Result<(), DriverError> {
        tracing::info!("ASCOM: AbortExposure called");
        let result = self
            .cam
            .abort_exposure()
            .map_err(|e| super::ascom_error_in("Failed to abort exposure", e));
        if result.is_ok() {
            self.last_exposure_duration = None;
        }
        result
    }

    fn stop_exposure(&mut self) -> Result<(), DriverError> {
        let result = self
            .cam
            .stop_exposure()
            .map_err(|e| super::ascom_error_in("Failed to stop exposure", e));
        if result.is_ok() {
            self.last_exposure_duration = None;
        }
        result
    }

    fn is_exposure_complete(&self) -> Result<bool, DriverError> {
        match self.cam.image_ready() {
            Ok(ready) => {
                tracing::debug!("ASCOM: image_ready() returned {}", ready);
                Ok(ready)
            }
            Err(e) => {
                tracing::error!("ASCOM: image_ready() failed: {}", e);
                Err(DriverError::SdkError(format!(
                    "Failed to check image ready: {}",
                    e
                )))
            }
        }
    }

    fn download_image(&mut self) -> Result<ImageData, DriverError> {
        let result = download_frame(
            &self.cam,
            &self.controls,
            self.bayer_pattern,
            self.last_exposure_duration,
            self.last_exposure_bin,
        );
        self.last_exposure_duration = None;
        result
    }

    fn set_subframe(&mut self, subframe: Option<SubFrame>) -> Result<(), DriverError> {
        let cam = &mut self.cam;
        let read = |r: skotiq_ascom::AscomResult<i32>, what: &str| {
            r.map_err(|e| DriverError::SdkError(format!("Failed to read {what}: {e}")))
        };
        let frame = skotiq_device::ascom::camera::frame_geometry(
            (
                read(cam.camera_x_size(), "CameraXSize")?,
                read(cam.camera_y_size(), "CameraYSize")?,
            ),
            (
                read(cam.max_bin_x(), "MaxBinX")?,
                read(cam.max_bin_y(), "MaxBinY")?,
            ),
            (read(cam.bin_x(), "BinX")?, read(cam.bin_y(), "BinY")?),
            subframe.as_ref(),
        )?;
        cam.set_start_x(frame.start_x)
            .and_then(|_| cam.set_start_y(frame.start_y))
            .and_then(|_| cam.set_num_x(frame.num_x))
            .and_then(|_| cam.set_num_y(frame.num_y))
            .map_err(|e| DriverError::SdkError(format!("Failed to set the frame: {e}")))
    }

    fn set_binning(&mut self, bin_x: i32, bin_y: i32) -> Result<(), DriverError> {
        tracing::info!("ASCOM: SetBinning called: {}x{}", bin_x, bin_y);
        let cam = &mut self.cam;
        let max_bin_x = cam.max_bin_x().unwrap_or(1);
        let max_bin_y = cam.max_bin_y().unwrap_or(1);
        if bin_x > max_bin_x || bin_y > max_bin_y {
            return Err(DriverError::SdkError(format!(
                "Binning {}x{} exceeds max {}x{}",
                bin_x, bin_y, max_bin_x, max_bin_y
            )));
        }
        cam.set_bin_x(bin_x)
            .and_then(|_| cam.set_bin_y(bin_y))
            .map_err(|e| DriverError::SdkError(format!("Failed to set binning: {e}")))
    }

    fn set_gain(&mut self, gain: i32) -> Result<(), DriverError> {
        tracing::info!("ASCOM: SetGain called: {}", gain);
        let wire = self.controls.gain.to_wire(gain, "Gain")?;
        self.cam
            .set_gain(wire)
            .map_err(|e| DriverError::SdkError(format!("Failed to set gain: {e}")))
    }

    fn set_offset(&mut self, offset: i32) -> Result<(), DriverError> {
        tracing::info!("ASCOM: SetOffset called: {}", offset);
        let wire = self.controls.offset.to_wire(offset, "Offset")?;
        self.cam
            .set_offset(wire)
            .map_err(|e| DriverError::SdkError(format!("Failed to set offset: {e}")))
    }

    fn set_readout_mode(&mut self, mode_index: i32) -> Result<(), DriverError> {
        tracing::info!("ASCOM: SetReadoutMode called: {}", mode_index);
        self.cam
            .set_readout_mode(mode_index)
            .map_err(|e| super::ascom_error_in("Failed to set readout mode", e))
    }

    fn readout_mode(&self) -> Option<String> {
        readout_mode_name(self.cam.readout_mode().ok(), self.cam.readout_modes().ok())
    }

    fn set_cooler(&mut self, enabled: bool, target_temp: Option<f64>) -> Result<(), DriverError> {
        tracing::info!(
            "ASCOM: SetCooler called: enabled={}, temp={:?}",
            enabled,
            target_temp
        );
        let cam = &mut self.cam;
        let writable =
            cooler_setpoint_to_write(enabled, target_temp, cam.can_set_ccd_temperature().ok());
        if target_temp.is_some() && writable.is_none() {
            tracing::info!(
                "ASCOM: no SetCCDTemperature write (enabled={}, requested={:?}): the driver does \
                 not take a setpoint here",
                enabled,
                target_temp
            );
        }
        let mut outcome = Ok(());
        if let Some(t) = writable {
            outcome = cam.set_ccd_temperature(t);
        }
        if outcome.is_ok() {
            outcome = cam.set_cooler_on(enabled);
        }
        outcome.map_err(|e| super::ascom_error_in("Failed to set cooler", e))
    }

    /// Whether the driver answers a `Connected` read.
    fn heartbeat(&self) -> bool {
        match self.cam.heartbeat() {
            Ok(()) => true,
            Err(e) => {
                tracing::warn!("ASCOM heartbeat failed: {}", e);
                false
            }
        }
    }
}

/// Wrapper for ASCOM Camera whose COM object lives on the shared STA worker.
pub struct AscomCameraWrapper {
    id: String,
    name: String,
    device: StaDevice<Worker>,
    connected: AtomicBool,
    cached_capabilities: Arc<RwLock<CameraCapabilities>>,
    cached_sensor_info: Arc<RwLock<SensorInfo>>,
    cached_readout_modes: RwLock<Vec<ReadoutMode>>,
    cached_controls: RwLock<CameraControls>,
    cached_description: RwLock<CameraDescription>,
}

impl Debug for AscomCameraWrapper {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AscomCameraWrapper")
            .field("id", &self.id)
            .finish()
    }
}

impl AscomCameraWrapper {
    pub fn new(prog_id: String) -> Result<Self, String> {
        let create_id = prog_id.clone();
        let (device, ()) = StaDevice::open(
            "Camera",
            move || {
                Com::open(&create_id)
                    .map(|com| Worker::over(CameraCom::over(com)))
                    .map_err(|e| format!("Failed to create ASCOM camera: {e}"))
            },
            |_| (),
            close,
        )?;
        Ok(Self::over(prog_id, device))
    }

    fn over(prog_id: String, device: StaDevice<Worker>) -> Self {
        Self {
            id: prog_id.clone(),
            name: prog_id,
            device: device.stopped_as(|| {
                DeviceOpError::Message("Unknown error: Worker thread dead".to_string())
            }),
            connected: AtomicBool::new(false),
            cached_capabilities: Arc::default(),
            cached_sensor_info: Arc::default(),
            cached_readout_modes: RwLock::new(Vec::new()),
            cached_controls: RwLock::new(CameraControls::default()),
            cached_description: RwLock::new(CameraDescription::default()),
        }
    }

    fn map_camera_capabilities(caps: &AscomCameraCapabilities) -> CameraCapabilities {
        CameraCapabilities {
            can_cool: caps.can_set_ccd_temperature,
            can_set_gain: caps.controls.gain.is_present(),
            can_set_offset: caps.controls.offset.is_present(),
            can_set_binning: caps.can_bin,
            can_subframe: true,
            has_shutter: caps.has_shutter,
            has_guider_port: false,
            max_bin_x: caps.max_bin_x.max(1),
            max_bin_y: caps.max_bin_y.max(1),
            supports_readout_modes: !caps.readout_modes.is_empty(),
        }
    }

    fn map_sensor_info(caps: &AscomCameraCapabilities) -> SensorInfo {
        let bit_depth = caps.bit_depth.max(1);
        // `SensorInfo::max_adu` is the pixel-container full scale, which for an
        // ASCOM driver is exactly `MaxADU`. Re-deriving it from the bucketed
        // bit-depth turned an honest `MaxADU: 4095` into 65535. 0 would mean the
        // driver reported no usable range; fall back to the 16-bit ceiling.
        let max_adu = if caps.max_adu == 0 {
            65535
        } else {
            caps.max_adu
        };
        SensorInfo {
            width: caps.max_width,
            height: caps.max_height,
            pixel_size_x: caps.pixel_size_x.unwrap_or(0.0),
            pixel_size_y: caps.pixel_size_y.unwrap_or(0.0),
            max_adu,
            bit_depth,
            color: caps.is_color,
            bayer_pattern: caps.bayer_pattern,
            saturation_adu: None,
        }
    }

    fn map_readout_modes(caps: &AscomCameraCapabilities) -> Vec<ReadoutMode> {
        caps.readout_modes
            .iter()
            .enumerate()
            .map(|(index, name)| ReadoutMode {
                name: name.clone(),
                description: name.clone(),
                index: index as i32,
                gain_min: None,
                gain_max: None,
                offset_min: None,
                offset_max: None,
            })
            .collect()
    }

    /// What the camera's capability read says it can do and how its sensor
    /// is built.
    pub(crate) fn description(caps: &AscomCameraCapabilities) -> CameraDescription {
        CameraDescription {
            capabilities: Self::map_camera_capabilities(caps),
            sensor: Self::map_sensor_info(caps),
            gain_range: caps.controls.gain.range(),
            offset_range: caps.controls.offset.range(),
            iso_speeds: caps.controls.gain.iso_speeds(),
            readout_modes: Self::map_readout_modes(caps),
            // ICameraV3 has a set-point but no property bounding it.
            cooler_temp_range: None,
            exposure_range: caps.exposure_min.zip(caps.exposure_max),
            can_abort_exposure: caps.can_abort_exposure,
            can_stop_exposure: caps.can_stop_exposure,
            can_asymmetric_bin: caps.can_asymmetric_bin,
            sensor_type: caps.sensor_name.clone(),
        }
    }

    /// What connect last read of the capabilities and the sensor, shared
    /// with whoever answers for the camera without its lock.
    pub(crate) fn cached(&self) -> (Arc<RwLock<CameraCapabilities>>, Arc<RwLock<SensorInfo>>) {
        (
            Arc::clone(&self.cached_capabilities),
            Arc::clone(&self.cached_sensor_info),
        )
    }

    fn update_capability_cache(&self, caps: &AscomCameraCapabilities) {
        if let Ok(mut lock) = self.cached_capabilities.write() {
            *lock = Self::map_camera_capabilities(caps);
        }
        if let Ok(mut lock) = self.cached_sensor_info.write() {
            *lock = Self::map_sensor_info(caps);
        }
        if let Ok(mut lock) = self.cached_readout_modes.write() {
            *lock = Self::map_readout_modes(caps);
        }
        if let Ok(mut lock) = self.cached_controls.write() {
            *lock = caps.controls.clone();
        }
        if let Ok(mut lock) = self.cached_description.write() {
            *lock = Self::description(caps);
        }
    }

    fn control_range(
        &self,
        pick: fn(&CameraControls) -> &CameraControl,
    ) -> Result<(i32, i32), DriverError> {
        self.cached_controls
            .read()
            .ok()
            .and_then(|controls| pick(&controls).range())
            .ok_or(DriverError::NotSupported)
    }

    /// Display the ASCOM driver SetupDialog to choose device/config
    /// This is used to let the user select which camera to use when multiple are connected
    pub async fn setup_dialog(&self) -> Result<(), DriverError> {
        // The dialog waits on the user.
        self.device
            .run_as("setup_dialog", Duration::from_secs(300), |w| {
                w.cam.setup_dialog().map_err(super::ascom_error)
            })
            .await
    }

    /// Get the camera's capabilities by querying the ASCOM device
    ///
    /// This queries all capability-related properties from the camera and returns
    /// a comprehensive capabilities struct. The device should be connected before
    /// calling this method.
    pub async fn get_capabilities(&self) -> Result<AscomCameraCapabilities, DriverError> {
        let caps = self
            .device
            .run_as("get_capabilities", Timeouts::property_read(), |w| {
                w.capabilities()
            })
            .await?;
        self.update_capability_cache(&caps);
        Ok(caps)
    }

    /// Whether the driver still answers a `Connected` read.
    pub async fn heartbeat(&self) -> Result<bool, DriverError> {
        self.device
            .run_as("heartbeat", Timeouts::heartbeat(), |w| Ok(w.heartbeat()))
            .await
    }

    pub async fn stop_exposure(&mut self) -> Result<(), DriverError> {
        self.device
            .run_as("stop_exposure", Timeouts::property_write(), |w| {
                w.stop_exposure()
            })
            .await
    }
}

#[async_trait::async_trait]
impl DeviceDriver for AscomCameraWrapper {
    fn id(&self) -> &str {
        &self.id
    }

    fn name(&self) -> &str {
        &self.name
    }

    fn vendor(&self) -> Vendor {
        Vendor::Other("ASCOM".to_string())
    }

    fn is_connected(&self) -> bool {
        self.connected.load(Ordering::SeqCst)
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        self.device
            .run_as("connect", Timeouts::connection(), |w| {
                w.cam.connect().map_err(super::ascom_error)
            })
            .await?;
        self.connected.store(true, Ordering::SeqCst);
        // Sensor size and bit depth are load-bearing for every
        // downstream image operation. If the device cannot answer those
        // properties immediately after connect, the camera is unusable and
        // must be marked Disconnected instead of pretending the connection
        // succeeded — otherwise the bridge dispatch would fabricate a 1x1
        // sensor for the first frame.
        if let Err(err) = self.get_capabilities().await {
            tracing::error!(
                "ASCOM camera capability refresh failed after connect; marking Disconnected: {}",
                err
            );
            self.connected.store(false, Ordering::SeqCst);
            // Best-effort hardware disconnect so the COM device is not left
            // in a half-connected state.
            let _ = self
                .device
                .run_as("disconnect", Timeouts::connection(), |w| w.disconnect())
                .await;
            return Err(err);
        }
        Ok(())
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        if let Err(err) = self.stop_exposure().await {
            tracing::warn!("Failed to stop exposure before disconnect: {}", err);
        }
        let result = self
            .device
            .run_as("disconnect", Timeouts::connection(), |w| w.disconnect())
            .await;
        if result.is_ok() {
            self.connected.store(false, Ordering::SeqCst);
            if let Ok(mut caps) = self.cached_capabilities.write() {
                *caps = CameraCapabilities::default();
            }
            if let Ok(mut info) = self.cached_sensor_info.write() {
                *info = SensorInfo::default();
            }
            if let Ok(mut modes) = self.cached_readout_modes.write() {
                modes.clear();
            }
            if let Ok(mut controls) = self.cached_controls.write() {
                *controls = CameraControls::default();
            }
            if let Ok(mut description) = self.cached_description.write() {
                *description = CameraDescription::default();
            }
        }
        result
    }
}

#[async_trait::async_trait]
impl CameraDriver for AscomCameraWrapper {
    fn capabilities(&self) -> CameraCapabilities {
        self.cached_capabilities
            .read()
            .map(|caps| caps.clone())
            .unwrap_or_default()
    }

    async fn get_status(&self) -> Result<CameraStatus, DriverError> {
        self.device
            .run_as("get_status", Timeouts::property_read(), |w| Ok(w.status()))
            .await
    }

    async fn start_exposure(&mut self, params: ExposureParams) -> Result<(), DriverError> {
        self.device
            .run_as("start_exposure", Timeouts::exposure_start(), move |w| {
                w.start_exposure(params)
            })
            .await
    }

    async fn abort_exposure(&mut self) -> Result<(), DriverError> {
        self.device
            .run_as("abort_exposure", Timeouts::property_write(), |w| {
                w.abort_exposure()
            })
            .await
    }

    async fn is_exposure_complete(&self) -> Result<bool, DriverError> {
        self.device
            .run_as("is_exposure_complete", Timeouts::property_read(), |w| {
                w.is_exposure_complete()
            })
            .await
    }

    async fn download_image(&mut self) -> Result<ImageData, DriverError> {
        self.device
            .run_as("download_image", Timeouts::image_download_large(), |w| {
                w.download_image()
            })
            .await
    }

    async fn set_cooler(
        &mut self,
        enabled: bool,
        target_temp: Option<f64>,
    ) -> Result<(), DriverError> {
        self.device
            .run_as("set_cooler", Timeouts::property_write(), move |w| {
                w.set_cooler(enabled, target_temp)
            })
            .await
    }

    async fn get_temperature(&self) -> Result<f64, DriverError> {
        // Temperature is included in status
        let status = self.get_status().await?;
        status.sensor_temp.ok_or(DriverError::NotSupported)
    }

    async fn get_cooler_power(&self) -> Result<f64, DriverError> {
        // Cooler power is included in status
        let status = self.get_status().await?;
        status.cooler_power.ok_or(DriverError::NotSupported)
    }

    async fn set_gain(&mut self, gain: i32) -> Result<(), DriverError> {
        self.device
            .run_as("set_gain", Timeouts::property_write(), move |w| {
                w.set_gain(gain)
            })
            .await
    }

    async fn get_gain(&self) -> Result<i32, DriverError> {
        // Gain is included in status
        let status = self.get_status().await?;
        status
            .gain
            .ok_or_else(|| DriverError::SdkError("the camera did not report its gain".to_string()))
    }

    async fn set_offset(&mut self, offset: i32) -> Result<(), DriverError> {
        self.device
            .run_as("set_offset", Timeouts::property_write(), move |w| {
                w.set_offset(offset)
            })
            .await
    }

    async fn get_offset(&self) -> Result<i32, DriverError> {
        // Offset is included in status
        let status = self.get_status().await?;
        status.offset.ok_or_else(|| {
            DriverError::SdkError("the camera did not report its offset".to_string())
        })
    }

    async fn set_binning(&mut self, bin_x: i32, bin_y: i32) -> Result<(), DriverError> {
        self.device
            .run_as("set_binning", Timeouts::property_write(), move |w| {
                w.set_binning(bin_x, bin_y)
            })
            .await
    }

    async fn get_binning(&self) -> Result<(i32, i32), DriverError> {
        // Binning is included in status
        let status = self.get_status().await?;
        Ok((status.bin_x, status.bin_y))
    }

    async fn set_subframe(&mut self, subframe: Option<SubFrame>) -> Result<(), DriverError> {
        self.device
            .run_as("set_subframe", Timeouts::property_write(), move |w| {
                w.set_subframe(subframe)
            })
            .await
    }

    fn get_sensor_info(&self) -> SensorInfo {
        self.cached_sensor_info
            .read()
            .map(|info| info.clone())
            .unwrap_or_default()
    }

    async fn get_readout_modes(&self) -> Result<Vec<ReadoutMode>, DriverError> {
        if let Ok(cached) = self.cached_readout_modes.read() {
            if !cached.is_empty() {
                return Ok(cached.clone());
            }
        }
        let _ = self.get_capabilities().await?;
        self.cached_readout_modes
            .read()
            .map(|modes| modes.clone())
            .map_err(|_| DriverError::Unknown("Failed to read readout mode cache".to_string()))
    }

    async fn get_readout_mode(&self) -> Result<Option<String>, DriverError> {
        self.device
            .run_as("get_readout_mode", Timeouts::property_read(), |w| {
                Ok(w.readout_mode())
            })
            .await
    }

    async fn set_readout_mode(&mut self, mode: &ReadoutMode) -> Result<(), DriverError> {
        let index = mode.index;
        self.device
            .run_as("set_readout_mode", Timeouts::property_write(), move |w| {
                w.set_readout_mode(index)
            })
            .await
    }

    async fn get_gain_range(&self) -> Result<(i32, i32), DriverError> {
        self.control_range(|controls| &controls.gain)
    }

    /// The capabilities read now; a read the driver refuses mid-session
    /// leaves the camera as the last read (at connect) described it.
    async fn describe(&self) -> CameraDescription {
        match self.get_capabilities().await {
            Ok(caps) => Self::description(&caps),
            Err(e) => {
                tracing::warn!(
                    "ASCOM camera {} refused its capability read: {}. Describing it as last read.",
                    self.id,
                    e
                );
                self.cached_description
                    .read()
                    .map(|description| description.clone())
                    .unwrap_or_default()
            }
        }
    }

    async fn get_offset_range(&self) -> Result<(i32, i32), DriverError> {
        self.control_range(|controls| &controls.offset)
    }
}

/// A wrapper whose worker is the real one, over the scripted camera of
/// `fake_com::camera`, not yet connected. Each COM call the worker makes is
/// handed to `saw` as one line.
#[cfg(test)]
pub(crate) fn build_recording_camera_wrapper(
    refuse: &'static [&'static str],
    saw: impl Fn(String) + Send + 'static,
) -> AscomCameraWrapper {
    use crate::ascom_wrapper::fake_com::camera;
    scripted_camera_wrapper(camera(refuse), saw)
}

#[cfg(test)]
pub(crate) fn scripted_camera_wrapper(
    script: impl FnMut(&crate::ascom_wrapper::fake_com::Call<'_>) -> crate::ascom_wrapper::fake_com::Answer
        + Send
        + 'static,
    saw: impl Fn(String) + Send + 'static,
) -> AscomCameraWrapper {
    use crate::ascom_wrapper::fake_com::Scripted;
    let device = StaDevice::on_test_thread(
        "Camera",
        move || Worker::over(CameraCom::over(Scripted::com(script, saw))),
        close,
    );
    AscomCameraWrapper::over("test-camera".to_string(), device)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ascom_wrapper::fake_com::{camera, refused, Call};
    use std::sync::{Arc, Mutex};

    /// A driver that is not installed fails where it is opened, with what
    /// COM said, as every other ASCOM device does.
    #[test]
    fn a_driver_that_cannot_be_created_is_refused_with_the_com_error() {
        let error = AscomCameraWrapper::new("Skotiq.NotInstalled.Camera".to_string())
            .expect_err("a wrapper over no COM object");
        assert!(
            error.contains("Skotiq.NotInstalled.Camera"),
            "the refusal does not name the driver: {error}"
        );
    }

    #[tokio::test]
    async fn disconnect_stops_the_exposure_first() {
        let seen: Arc<Mutex<Vec<String>>> = Default::default();
        let log = Arc::clone(&seen);
        let mut wrapper = scripted_camera_wrapper(camera(&[]), move |line| {
            log.lock().expect("lock seen").push(line)
        });
        wrapper.disconnect().await.expect("disconnect");
        assert_eq!(
            seen.lock().expect("lock seen").as_slice(),
            ["call StopExposure", "connection.disconnect"]
        );
    }

    /// A transient COM error during the download fails it, instead of a
    /// made-up frame.
    #[tokio::test]
    async fn a_failed_download_is_an_error() {
        let mut wrapper = build_recording_camera_wrapper(&["ImageArray"], |_| {});
        let error = wrapper.download_image().await.expect_err("no frame");
        assert!(error.to_string().contains("ImageArray"), "{error}");
    }

    /// An unreadable `MaxADU` fails the capability read.
    #[tokio::test]
    async fn the_capabilities_fail_without_max_adu() {
        let mut inner = camera(&[]);
        let wrapper = scripted_camera_wrapper(
            move |call: &Call<'_>| {
                if call.member == "MaxADU" {
                    return Err(refused(call, "COM error 0x80004005"));
                }
                inner(call)
            },
            |_| {},
        );
        match wrapper.get_capabilities().await {
            Err(DriverError::SdkError(msg)) => assert!(msg.contains("MaxADU"), "{msg}"),
            other => panic!("expected the MaxADU failure, got {other:?}"),
        }
    }
}
