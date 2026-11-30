//! An ASCOM focuser on the STA worker: one call per `IFocuser` member. What
//! the members mean is decided in `device_manager::rig::ascom`.

use crate::ascom_wrapper::com::{Com, FocuserCom};
use crate::ascom_wrapper::sta_device::StaDevice;
use crate::device_manager::error::DeviceOpError;
use crate::timeout_ops::Timeouts;

pub struct AscomFocuserWrapper {
    device: StaDevice<FocuserCom>,
}

impl std::fmt::Debug for AscomFocuserWrapper {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AscomFocuserWrapper").finish()
    }
}

macro_rules! reads {
    ($($name:ident: $ty:ty = $member:ident;)*) => {$(
        pub async fn $name(&self) -> Result<$ty, DeviceOpError> {
            self.device
                .run(stringify!($name), Timeouts::property_read(), |f| f.$member())
                .await
        }
    )*};
}

impl AscomFocuserWrapper {
    pub fn new(prog_id: String) -> Result<Self, String> {
        let (device, ()) = StaDevice::open(
            "Focuser",
            move || {
                Com::open(&prog_id)
                    .map(FocuserCom::over)
                    .map_err(|e| format!("Failed to create ASCOM focuser: {e}"))
            },
            |_| (),
            |_| {},
        )?;
        Ok(Self::over(device))
    }

    fn over(device: StaDevice<FocuserCom>) -> Self {
        Self {
            device: device.stopped_as(|| {
                DeviceOpError::not_connected(None, "ASCOM focuser worker has stopped")
            }),
        }
    }

    pub async fn connect(&self) -> Result<(), DeviceOpError> {
        self.device
            .run("connect", Timeouts::connection(), |f| f.connect())
            .await
    }

    pub async fn disconnect(&self) -> Result<(), DeviceOpError> {
        self.device
            .run("disconnect", Timeouts::connection(), |f| f.disconnect())
            .await
    }

    reads! {
        connected: bool = is_connected;
        absolute: bool = absolute;
        position: i32 = position;
        is_moving: bool = is_moving;
        max_step: i32 = max_step;
        max_increment: i32 = max_increment;
        step_size: f64 = step_size;
        temp_comp_available: bool = temp_comp_available;
        temp_comp: bool = temp_comp;
        temperature: f64 = temperature;
    }

    /// `Move`. An IFocuserV2 driver may return only when the move is done.
    pub async fn move_to(&self, value: i32) -> Result<(), DeviceOpError> {
        self.device
            .run("move", Timeouts::focuser_move(), move |f| f.move_to(value))
            .await
    }

    pub async fn halt(&self) -> Result<(), DeviceOpError> {
        self.device
            .run("halt", Timeouts::property_write(), |f| f.halt())
            .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ascom_wrapper::fake_com::{not_implemented, refused, Scripted};
    use skotiq_ascom::com::ComValue;

    #[tokio::test]
    async fn a_member_read_is_answered_by_the_driver() {
        let device = StaDevice::on_test_thread(
            "Focuser",
            || {
                FocuserCom::over(Scripted::com(
                    |call| match call.member {
                        "MaxIncrement" => Ok(ComValue::I4(1200)),
                        "Connected" => Err(refused(call, "COM disconnected")),
                        other => Err(not_implemented(other)),
                    },
                    |_| {},
                ))
            },
            |_| {},
        );
        let wrapper = AscomFocuserWrapper::over(device);
        assert_eq!(wrapper.max_increment().await.unwrap(), 1200);
        assert!(
            wrapper.connected().await.is_err(),
            "a failed Connected read reaches the caller"
        );
    }
}
