use super::{at, sequencer_error, UnifiedDeviceOps};
use crate::device_manager::get_device_manager;
use async_trait::async_trait;
use skotiq_sequencer::{DeviceResult, FocuserOps, FocuserTravel};

#[async_trait]
impl FocuserOps for UnifiedDeviceOps {
    async fn focuser_move_to(&self, focuser_id: &str, position: i32) -> DeviceResult<()> {
        let focuser_id = &at(focuser_id);
        tracing::info!("Moving focuser {} to position {}", focuser_id, position);

        // `DeviceManager::focuser_move_abs` publishes the move's start and end.
        get_device_manager()
            .focuser_move_abs(focuser_id, position)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Focuser))
    }

    async fn focuser_get_position(&self, focuser_id: &str) -> DeviceResult<i32> {
        let focuser_id = &at(focuser_id);
        get_device_manager()
            .focuser_get_position(focuser_id)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Focuser))
    }

    async fn focuser_is_moving(&self, focuser_id: &str) -> DeviceResult<bool> {
        let focuser_id = &at(focuser_id);
        get_device_manager()
            .focuser_is_moving(focuser_id)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Focuser))
    }

    async fn focuser_get_temperature(&self, focuser_id: &str) -> DeviceResult<Option<f64>> {
        let focuser_id = &at(focuser_id);
        get_device_manager()
            .focuser_get_temp(focuser_id)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Focuser))
    }

    async fn focuser_halt(&self, focuser_id: &str) -> DeviceResult<()> {
        let focuser_id = &at(focuser_id);
        get_device_manager()
            .focuser_halt(focuser_id)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Focuser))
    }

    async fn focuser_travel(&self, focuser_id: &str) -> DeviceResult<Option<FocuserTravel>> {
        let focuser_id = &at(focuser_id);
        let (max_position, step_size_um) = get_device_manager()
            .focuser_get_details(focuser_id)
            .await
            .map_err(sequencer_error(skotiq_sequencer::DeviceKind::Focuser))?;
        // A driver reports 0.0 for a step size it does not know.
        Ok((max_position > 0).then(|| FocuserTravel {
            max_position,
            step_size_um: (step_size_um.is_finite() && step_size_um > 0.0).then_some(step_size_um),
        }))
    }
}
