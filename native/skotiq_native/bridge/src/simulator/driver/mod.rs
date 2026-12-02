//! The simulated devices behind their handles.

mod accessories;
pub(crate) mod camera;
pub(crate) mod filter_wheel;
pub(crate) mod focuser;
pub(crate) mod mount;
#[cfg(test)]
mod trace_tests;

use crate::device::{DeviceInfo, DeviceKind};
use crate::device_manager::error::DeviceOpError;
use crate::device_manager::handle::DeviceHandle;
use crate::device_manager::rig::camera::driver::DriverCamera;
use crate::device_manager::rig::filter_wheel::DriverFilterWheel;
use crate::device_manager::rig::focuser::DriverFocuser;
use crate::device_manager::rig::mount::driver::DriverMount;
use crate::simulator::camera::get_sim_camera_for;
use crate::simulator::cover_calibrator::get_sim_cover_calibrator;
use crate::simulator::driver::accessories::{
    SimCoverCalibrator, SimDome, SimRotator, SimSafetyMonitor, SimSwitch, SimWeather,
};
use crate::simulator::environment::{get_sim_dome, get_sim_safety_monitor, get_sim_weather};
use crate::simulator::filter_wheel::get_sim_filterwheel;
use crate::simulator::focuser::get_sim_focuser;
use crate::simulator::mount::get_sim_mount;
use crate::simulator::rotator::get_sim_rotator;
use crate::simulator::switch::get_sim_switch;
use skotiq_device::DriverError;
use std::sync::Arc;

/// A simulator's refusal, carried through a driver trait in the words the
/// application shows.
fn refuse(error: impl Into<DeviceOpError>) -> DriverError {
    DriverError::from(error.into())
}

/// The handle for a simulated device, `None` for the device types that have
/// no simulator. The handle of a simulator that is not connected refuses
/// every operation in the simulator's own words.
pub(crate) fn handle(info: &DeviceInfo) -> Option<DeviceHandle> {
    let device_id = info.id.clone();
    Some(match info.device_type {
        DeviceKind::Camera => DeviceHandle::Camera(Arc::new(DriverCamera::simulator(&device_id))),
        DeviceKind::Mount => DeviceHandle::Mount(Arc::new(DriverMount::simulator(&device_id))),
        DeviceKind::Focuser => {
            DeviceHandle::Focuser(Arc::new(DriverFocuser::simulator(&device_id)))
        }
        DeviceKind::FilterWheel => {
            DeviceHandle::FilterWheel(Arc::new(DriverFilterWheel::simulator(&device_id)))
        }
        DeviceKind::Dome => DeviceHandle::Dome(Arc::new(SimDome { device_id })),
        DeviceKind::Rotator => DeviceHandle::Rotator(Arc::new(SimRotator {})),
        DeviceKind::Switch => DeviceHandle::Switch(Arc::new(SimSwitch)),
        DeviceKind::Weather => DeviceHandle::Weather(Arc::new(SimWeather { device_id })),
        DeviceKind::SafetyMonitor => {
            DeviceHandle::SafetyMonitor(Arc::new(SimSafetyMonitor { device_id }))
        }
        DeviceKind::CoverCalibrator => DeviceHandle::CoverCalibrator(Arc::new(SimCoverCalibrator)),
        _ => return None,
    })
}

/// Opens the simulated device and returns its handle; `None` for a device
/// type with no simulator. Each handle's `disconnect` closes it again.
pub(crate) async fn connect(info: &DeviceInfo) -> Option<DeviceHandle> {
    let handle = handle(info)?;
    match info.device_type {
        DeviceKind::Camera => get_sim_camera_for(&info.id).write().await.status.connected = true,
        DeviceKind::Mount => get_sim_mount().write().await.status.connected = true,
        DeviceKind::Focuser => get_sim_focuser().write().await.status.connected = true,
        DeviceKind::FilterWheel => get_sim_filterwheel().write().await.status.connected = true,
        DeviceKind::Rotator => get_sim_rotator().write().await.status.connected = true,
        DeviceKind::Dome => get_sim_dome().write().await.status.connected = true,
        DeviceKind::Weather => get_sim_weather().write().await.connected = true,
        DeviceKind::SafetyMonitor => get_sim_safety_monitor().write().await.status.connected = true,
        DeviceKind::Switch => get_sim_switch().write().await.connected = true,
        DeviceKind::CoverCalibrator => get_sim_cover_calibrator().write().await.connected = true,
        DeviceKind::Guider => {}
    }
    Some(handle)
}
