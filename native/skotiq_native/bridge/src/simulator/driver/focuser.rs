//! The simulated focuser as a [`FocuserDriver`], for
//! [`crate::device_manager::rig::focuser::DriverFocuser`].
//!
//! The focuser is the simulator's one focuser state; a driver value holds
//! none. Every read goes through the focuser's gate
//! ([`gate::read_focuser_status`]), which consults the fault registry and
//! refuses while the simulated focuser is not connected.

use super::refuse;
use crate::device_manager::error::DeviceOpError;
use crate::simulator::focuser::{
    begin_sim_focuser_travel, get_sim_focuser, halt_sim_focuser_travel, sim_focuser_status_now,
};
use crate::simulator::{faults, gate};
use async_trait::async_trait;
use skotiq_device::{DeviceDriver, DriverError, FocuserAbilities, FocuserDriver, Vendor};

const NO_TRAVEL: &str = "the simulated focuser has no travel set";

#[derive(Debug)]
pub(crate) struct SimFocuserDriver {
    device_id: String,
    /// Whether the focuser was connected when this driver value was made.
    connected: bool,
}

impl SimFocuserDriver {
    pub(crate) fn new(device_id: &str) -> Self {
        let connected = get_sim_focuser()
            .try_read()
            .is_ok_and(|focuser| focuser.status.connected);
        Self {
            device_id: device_id.to_string(),
            connected,
        }
    }

    async fn move_to_reached(&self, position: i32) -> Result<(), DeviceOpError> {
        faults::check("focuser.move").await?;
        let mut f = get_sim_focuser().write().await;
        if !f.status.connected {
            return Err(sim_not_connected());
        }
        let mut now = f.status.clone();
        sim_focuser_status_now(&mut now);
        // Backlash: the mechanism lands short of the commanded position when
        // reversing direction. An autofocus routine that trusts the commanded
        // position instead of re-reading the reached one fits its V-curve
        // against positions the focuser was never at.
        let reached = match faults::backlash_steps("focuser.move") {
            Some(backlash) if backlash != 0 => {
                let reversing = position < now.position;
                if reversing {
                    position + backlash
                } else {
                    position - backlash
                }
            }
            _ => position,
        };
        // A stalled focuser accepts the move and stays put.
        if faults::is_stalled("focuser.move") {
            return Ok(());
        }
        if let Some(replay) = crate::simulator::replay::armed() {
            replay.note_focuser_move(now.position, reached);
        }
        begin_sim_focuser_travel(now.position, reached);
        f.status.position = reached;
        Ok(())
    }
}

fn sim_not_connected() -> DeviceOpError {
    DeviceOpError::not_connected(None, gate::not_connected_focuser())
}

#[async_trait]
impl DeviceDriver for SimFocuserDriver {
    fn id(&self) -> &str {
        &self.device_id
    }

    fn name(&self) -> &str {
        "Simulated Focuser"
    }

    fn vendor(&self) -> Vendor {
        Vendor::Other("Simulator".to_string())
    }

    fn is_connected(&self) -> bool {
        self.connected
    }

    async fn connect(&mut self) -> Result<(), DriverError> {
        get_sim_focuser().write().await.status.connected = true;
        Ok(())
    }

    async fn disconnect(&mut self) -> Result<(), DriverError> {
        get_sim_focuser().write().await.status.connected = false;
        Ok(())
    }
}

#[async_trait]
impl FocuserDriver for SimFocuserDriver {
    async fn heartbeat(&self) -> Result<bool, DriverError> {
        Ok(get_sim_focuser().read().await.status.connected)
    }

    async fn is_absolute(&self) -> Result<bool, DriverError> {
        Ok(gate::read_focuser_status()
            .await
            .map_err(refuse)?
            .is_absolute)
    }

    async fn move_to(&mut self, position: i32) -> Result<(), DriverError> {
        self.move_to_reached(position).await.map_err(refuse)
    }

    async fn move_relative(&mut self, steps: i32) -> Result<(), DriverError> {
        let mut f = get_sim_focuser().write().await;
        if !f.status.connected {
            return Err(refuse(sim_not_connected()));
        }
        let mut now = f.status.clone();
        sim_focuser_status_now(&mut now);
        let reached = now.position + steps;
        begin_sim_focuser_travel(now.position, reached);
        f.status.position = reached;
        Ok(())
    }

    async fn get_position(&self) -> Result<i32, DriverError> {
        Ok(gate::read_focuser_status().await.map_err(refuse)?.position)
    }

    async fn is_moving(&self) -> Result<bool, DriverError> {
        Ok(gate::read_focuser_status().await.map_err(refuse)?.moving)
    }

    async fn halt(&mut self) -> Result<(), DriverError> {
        let mut f = get_sim_focuser().write().await;
        if !f.status.connected {
            return Err(refuse(sim_not_connected()));
        }
        if let Some(stopped_at) = halt_sim_focuser_travel() {
            f.status.position = stopped_at;
        }
        f.status.moving = false;
        Ok(())
    }

    async fn get_temperature(&self) -> Result<Option<f64>, DriverError> {
        Ok(gate::read_focuser_status()
            .await
            .map_err(refuse)?
            .temperature)
    }

    /// The travel the simulated focuser was given; 0 when it has none, which
    /// [`FocuserDriver::travel`] and [`FocuserDriver::abilities`] refuse.
    async fn get_max_position(&self) -> i32 {
        get_sim_focuser()
            .read()
            .await
            .status
            .max_position
            .unwrap_or(0)
    }

    /// The step the simulated focuser was given; 0.0, a step the driver does
    /// not know, when it has none.
    async fn get_step_size(&self) -> f64 {
        get_sim_focuser()
            .read()
            .await
            .status
            .step_size
            .unwrap_or(0.0)
    }

    async fn travel(&self) -> Result<(i32, f64), DriverError> {
        let sim = gate::read_focuser_status().await.map_err(refuse)?;
        match (sim.max_position, sim.step_size) {
            (Some(max), Some(step)) => Ok((max, step)),
            _ => Err(refuse(DeviceOpError::Unsupported {
                detail: NO_TRAVEL.into(),
            })),
        }
    }

    /// Read whether or not the simulated focuser is connected.
    async fn abilities(&self) -> Result<FocuserAbilities, DriverError> {
        let sim = get_sim_focuser().read().await.status.clone();
        let max_position = sim.max_position.ok_or_else(|| {
            refuse(DeviceOpError::Unsupported {
                detail: NO_TRAVEL.into(),
            })
        })?;
        Ok(FocuserAbilities {
            max_position,
            max_increment: 50000,
            step_size: sim.step_size,
            absolute: sim.is_absolute,
            temp_comp_available: true,
            can_halt: true,
            can_reverse: true,
        })
    }
}
