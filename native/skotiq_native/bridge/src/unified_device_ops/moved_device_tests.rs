//! A run's focuser or filter wheel that came back at another id (a ZWO EAF
//! or EFW that re-enumerated) is followed there like the camera: the run
//! keeps the id it started with, and its moves reach the device where it is.

use super::*;
use crate::device::{DeviceInfo, DeviceKind, DriverType};
use crate::device_manager::handle::DeviceHandle;
use crate::device_manager::identity::DeviceIdentity;
use crate::device_manager::rig::filter_wheel::DriverFilterWheel;
use crate::device_manager::rig::focuser::DriverFocuser;
use skotiq_device::DriverError;
use std::sync::atomic::{AtomicI32, Ordering};

/// A vendor focuser and wheel in one: it remembers where it was sent.
#[derive(Debug)]
struct Recorder {
    id: String,
    at: Arc<AtomicI32>,
}

#[async_trait::async_trait]
impl skotiq_device::DeviceDriver for Recorder {
    fn id(&self) -> &str {
        &self.id
    }
    fn name(&self) -> &str {
        "EAF"
    }
    fn vendor(&self) -> skotiq_device::Vendor {
        skotiq_device::Vendor::Zwo
    }
    fn is_connected(&self) -> bool {
        true
    }
    async fn connect(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn disconnect(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
}

#[async_trait::async_trait]
impl skotiq_device::FocuserDriver for Recorder {
    async fn move_to(&mut self, position: i32) -> Result<(), DriverError> {
        self.at.store(position, Ordering::SeqCst);
        Ok(())
    }
    async fn get_position(&self) -> Result<i32, DriverError> {
        Ok(self.at.load(Ordering::SeqCst))
    }
    async fn is_moving(&self) -> Result<bool, DriverError> {
        Ok(false)
    }
    async fn halt(&mut self) -> Result<(), DriverError> {
        Ok(())
    }
    async fn get_temperature(&self) -> Result<Option<f64>, DriverError> {
        Ok(None)
    }
    async fn get_max_position(&self) -> i32 {
        10_000
    }
    async fn get_step_size(&self) -> f64 {
        1.0
    }
}

#[async_trait::async_trait]
impl skotiq_device::FilterWheelDriver for Recorder {
    async fn move_to_position(&mut self, position: i32) -> Result<(), DriverError> {
        self.at.store(position, Ordering::SeqCst);
        Ok(())
    }
    async fn get_position(&self) -> Result<i32, DriverError> {
        Ok(self.at.load(Ordering::SeqCst))
    }
    async fn is_moving(&self) -> Result<bool, DriverError> {
        Ok(false)
    }
    async fn get_filter_count(&self) -> i32 {
        5
    }
    async fn get_filter_names(&self) -> Result<Vec<String>, DriverError> {
        Ok(Vec::new())
    }
    async fn set_filter_name(&mut self, _position: i32, _name: String) -> Result<(), DriverError> {
        Ok(())
    }
}

fn info(id: &str, device_type: DeviceKind) -> DeviceInfo {
    DeviceInfo {
        id: id.to_string(),
        name: "ZWO".to_string(),
        device_type,
        driver_type: DriverType::Native,
        description: String::new(),
        driver_version: String::new(),
        serial_number: None,
        unique_id: None,
        display_name: "ZWO".to_string(),
    }
}

/// `old` lost, the device connected at `new` as `handle`, and the move from
/// one to the other recorded, as `follow_moved_device` leaves them.
async fn moved(old: &str, new: &str, device_type: DeviceKind, handle: DeviceHandle) {
    let mgr = get_device_manager();
    mgr.register_device(info(old, device_type), false).await;
    mgr.register_connected_device(info(new, device_type)).await;
    mgr.handles.insert(new, handle);
    mgr.record_move(
        old,
        new,
        DeviceIdentity {
            model: Some("EAF".to_string()),
            serial_number: None,
            sensor: None,
        },
    );
}

async fn forget(ids: &[&str]) {
    for id in ids {
        get_device_manager().unregister_device(id).await;
    }
}

#[tokio::test]
async fn a_runs_focuser_that_came_back_at_another_id_moves_there() {
    let (old, new) = ("native:zwo_eaf:test_moved_1", "native:zwo_eaf:test_moved_0");
    let at = Arc::new(AtomicI32::new(0));
    let focuser = Recorder {
        id: new.to_string(),
        at: at.clone(),
    };
    moved(
        old,
        new,
        DeviceKind::Focuser,
        DeviceHandle::Focuser(Arc::new(DriverFocuser::vendor(new, Box::new(focuser)))),
    )
    .await;

    let ops = create_unified_device_ops();
    let moved_to = ops.focuser_move_to(old, 4200).await;
    let read = ops.focuser_get_position(old).await;
    forget(&[old, new]).await;

    assert!(moved_to.is_ok(), "{moved_to:?}");
    assert_eq!(at.load(Ordering::SeqCst), 4200);
    assert_eq!(read.ok(), Some(4200));
}

#[tokio::test]
async fn a_runs_filter_wheel_that_came_back_at_another_id_turns_there() {
    let (old, new) = ("native:zwo_efw:test_moved_1", "native:zwo_efw:test_moved_0");
    let at = Arc::new(AtomicI32::new(0));
    let wheel = Recorder {
        id: new.to_string(),
        at: at.clone(),
    };
    moved(
        old,
        new,
        DeviceKind::FilterWheel,
        DeviceHandle::FilterWheel(Arc::new(DriverFilterWheel::vendor(new, Box::new(wheel)))),
    )
    .await;

    let ops = create_unified_device_ops();
    let turned = ops.filterwheel_set_position(old, 3).await;
    let read = ops.filterwheel_get_position(old).await;
    forget(&[old, new]).await;

    assert!(turned.is_ok(), "{turned:?}");
    assert_eq!(at.load(Ordering::SeqCst), 3);
    assert_eq!(read.ok(), Some(3));
}
