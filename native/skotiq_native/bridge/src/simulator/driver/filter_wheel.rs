//! The simulated filter wheel as a [`FilterWheelDriver`], for
//! [`crate::device_manager::rig::filter_wheel::DriverFilterWheel`].
//!
//! The wheel is the simulator's one wheel state; a driver value holds none.
//! Every read goes through the wheel's gate ([`gate::read_filterwheel_status`]),
//! which consults the fault registry and refuses while the simulated wheel is
//! not connected.

use super::refuse;
use crate::device_manager::error::DeviceOpError;
use crate::simulator::filter_wheel::get_sim_filterwheel;
use crate::simulator::{faults, gate};
use async_trait::async_trait;
use skotiq_device::{DeviceDriver, DriverError, FilterWheelDriver, Vendor};

#[derive(Debug)]
pub(crate) struct SimFilterWheelDriver {
    device_id: String,
    /// Whether the wheel was connected when this driver value was made.
    connected: bool,
}

impl SimFilterWheelDriver {
    pub(crate) fn new(device_id: &str) -> Self {
        let connected = get_sim_filterwheel()
            .try_read()
            .is_ok_and(|wheel| wheel.status.connected);
        Self {
            device_id: device_id.to_string(),
            connected,
        }
    }
}

fn sim_not_connected() -> DriverError {
    refuse(DeviceOpError::not_connected(
        None,
        gate::not_connected_filterwheel(),
    ))
}

#[async_trait]
impl DeviceDriver for SimFilterWheelDriver {
    fn id(&self) -> &str {
        &self.device_id
    }

    fn name(&self) -> &str {
        "Simulated Filter Wheel"
    }

    fn vendor(&self) -> Vendor {
        Vendor::Other("Simulator".to_string())
    }

    fn is_connected(&self) -> bool {
        self.connected
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        get_sim_filterwheel().write().await.status.connected = true;
        Ok(())
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        get_sim_filterwheel().write().await.status.connected = false;
        Ok(())
    }
}

#[async_trait]
impl FilterWheelDriver for SimFilterWheelDriver {
    async fn heartbeat(&self) -> Result<bool, DriverError> {
        Ok(get_sim_filterwheel().read().await.status.connected)
    }

    async fn move_to_position(&mut self, position: i32) -> Result<(), DriverError> {
        // Injected driver errors fire before the connected gate; see
        // `sim_faults` for the key grammar.
        faults::check("filterwheel.set_position")
            .await
            .map_err(refuse)?;
        let mut fw = get_sim_filterwheel().write().await;
        if !fw.status.connected {
            return Err(sim_not_connected());
        }
        // A stalled wheel accepts the move and never arrives: the command
        // returns `Ok` and `position` keeps reporting where the wheel is.
        // This is the failure that labels every later frame with the wrong
        // filter, invisible to a check that only looks at the return value.
        if faults::is_stalled("filterwheel.set_position") {
            return Ok(());
        }
        fw.status.position = position;
        Ok(())
    }

    async fn get_position(&self) -> Result<i32, DriverError> {
        Ok(gate::read_filterwheel_status()
            .await
            .map_err(refuse)?
            .position)
    }

    async fn is_moving(&self) -> Result<bool, DriverError> {
        Ok(gate::read_filterwheel_status()
            .await
            .map_err(refuse)?
            .moving)
    }

    async fn get_filter_count(&self) -> i32 {
        get_sim_filterwheel().read().await.status.filter_count
    }

    async fn get_filter_names(&self) -> Result<Vec<String>, DriverError> {
        Ok(gate::read_filterwheel_status()
            .await
            .map_err(refuse)?
            .filter_names)
    }

    async fn set_filter_name(&mut self, position: i32, name: String) -> Result<(), DriverError> {
        let mut fw = get_sim_filterwheel().write().await;
        if !fw.status.connected {
            return Err(sim_not_connected());
        }
        if let Some(slot) = usize::try_from(position)
            .ok()
            .and_then(|slot| fw.status.filter_names.get_mut(slot))
        {
            *slot = name;
        }
        Ok(())
    }

    /// Names past the wheel's slot count are dropped, as
    /// `api::devices::simulation::api_filterwheel_set_filter_names` does.
    async fn set_filter_names(&mut self, names: Vec<String>) -> Result<(), DriverError> {
        let mut fw = get_sim_filterwheel().write().await;
        if !fw.status.connected {
            return Err(sim_not_connected());
        }
        let count = fw.status.filter_names.len().min(names.len());
        for (slot, name) in names.into_iter().take(count).enumerate() {
            fw.status.filter_names[slot] = name;
        }
        Ok(())
    }

    async fn focus_offsets(&self) -> Option<Vec<i32>> {
        Some(vec![0, 10, 20, 30, 100, 120, 140])
    }
}
