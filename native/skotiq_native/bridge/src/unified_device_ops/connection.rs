use super::{at, UnifiedDeviceOps};
use crate::device_manager::get_device_manager;
use async_trait::async_trait;
use skotiq_sequencer::{ConnectionOps, DeviceError, DeviceKind, DeviceResult};

#[async_trait]
impl ConnectionOps for UnifiedDeviceOps {
    // Connection / recovery
    //
    // The run's device-loss recovery: each goes to the `DeviceManager`
    // primitive, at the id the device is at now ([`at`]).

    async fn device_answers(&self, device_id: &str) -> DeviceResult<bool> {
        let mgr = get_device_manager();
        Ok(mgr.answers_now(&at(device_id)).await)
    }

    async fn connect_device(&self, device_id: &str) -> DeviceResult<()> {
        let mgr = get_device_manager();
        mgr.connect_device_automatically(&at(device_id))
            .await
            .map_err(|e| DeviceError::Failed(e.to_string()))
    }

    async fn reopen_camera_after(
        &self,
        camera_id: &str,
        error: &DeviceError,
    ) -> DeviceResult<bool> {
        let mgr = get_device_manager();
        mgr.reopen_after(
            &at(camera_id),
            &crate::device_manager::failure::DeviceFailure::from(error),
        )
        .await
        .map_err(|message| DeviceError::NotConnected {
            device: DeviceKind::Camera,
            message,
        })
    }
}
