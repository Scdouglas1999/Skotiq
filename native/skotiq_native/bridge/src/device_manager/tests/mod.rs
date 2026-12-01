//! Tests for [`crate::device_manager`].
//!
//! An out-of-line test module: `use super::*` still reaches the private items
//! of `device_manager`, so this is the same module it was when it lived at the
//! bottom of `mod.rs`.

use super::*;
#[cfg(windows)]
use crate::ascom_wrapper::mount::test_support::{build_test_mount_wrapper, TestMountResponses};
use crate::device::DriverType;
use crate::state::AppState;
use std::collections::HashMap;
use std::sync::Arc;
use tokio::sync::{Mutex, RwLock};

mod alpaca_mount;
#[cfg(windows)]
mod ascom_camera;
#[cfg(windows)]
mod ascom_mount;
#[cfg(windows)]
mod camera_trace;
mod capabilities;
mod device_reopen;
mod focuser_busy;
mod guards;
mod guide_camera_heartbeat;
mod heartbeat_config;
mod heartbeat_events;
mod identity;
mod indi_ids;
mod indi_listing;
mod indi_release;
mod keep_state;
mod listing_order;
mod mount_home;
mod mount_ops;
mod mount_set_park;
mod mount_trace;
mod move_holds;
mod move_rate_select;
mod native_accessories;
mod native_camera_probe;
mod native_mount_probe;
mod omnisim;
mod omnisim_camera;
mod omnisim_mount;
mod protocol_errors;
mod pulse_wait;
mod reconnect_state;
mod simulator;
mod switch_ops;

/// The one crate-wide lock over the simulator singletons. It lives next to
/// the singletons themselves so every test module that touches them takes
/// the SAME lock — two independent mutexes over one shared state exclude
/// nothing.
fn simulator_singleton_test_lock() -> &'static Mutex<()> {
    crate::simulator::sim_singleton_test_lock()
}

/// Releases a simulated device the way `disconnect_device` does: through its
/// handle, and nothing to do when it has none.
async fn release_simulator(manager: &DeviceManager, info: &DeviceInfo) -> Result<(), String> {
    match manager.handles.remove(&info.id) {
        Some(handle) => handle.disconnect().await.map_err(|e| e.to_string()),
        None => Ok(()),
    }
}

fn build_switch_info(id: &str, driver_type: DriverType) -> DeviceInfo {
    DeviceInfo {
        id: id.to_string(),
        name: "Test Switch".to_string(),
        device_type: DeviceKind::Switch,
        driver_type,
        description: "Test switch device".to_string(),
        driver_version: "1.0".to_string(),
        serial_number: None,
        unique_id: None,
        display_name: "Test Switch".to_string(),
    }
}

fn build_mount_info(id: &str, driver_type: DriverType) -> DeviceInfo {
    DeviceInfo {
        id: id.to_string(),
        name: "Test Mount".to_string(),
        device_type: DeviceKind::Mount,
        driver_type,
        description: "Test mount device".to_string(),
        driver_version: "1.0".to_string(),
        serial_number: None,
        unique_id: None,
        display_name: "Test Mount".to_string(),
    }
}

fn build_device_manager() -> Arc<DeviceManager> {
    crate::data_root::set_for_tests();
    DeviceManager::without_reconnection(AppState::new())
}

// Device identity: a positional id must not silently re-bind

/// A connected vendor-SDK device whose reported identity the test controls.
///
/// Stands in for the real thing behind `native:zwo:{n}`: on the reference
/// rig that id is an ASI enumeration index, so replugging swapped
/// `native:zwo:1` from the ASI1600MM-Cool to the ASI178MM while the id, the
/// displayed name and the cached capabilities all stayed put.
#[derive(Debug)]
struct FakeIdentityDevice {
    id: String,
    model: String,
    serial: Option<String>,
}

#[async_trait::async_trait]
impl skotiq_device::DeviceDriver for FakeIdentityDevice {
    fn id(&self) -> &str {
        &self.id
    }
    fn name(&self) -> &str {
        &self.model
    }
    fn vendor(&self) -> skotiq_device::Vendor {
        skotiq_device::Vendor::Zwo
    }
    fn serial_number(&self) -> Option<String> {
        self.serial.clone()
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
impl skotiq_device::FilterWheelDriver for FakeIdentityDevice {
    async fn move_to_position(&mut self, _position: i32) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn get_position(&self) -> Result<i32, skotiq_device::DriverError> {
        Ok(0)
    }
    async fn is_moving(&self) -> Result<bool, skotiq_device::DriverError> {
        Ok(false)
    }
    async fn get_filter_count(&self) -> i32 {
        5
    }
    async fn get_filter_names(&self) -> Result<Vec<String>, skotiq_device::DriverError> {
        Ok(Vec::new())
    }
    async fn set_filter_name(
        &mut self,
        _position: i32,
        _name: String,
    ) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
}

fn build_identity_camera_info() -> DeviceInfo {
    DeviceInfo {
        id: "sim_camera_1".to_string(),
        // The placeholder `device_info_from_id` derives from the id string:
        // it knows the vendor token and the index, and nothing else.
        name: "ZWO 1".to_string(),
        device_type: DeviceKind::Camera,
        driver_type: DriverType::Simulator,
        description: "Native zwo driver".to_string(),
        driver_version: "Native".to_string(),
        serial_number: None,
        unique_id: None,
        display_name: "ZWO 1".to_string(),
    }
}

/// Holds a vendor device at `id` that names itself `model` (and `serial`),
/// as a connect would.
fn hold_fake_device(manager: &DeviceManager, id: &str, model: &str, serial: Option<&str>) {
    use crate::device_manager::handle::DeviceHandle;
    use crate::device_manager::rig::filter_wheel::DriverFilterWheel;
    manager.handles.insert(
        id,
        DeviceHandle::FilterWheel(Arc::new(DriverFilterWheel::vendor(
            id,
            Box::new(FakeIdentityDevice {
                id: id.to_string(),
                model: model.to_string(),
                serial: serial.map(|s| s.to_string()),
            }),
        ))),
    );
}

// Connecting a simulator and disconnecting its handle must flip the matching
// simulator singleton's `connected` flag, and the heartbeat path for
// `DriverType::Simulator` must read that flag rather than report healthy
// unconditionally — otherwise a "connected" simulator has no driver state
// behind it.
//
// Tests use distinct device_type prefixes to avoid cross-test interference
// through the process-wide simulator singletons.
fn build_sim_info(id: &str, device_type: DeviceKind) -> DeviceInfo {
    DeviceInfo {
        id: id.to_string(),
        name: format!("Simulated {}", device_type.as_str()),
        device_type,
        driver_type: DriverType::Simulator,
        description: "Simulator under test".to_string(),
        driver_version: "1.0".to_string(),
        serial_number: None,
        unique_id: None,
        display_name: format!("Simulated {}", device_type.as_str()),
    }
}
