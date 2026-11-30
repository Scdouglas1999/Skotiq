use super::*;
use crate::device::DriverType;

#[tokio::test]
async fn test_switch_methods_require_registered_device() {
    let manager = build_device_manager();
    let device_id = "missing-switch";

    let err = manager.switch_get_max(device_id).await.unwrap_err();
    assert!(err.to_string().contains("Device not found"));

    let err = manager.switch_get_state(device_id, 0).await.unwrap_err();
    assert!(err.to_string().contains("Device not found"));

    let err = manager
        .switch_set_state(device_id, 0, true)
        .await
        .unwrap_err();
    assert!(err.to_string().contains("Device not found"));

    let err = manager.switch_get_name(device_id, 0).await.unwrap_err();
    assert!(err.to_string().contains("Device not found"));

    let err = manager.switch_get_value(device_id, 0).await.unwrap_err();
    assert!(err.to_string().contains("Device not found"));

    let err = manager
        .switch_set_value(device_id, 0, 1.0)
        .await
        .unwrap_err();
    assert!(err.to_string().contains("Device not found"));
}

#[tokio::test]
async fn test_switch_get_max_reports_missing_alpaca_device() {
    let manager = build_device_manager();
    let device_id = "alpaca:test-switch";
    let info = build_switch_info(device_id, DriverType::Alpaca);
    manager.register_device(info, false).await;

    let err = manager.switch_get_max(device_id).await.unwrap_err();
    assert!(err.to_string().contains("Alpaca switch"));
}

/// An `ISwitchV1` channel: on or off, with no value of its own.
struct OnOffSwitch;

#[async_trait::async_trait]
impl skotiq_device::AccessoryDriver for OnOffSwitch {
    async fn disconnect(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn heartbeat(&self) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
}

#[async_trait::async_trait]
impl skotiq_device::SwitchDriver for OnOffSwitch {
    async fn count(&self) -> Result<i32, skotiq_device::DriverError> {
        Ok(2)
    }
    async fn switch_name(&self, index: i32) -> Result<String, skotiq_device::DriverError> {
        Ok(format!("Port {index}"))
    }
    async fn switch_description(&self, _index: i32) -> Result<String, skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
    async fn can_write(&self, _index: i32) -> Result<bool, skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
    async fn state(&self, index: i32) -> Result<bool, skotiq_device::DriverError> {
        Ok(index == 1)
    }
    async fn set_state(&self, _index: i32, _on: bool) -> Result<(), skotiq_device::DriverError> {
        Ok(())
    }
    async fn value(&self, _index: i32) -> Result<f64, skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
    async fn set_value(&self, _index: i32, _value: f64) -> Result<(), skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
    async fn min_value(&self, _index: i32) -> Result<f64, skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
    async fn max_value(&self, _index: i32) -> Result<f64, skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
    async fn step(&self, _index: i32) -> Result<f64, skotiq_device::DriverError> {
        Err(skotiq_device::DriverError::NotSupported)
    }
}

#[tokio::test]
async fn an_on_off_switch_reads_its_state_as_its_value() {
    let manager = build_device_manager();
    let device_id = "alpaca:http://127.0.0.1:9:switch:0";
    manager
        .register_device(build_switch_info(device_id, DriverType::Alpaca), false)
        .await;
    manager.handles.insert(
        device_id,
        crate::device_manager::handle::DeviceHandle::Switch(Arc::new(OnOffSwitch)),
    );

    assert_eq!(manager.switch_get_value(device_id, 0).await.unwrap(), 0.0);
    assert_eq!(manager.switch_get_value(device_id, 1).await.unwrap(), 1.0);
}
