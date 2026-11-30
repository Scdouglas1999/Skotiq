//! One handle per connected device, behind its device type's driver trait.
//!
//! A protocol's connect path builds the driver value and stores it here; an
//! operation looks the handle up, calls the trait method and converts the
//! error. Which protocol answers is decided once, at connect.

use crate::device_capabilities::types::DeviceCapabilities;
use crate::device_manager::accessory::{Dome, Rotator, Weather};
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::failure::DeviceFailure;
use crate::device_manager::identity::DeviceIdentity;
use crate::device_manager::rig::camera::Camera;
use crate::device_manager::rig::filter_wheel::FilterWheel;
use crate::device_manager::rig::focuser::Focuser;
use crate::device_manager::rig::mount::Mount;
use crate::device_manager::rig::RigDriver;
use crate::device_manager::{accessory, DeviceManager};
use crate::error::SkotiqError;
use crate::guider::Guider;
use skotiq_device::{
    AccessoryDriver, CoverCalibratorDriver, DriverError, SafetyMonitorDriver, SwitchDriver,
};
use std::collections::HashMap;
use std::sync::{Arc, RwLock};

#[derive(Clone)]
pub(crate) enum DeviceHandle {
    Dome(Arc<dyn Dome>),
    Rotator(Arc<dyn Rotator>),
    Switch(Arc<dyn SwitchDriver>),
    Weather(Arc<dyn Weather>),
    SafetyMonitor(Arc<dyn SafetyMonitorDriver>),
    CoverCalibrator(Arc<dyn CoverCalibratorDriver>),
    FilterWheel(Arc<dyn FilterWheel>),
    Focuser(Arc<dyn Focuser>),
    Camera(Arc<dyn Camera>),
    Mount(Arc<dyn Mount>),
    Guider(Guider),
}

/// What a handle is closed and probed through.
enum Link {
    Accessory(Arc<dyn AccessoryDriver>),
    Rig(Arc<dyn RigDriver>),
    Guider(Guider),
}

impl DeviceHandle {
    fn link(&self) -> Link {
        match self {
            DeviceHandle::Dome(d) => Link::Accessory(d.clone()),
            DeviceHandle::Rotator(d) => Link::Accessory(d.clone()),
            DeviceHandle::Switch(d) => Link::Accessory(d.clone()),
            DeviceHandle::Weather(d) => Link::Accessory(d.clone()),
            DeviceHandle::SafetyMonitor(d) => Link::Accessory(d.clone()),
            DeviceHandle::CoverCalibrator(d) => Link::Accessory(d.clone()),
            DeviceHandle::FilterWheel(d) => Link::Rig(d.clone()),
            DeviceHandle::Focuser(d) => Link::Rig(d.clone()),
            DeviceHandle::Camera(d) => Link::Rig(d.clone()),
            DeviceHandle::Mount(d) => Link::Rig(d.clone()),
            DeviceHandle::Guider(guider) => Link::Guider(*guider),
        }
    }

    pub(crate) async fn disconnect(&self) -> Result<(), DriverError> {
        match self.link() {
            Link::Accessory(driver) => driver.disconnect().await,
            Link::Rig(driver) => driver.disconnect().await,
            Link::Guider(guider) => guider.disconnect().await.map_err(DriverError::fault),
        }
    }

    /// One liveness probe; see [`RigDriver::heartbeat`] for the three answers.
    pub(crate) async fn heartbeat(&self, device_id: &str) -> Result<bool, DeviceFailure> {
        match self.link() {
            Link::Accessory(driver) => match driver.heartbeat().await {
                Ok(()) => {
                    tracing::trace!("{} heartbeat: healthy", device_id);
                    Ok(true)
                }
                Err(e) if e.is_closed() => {
                    tracing::debug!("{} heartbeat: not connected", device_id);
                    Ok(false)
                }
                Err(e) => Err(DeviceFailure::of_driver(e.to_string(), &e)),
            },
            Link::Rig(driver) => driver.heartbeat().await,
            Link::Guider(guider) => Ok(guider.is_connected().await),
        }
    }

    /// What the connected device says it is, where its driver can say.
    pub(crate) async fn identity(&self) -> Option<DeviceIdentity> {
        match self.link() {
            Link::Accessory(_) | Link::Guider(_) => None,
            Link::Rig(driver) => driver.identity().await,
        }
    }

    /// What the device supports, as its driver reports it. A safety monitor
    /// supports nothing beyond its one reading.
    pub(crate) async fn capabilities(
        &self,
        device_id: &str,
    ) -> Result<DeviceCapabilities, SkotiqError> {
        Ok(match self {
            DeviceHandle::Dome(d) => DeviceCapabilities::Dome(d.capabilities(device_id).await?),
            DeviceHandle::Rotator(d) => {
                DeviceCapabilities::Rotator(d.capabilities(device_id).await?)
            }
            DeviceHandle::Switch(d) => DeviceCapabilities::Switch(
                accessory::switch_capabilities(d.as_ref())
                    .await
                    .map_err(|e| device_error(device_id, e))?,
            ),
            DeviceHandle::Weather(d) => {
                DeviceCapabilities::Weather(d.capabilities(device_id).await?)
            }
            DeviceHandle::SafetyMonitor(_) => {
                return Err(SkotiqError::not_supported(
                    device_id,
                    "A safety monitor has no capabilities to report; read its status",
                ))
            }
            DeviceHandle::CoverCalibrator(d) => DeviceCapabilities::CoverCalibrator(
                accessory::cover_calibrator_capabilities(d.as_ref())
                    .await
                    .map_err(|e| device_error(device_id, e))?,
            ),
            DeviceHandle::FilterWheel(d) => {
                DeviceCapabilities::FilterWheel(d.capabilities(device_id).await?)
            }
            DeviceHandle::Focuser(d) => {
                DeviceCapabilities::Focuser(d.capabilities(device_id).await?)
            }
            DeviceHandle::Camera(d) => {
                let description = d.describe(device_id).await?;
                let status = d.status().await.ok();
                DeviceCapabilities::Camera(crate::device_capabilities::driver::camera_capabilities(
                    description,
                    status.as_ref(),
                ))
            }
            DeviceHandle::Mount(d) => d.capabilities(device_id).await?,
            DeviceHandle::Guider(_) => {
                return Err(DeviceOpError::unsupported(format!(
                    "Guider {device_id} reports no capabilities"
                ))
                .into())
            }
        })
    }

    /// What a failed release of this device is named, for `info`.
    pub(crate) fn label(&self, info: &crate::device::DeviceInfo) -> String {
        match self {
            DeviceHandle::Guider(guider) => guider.label().to_string(),
            _ => format!("{} {}", info.driver_type.label(), info.device_type.noun()),
        }
    }
}

/// The connected devices' handles by device id. Held only for a lookup or an
/// insert, never across an `.await`.
#[derive(Default)]
pub(crate) struct Handles(RwLock<HashMap<String, DeviceHandle>>);

impl Handles {
    pub(crate) fn get(&self, device_id: &str) -> Option<DeviceHandle> {
        self.0
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(device_id)
            .cloned()
    }

    /// Stores `handle` for `device_id`, returning the one it replaces.
    pub(crate) fn insert(&self, device_id: &str, handle: DeviceHandle) -> Option<DeviceHandle> {
        self.0
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(device_id.to_string(), handle)
    }

    pub(crate) fn remove(&self, device_id: &str) -> Option<DeviceHandle> {
        self.0
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(device_id)
    }
}

/// A driver failure on `device_id`. A not-connected answer names the device,
/// so the FFI edge reports which device it is.
pub(crate) fn device_error(device_id: &str, error: DriverError) -> DeviceOpError {
    match error {
        error if error.is_closed() => {
            DeviceOpError::not_connected(Some(device_id.to_string()), error.to_string())
        }
        other => DeviceOpError::from(other),
    }
}

impl DeviceManager {
    /// The handle of a registered, connected device, taken out by `pick`.
    async fn connected<T>(
        &self,
        device_id: &str,
        pick: impl FnOnce(DeviceHandle) -> Option<T>,
    ) -> Result<T, DeviceOpError> {
        let info = self
            .devices
            .read()
            .await
            .get(device_id)
            .map(|d| d.info.clone())
            .ok_or_else(|| DeviceOpError::device_not_found(device_id))?;
        self.handles.get(device_id).and_then(pick).ok_or_else(|| {
            DeviceOpError::not_connected(
                Some(device_id.to_string()),
                format!(
                    "{} {} not connected",
                    info.driver_type.label(),
                    info.device_type.noun()
                ),
            )
        })
    }

    pub(crate) async fn focuser(&self, device_id: &str) -> Result<Arc<dyn Focuser>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Focuser(d) => Some(d),
            _ => None,
        })
        .await
    }

    /// An id nobody registered answers not connected, as every camera
    /// operation did.
    pub(crate) async fn camera(&self, device_id: &str) -> Result<Arc<dyn Camera>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Camera(d) => Some(d),
            _ => None,
        })
        .await
        .map_err(|error| match error {
            DeviceOpError::DeviceNotFound(_) => DeviceOpError::not_connected(
                Some(device_id.to_string()),
                format!("Camera {} not found", device_id),
            ),
            other => other,
        })
    }

    pub(crate) async fn mount(&self, device_id: &str) -> Result<Arc<dyn Mount>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Mount(d) => Some(d),
            _ => None,
        })
        .await
    }

    pub(crate) async fn filter_wheel(
        &self,
        device_id: &str,
    ) -> Result<Arc<dyn FilterWheel>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::FilterWheel(d) => Some(d),
            _ => None,
        })
        .await
    }

    /// The handle of a registered, connected device that reports
    /// capabilities: every type but the guider.
    pub(crate) async fn handle(&self, device_id: &str) -> Result<DeviceHandle, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Guider(_) => None,
            other => Some(other),
        })
        .await
    }

    /// Records a guider whose session its own code opened (PHD2's socket)
    /// as connected, with its handle.
    pub(crate) async fn register_connected_guider(
        &self,
        info: crate::device::DeviceInfo,
        guider: Guider,
    ) {
        let device_id = info.id.clone();
        self.register_connected_device(info).await;
        self.handles
            .insert(&device_id, DeviceHandle::Guider(guider));
    }

    pub(crate) async fn dome(&self, device_id: &str) -> Result<Arc<dyn Dome>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Dome(d) => Some(d),
            _ => None,
        })
        .await
    }

    pub(crate) async fn rotator(&self, device_id: &str) -> Result<Arc<dyn Rotator>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Rotator(d) => Some(d),
            _ => None,
        })
        .await
    }

    pub(crate) async fn switch(
        &self,
        device_id: &str,
    ) -> Result<Arc<dyn SwitchDriver>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Switch(d) => Some(d),
            _ => None,
        })
        .await
    }

    pub(crate) async fn weather(&self, device_id: &str) -> Result<Arc<dyn Weather>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::Weather(d) => Some(d),
            _ => None,
        })
        .await
    }

    pub(crate) async fn safety_monitor(
        &self,
        device_id: &str,
    ) -> Result<Arc<dyn SafetyMonitorDriver>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::SafetyMonitor(d) => Some(d),
            _ => None,
        })
        .await
    }

    pub(crate) async fn cover_calibrator(
        &self,
        device_id: &str,
    ) -> Result<Arc<dyn CoverCalibratorDriver>, DeviceOpError> {
        self.connected(device_id, |h| match h {
            DeviceHandle::CoverCalibrator(d) => Some(d),
            _ => None,
        })
        .await
    }
}

/// Stand-ins for a connect, for tests that bring their own driver.
#[cfg(test)]
impl DeviceManager {
    pub(crate) fn hold_vendor_camera(
        &self,
        device_id: &str,
        camera: Box<dyn skotiq_device::CameraDriver + Send + Sync>,
    ) {
        use crate::device_manager::rig::camera::driver::DriverCamera;
        self.handles.insert(
            device_id,
            DeviceHandle::Camera(Arc::new(DriverCamera::vendor(device_id, camera))),
        );
    }

    pub(crate) fn hold_vendor_mount(
        &self,
        device_id: &str,
        mount: Box<dyn skotiq_device::MountDriver + Send + Sync>,
    ) {
        use crate::device_manager::rig::mount::driver::DriverMount;
        self.handles.insert(
            device_id,
            DeviceHandle::Mount(Arc::new(DriverMount::vendor(device_id, mount))),
        );
    }

    pub(crate) fn hold_alpaca_mount(&self, device_id: &str, mount: skotiq_alpaca::AlpacaTelescope) {
        use crate::device_manager::rig::mount::driver::DriverMount;
        self.handles.insert(
            device_id,
            DeviceHandle::Mount(Arc::new(DriverMount::alpaca(
                device_id,
                skotiq_alpaca::AlpacaMount::new(mount),
            ))),
        );
    }

    #[cfg(windows)]
    pub(crate) fn hold_ascom_mount(
        &self,
        device_id: &str,
        mount: crate::ascom_wrapper::mount::AscomMountWrapper,
    ) {
        use crate::device_manager::rig::mount::driver::DriverMount;
        self.handles.insert(
            device_id,
            DeviceHandle::Mount(Arc::new(DriverMount::ascom(device_id, mount))),
        );
    }
}
