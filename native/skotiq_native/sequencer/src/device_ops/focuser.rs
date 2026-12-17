//! What a run asks of the focuser.

use super::DeviceResult;
use async_trait::async_trait;

#[async_trait]
pub trait FocuserOps: Send + Sync {
    async fn focuser_move_to(&self, focuser_id: &str, position: i32) -> DeviceResult<()>;

    async fn focuser_get_position(&self, focuser_id: &str) -> DeviceResult<i32>;

    async fn focuser_is_moving(&self, focuser_id: &str) -> DeviceResult<bool>;

    /// Get focuser temperature (if available)
    async fn focuser_get_temperature(&self, focuser_id: &str) -> DeviceResult<Option<f64>>;

    async fn focuser_halt(&self, focuser_id: &str) -> DeviceResult<()>;

    /// How far the focuser travels, when it says. `None` from a focuser,
    /// or a test rig, that does not.
    async fn focuser_travel(&self, _focuser_id: &str) -> DeviceResult<Option<FocuserTravel>> {
        Ok(None)
    }
}

/// A focuser's travel as its driver states it.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FocuserTravel {
    /// The highest position it moves to; positions start at 0.
    pub max_position: i32,
    /// Drawtube travel per step, in micrometers, when the driver knows it.
    /// A stated figure can be the motor's and not the drawtube's: a focuser
    /// motor's travel per step depends on the focuser it turns.
    pub step_size_um: Option<f64>,
}
