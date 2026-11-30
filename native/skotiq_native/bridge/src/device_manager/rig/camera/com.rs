//! An ASCOM camera over COM as a [`CameraDriver`], for
//! [`super::driver::DriverCamera`].
//!
//! A clone is the same camera. The wrapper sits behind one lock shared by
//! every clone: a status read takes it for reading, a command, the exposure
//! start and the frame read for writing. A frame read runs to its end on its
//! own task, under the lock, so the stop command and the next exposure follow
//! it in order and wait at the lock, not in the worker's queue. What connect
//! read of the sensor is answered from its cache without the lock.

use crate::ascom_wrapper::camera::AscomCameraWrapper;
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::rig::Exclusive;
use async_trait::async_trait;
use skotiq_device::{
    CameraCapabilities, CameraDescription, CameraDriver, CameraReport, CameraStatus, DeviceDriver,
    DriverError, ExposureParams, ImageData, ReadoutMode, SensorInfo, SubFrame, Vendor,
};
use std::sync::{Arc, RwLock};

#[derive(Clone)]
pub(crate) struct ComCameraDriver(Arc<Shared>);

struct Shared {
    device_id: String,
    camera: Arc<Exclusive<AscomCameraWrapper>>,
    capabilities: Arc<RwLock<CameraCapabilities>>,
    sensor: Arc<RwLock<SensorInfo>>,
}

impl ComCameraDriver {
    pub(crate) fn new(device_id: &str, camera: AscomCameraWrapper) -> Self {
        let (capabilities, sensor) = camera.cached();
        Self(Arc::new(Shared {
            device_id: device_id.to_string(),
            camera: Arc::new(Exclusive::new(camera)),
            capabilities,
            sensor,
        }))
    }

    fn device_id(&self) -> &str {
        &self.0.device_id
    }

    fn camera(&self) -> &Exclusive<AscomCameraWrapper> {
        &self.0.camera
    }
}

impl std::fmt::Debug for ComCameraDriver {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("ComCameraDriver")
            .field(&self.0.device_id)
            .finish()
    }
}

#[async_trait]
impl DeviceDriver for ComCameraDriver {
    fn id(&self) -> &str {
        self.device_id()
    }

    fn name(&self) -> &str {
        self.device_id()
    }

    fn vendor(&self) -> Vendor {
        Vendor::Other("ASCOM".to_string())
    }

    /// A value of this type is a camera that was connected;
    /// [`CameraDriver::heartbeat`] asks the driver whether it still answers.
    fn is_connected(&self) -> bool {
        true
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        self.camera().write().await.connect().await
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        self.camera().write().await.disconnect().await
    }
}

#[async_trait]
impl CameraDriver for ComCameraDriver {
    fn capabilities(&self) -> CameraCapabilities {
        self.0
            .capabilities
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    fn get_sensor_info(&self) -> SensorInfo {
        self.0
            .sensor
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    /// A `Connected` read through the worker. A probe that fails is a
    /// camera that does not answer.
    async fn heartbeat(&self) -> Result<bool, DriverError> {
        match self.camera().read().await.heartbeat().await {
            Ok(answered) => {
                tracing::trace!("ASCOM camera {} heartbeat: {}", self.device_id(), answered);
                Ok(answered)
            }
            Err(e) => {
                tracing::debug!(
                    "ASCOM camera {} heartbeat failed: {:?}",
                    self.device_id(),
                    e
                );
                Ok(false)
            }
        }
    }

    async fn report(&self) -> Result<CameraReport, DriverError> {
        self.camera().read().await.report().await
    }

    async fn describe(&self) -> CameraDescription {
        self.camera().read().await.describe().await
    }

    async fn get_status(&self) -> Result<CameraStatus, DriverError> {
        self.camera().read().await.get_status().await
    }

    async fn start_exposure(&mut self, params: ExposureParams) -> Result<(), DriverError> {
        self.camera().write().await.start_exposure(params).await
    }

    async fn abort_exposure(&mut self) -> Result<(), DriverError> {
        self.camera().write().await.abort_exposure().await
    }

    async fn is_exposure_complete(&self) -> Result<bool, DriverError> {
        self.camera().read().await.is_exposure_complete().await
    }

    async fn download_image(&mut self) -> Result<ImageData, DriverError> {
        let camera = Arc::clone(&self.0.camera);
        let read = tokio::spawn(async move { camera.write().await.download_image().await });
        read.await.unwrap_or_else(|stopped| {
            Err(DeviceOpError::hardware(
                Some(self.device_id().to_string()),
                format!("The frame read stopped: {stopped}"),
            )
            .into())
        })
    }

    async fn set_cooler(
        &mut self,
        enabled: bool,
        target_temp: Option<f64>,
    ) -> Result<(), DriverError> {
        self.camera()
            .write()
            .await
            .set_cooler(enabled, target_temp)
            .await
    }

    async fn get_temperature(&self) -> Result<f64, DriverError> {
        self.camera().read().await.get_temperature().await
    }

    async fn get_cooler_power(&self) -> Result<f64, DriverError> {
        self.camera().read().await.get_cooler_power().await
    }

    async fn set_gain(&mut self, gain: i32) -> Result<(), DriverError> {
        self.camera().write().await.set_gain(gain).await
    }

    async fn get_gain(&self) -> Result<i32, DriverError> {
        self.camera().read().await.get_gain().await
    }

    async fn set_offset(&mut self, offset: i32) -> Result<(), DriverError> {
        self.camera().write().await.set_offset(offset).await
    }

    async fn get_offset(&self) -> Result<i32, DriverError> {
        self.camera().read().await.get_offset().await
    }

    async fn set_binning(&mut self, bin_x: i32, bin_y: i32) -> Result<(), DriverError> {
        self.camera().write().await.set_binning(bin_x, bin_y).await
    }

    async fn get_binning(&self) -> Result<(i32, i32), DriverError> {
        self.camera().read().await.get_binning().await
    }

    async fn set_subframe(&mut self, subframe: Option<SubFrame>) -> Result<(), DriverError> {
        self.camera().write().await.set_subframe(subframe).await
    }

    async fn get_readout_modes(&self) -> Result<Vec<ReadoutMode>, DriverError> {
        self.camera().read().await.get_readout_modes().await
    }

    async fn get_readout_mode(&self) -> Result<Option<String>, DriverError> {
        self.camera().read().await.get_readout_mode().await
    }

    async fn set_readout_mode(&mut self, mode: &ReadoutMode) -> Result<(), DriverError> {
        self.camera().write().await.set_readout_mode(mode).await
    }

    async fn get_gain_range(&self) -> Result<(i32, i32), DriverError> {
        self.camera().read().await.get_gain_range().await
    }

    async fn get_offset_range(&self) -> Result<(i32, i32), DriverError> {
        self.camera().read().await.get_offset_range().await
    }
}
