//! An ASCOM rotator on the STA worker: one call per `IRotator` member.

use crate::ascom_wrapper::com::{Com, RotatorCom};
use crate::ascom_wrapper::sta_device::StaDevice;
use crate::device_manager::error::DeviceOpError;
use crate::timeout_ops::Timeouts;

pub struct AscomRotatorWrapper {
    device: StaDevice<RotatorCom>,
}

macro_rules! reads {
    ($($(#[$doc:meta])* $name:ident: $ty:ty = $member:ident;)*) => {$(
        $(#[$doc])*
        pub async fn $name(&self) -> Result<$ty, DeviceOpError> {
            self.device
                .run(stringify!($name), Timeouts::property_read(), |r| r.$member())
                .await
        }
    )*};
}

impl AscomRotatorWrapper {
    pub fn new(prog_id: String) -> Result<Self, String> {
        let (device, ()) = StaDevice::open(
            "Rotator",
            move || {
                Com::open(&prog_id)
                    .map(RotatorCom::over)
                    .map_err(|e| format!("Failed to create ASCOM rotator: {e}"))
            },
            |_| (),
            |_| {},
        )?;
        Ok(Self { device })
    }

    pub async fn connect(&self) -> Result<(), DeviceOpError> {
        self.device
            .run("connect", Timeouts::connection(), |r| r.connect())
            .await
    }

    pub async fn disconnect(&self) -> Result<(), DeviceOpError> {
        self.device
            .run("disconnect", Timeouts::connection(), |r| r.disconnect())
            .await
    }

    reads! {
        position: f64 = position;
        is_moving: bool = is_moving;
        /// The ASCOM `InterfaceVersion`; `Sync` and `MechanicalPosition`
        /// arrived in IRotatorV3.
        interface_version: i32 = interface_version;
        /// Degrees the mechanism is at, before any sync offset.
        mechanical_position: f64 = mechanical_position;
        can_reverse: bool = can_reverse;
        reverse: bool = reverse;
        /// Degrees per step.
        step_size: f64 = step_size;
    }

    pub async fn move_absolute(&self, position: f64) -> Result<(), DeviceOpError> {
        self.device
            .run("move_absolute", Timeouts::rotator_move(), move |r| {
                r.move_absolute(position)
            })
            .await
    }

    pub async fn halt(&self) -> Result<(), DeviceOpError> {
        self.device
            .run("halt", Timeouts::property_write(), |r| r.halt())
            .await
    }

    /// Syncs the reported sky angle to `position` without moving the
    /// hardware: only the driver's mechanical-to-sky offset changes, so the
    /// wait is a property write's.
    pub async fn sync(&self, position: f64) -> Result<(), DeviceOpError> {
        self.device
            .run("sync", Timeouts::property_write(), move |r| {
                r.sync(position)
            })
            .await
    }

    /// The IRotatorV3 `Reverse` flag.
    pub async fn set_reverse(&self, reverse: bool) -> Result<(), DeviceOpError> {
        self.device
            .run("set_reverse", Timeouts::property_write(), move |r| {
                r.set_reverse(reverse)
            })
            .await
    }

    /// Fails with NotConnected when the driver says it is not connected.
    pub async fn heartbeat(&self) -> Result<(), DeviceOpError> {
        let connected = self
            .device
            .run("connected", Timeouts::property_read(), |r| r.is_connected())
            .await?;
        if connected {
            Ok(())
        } else {
            Err(DeviceOpError::not_connected(
                None,
                "The ASCOM rotator reports Connected = false",
            ))
        }
    }
}
