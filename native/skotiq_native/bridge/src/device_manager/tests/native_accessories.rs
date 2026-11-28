//! Native flat panels and switches are held behind their accessory traits:
//! connected through `NativeAccessory`, heartbeated through their own
//! probe, and on a reconnect the old instance is only closed.

use super::*;
use skotiq_device::ascom::{CalibratorStatus, CoverStatus};
use skotiq_device::{
    AccessoryDriver, CoverCalibratorDriver, CoverCalibratorState, DriverError, SwitchDriver,
};
use skotiq_native::catalog::{NativeAccessory, NativeHandle};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// Records every call; anything but connect, disconnect and heartbeat
/// would be a command to the device.
#[derive(Default)]
struct Recorder {
    calls: Mutex<Vec<&'static str>>,
    unplugged: AtomicBool,
}

impl Recorder {
    fn call(&self, what: &'static str) {
        self.calls.lock().unwrap().push(what);
    }
}

struct Panel(Arc<Recorder>);

#[async_trait::async_trait]
impl NativeAccessory for Panel {
    async fn connect(&self) -> Result<(), DriverError> {
        self.0.call("connect");
        Ok(())
    }
}

#[async_trait::async_trait]
impl AccessoryDriver for Panel {
    async fn disconnect(&self) -> Result<(), DriverError> {
        self.0.call("disconnect");
        Ok(())
    }
    async fn heartbeat(&self) -> Result<(), DriverError> {
        if self.0.unplugged.load(Ordering::SeqCst) {
            Err(DriverError::Timeout("no answer".into()))
        } else {
            Ok(())
        }
    }
}

#[async_trait::async_trait]
impl CoverCalibratorDriver for Panel {
    async fn open_cover(&self) -> Result<(), DriverError> {
        self.0.call("open_cover");
        Ok(())
    }
    async fn close_cover(&self) -> Result<(), DriverError> {
        self.0.call("close_cover");
        Ok(())
    }
    async fn halt_cover(&self) -> Result<(), DriverError> {
        self.0.call("halt_cover");
        Ok(())
    }
    async fn cover_status(&self) -> Result<CoverStatus, DriverError> {
        Ok(CoverStatus::Closed)
    }
    async fn calibrator_on(&self, _brightness: i32) -> Result<(), DriverError> {
        self.0.call("calibrator_on");
        Ok(())
    }
    async fn calibrator_off(&self) -> Result<(), DriverError> {
        self.0.call("calibrator_off");
        Ok(())
    }
    async fn calibrator_status(&self) -> Result<CalibratorStatus, DriverError> {
        Ok(CalibratorStatus::Off)
    }
    async fn brightness(&self) -> Result<i32, DriverError> {
        Ok(0)
    }
    async fn max_brightness(&self) -> Result<i32, DriverError> {
        Ok(255)
    }
    async fn status(&self) -> Result<CoverCalibratorState, DriverError> {
        Ok(CoverCalibratorState {
            cover: CoverStatus::Closed,
            calibrator: CalibratorStatus::Off,
            brightness: 0,
            max_brightness: 255,
        })
    }
}

struct Hub(Arc<Recorder>);

#[async_trait::async_trait]
impl NativeAccessory for Hub {
    async fn connect(&self) -> Result<(), DriverError> {
        self.0.call("connect");
        Ok(())
    }
}

#[async_trait::async_trait]
impl AccessoryDriver for Hub {
    async fn disconnect(&self) -> Result<(), DriverError> {
        self.0.call("disconnect");
        Ok(())
    }
    async fn heartbeat(&self) -> Result<(), DriverError> {
        Ok(())
    }
}

#[async_trait::async_trait]
impl SwitchDriver for Hub {
    async fn count(&self) -> Result<i32, DriverError> {
        Ok(1)
    }
    async fn switch_name(&self, _: i32) -> Result<String, DriverError> {
        Ok("DC 2".into())
    }
    async fn switch_description(&self, _: i32) -> Result<String, DriverError> {
        Ok(String::new())
    }
    async fn can_write(&self, _: i32) -> Result<bool, DriverError> {
        Ok(true)
    }
    async fn state(&self, _: i32) -> Result<bool, DriverError> {
        Ok(true)
    }
    async fn set_state(&self, _: i32, _: bool) -> Result<(), DriverError> {
        self.0.call("set_state");
        Ok(())
    }
    async fn value(&self, _: i32) -> Result<f64, DriverError> {
        Ok(1.0)
    }
    async fn set_value(&self, _: i32, _: f64) -> Result<(), DriverError> {
        self.0.call("set_value");
        Ok(())
    }
    async fn min_value(&self, _: i32) -> Result<f64, DriverError> {
        Ok(0.0)
    }
    async fn max_value(&self, _: i32) -> Result<f64, DriverError> {
        Ok(1.0)
    }
    async fn step(&self, _: i32) -> Result<f64, DriverError> {
        Ok(1.0)
    }
}

fn info(id: &str, device_type: DeviceType) -> DeviceInfo {
    DeviceInfo {
        id: id.to_string(),
        name: id.to_string(),
        device_type,
        driver_type: DriverType::Native,
        description: String::new(),
        driver_version: String::new(),
        serial_number: None,
        unique_id: None,
        display_name: id.to_string(),
    }
}

#[tokio::test]
async fn a_native_panel_reconnects_without_a_command_and_fails_its_heartbeat_unplugged() {
    let manager = build_device_manager();
    let info = info(
        "native:gemini_panel:_dev_ttyUSB0:9600",
        DeviceType::CoverCalibrator,
    );
    manager.register_connected_device(info.clone()).await;
    let recorder = Arc::new(Recorder::default());
    for _ in 0..2 {
        manager
            .hold_native(
                &info,
                NativeHandle::CoverCalibrator(Arc::new(Panel(recorder.clone()))),
            )
            .await
            .expect("connect");
    }
    assert_eq!(
        *recorder.calls.lock().unwrap(),
        ["connect", "disconnect", "connect"]
    );
    let probe =
        || manager.perform_health_check_once(&info.id, &info.device_type, &info.driver_type);
    assert_eq!(probe().await, Ok(true));
    recorder.unplugged.store(true, Ordering::SeqCst);
    assert!(!matches!(probe().await, Ok(true)));
    let _ = manager.disconnect_device(&info.id).await;
}

#[tokio::test]
async fn a_native_switch_is_held_as_a_switch_and_reconnects_without_a_command() {
    let manager = build_device_manager();
    let info = info("native:gemini_hub:_dev_ttyUSB1:19200", DeviceType::Switch);
    manager.register_connected_device(info.clone()).await;
    let recorder = Arc::new(Recorder::default());
    for _ in 0..2 {
        manager
            .hold_native(&info, NativeHandle::Switch(Arc::new(Hub(recorder.clone()))))
            .await
            .expect("connect");
    }
    assert_eq!(
        *recorder.calls.lock().unwrap(),
        ["connect", "disconnect", "connect"]
    );
    assert_eq!(
        manager
            .perform_health_check_once(&info.id, &info.device_type, &info.driver_type)
            .await,
        Ok(true)
    );
    let _ = manager.disconnect_device(&info.id).await;
}
