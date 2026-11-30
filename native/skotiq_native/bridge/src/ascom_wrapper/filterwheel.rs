//! An ASCOM filter wheel on the STA worker: one call per `IFilterWheel`
//! member. What the members mean is decided in `device_manager::rig::ascom`.

use crate::ascom_wrapper::com::{Com, FilterWheelCom};
use crate::ascom_wrapper::sta_device::StaDevice;
use crate::device_manager::error::DeviceOpError;
use crate::timeout_ops::Timeouts;

pub struct AscomFilterWheelWrapper {
    device: StaDevice<FilterWheelCom>,
}

impl std::fmt::Debug for AscomFilterWheelWrapper {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AscomFilterWheelWrapper").finish()
    }
}

/// Names is the source of truth for the slot count: a wheel whose Names
/// fails is unusable, so the connect fails and the caller drops the wrapper
/// before it is registered.
fn connect(fw: &mut FilterWheelCom) -> Result<(), DeviceOpError> {
    fw.connect()?;
    let names = fw.names().map_err(|e| {
        let msg = format!("ASCOM FilterWheel `Names` query failed after connect: {e}");
        tracing::error!("{}", msg);
        if let Err(d) = fw.disconnect() {
            tracing::warn!(
                "ASCOM FilterWheel disconnect after Names failure failed: {}",
                d
            );
        }
        DeviceOpError::caused_by(None, msg, e)
    })?;
    tracing::info!(
        "ASCOM FilterWheel connected with {} filters: {:?}",
        names.len(),
        names
    );
    // The driver settles before the first position read, which is only
    // logged.
    std::thread::sleep(std::time::Duration::from_millis(500));
    match fw.position() {
        Ok(pos) => tracing::info!("[ASCOM FW] Post-connect initial position read: {}", pos),
        Err(e) => tracing::warn!("[ASCOM FW] Post-connect position read failed: {}", e),
    }
    Ok(())
}

impl AscomFilterWheelWrapper {
    pub fn new(prog_id: String) -> Result<Self, String> {
        let (device, ()) = StaDevice::open(
            "FilterWheel",
            move || {
                let fw = Com::open(&prog_id)
                    .map(FilterWheelCom::over)
                    .map_err(|e| format!("Failed to create ASCOM filter wheel: {e}"))?;
                tracing::info!("ASCOM FilterWheel COM object created for: {}", prog_id);
                Ok(fw)
            },
            |_| (),
            |fw| {
                if let Err(e) = fw.disconnect() {
                    tracing::warn!(
                        "ASCOM filter wheel STA-worker shutdown disconnect failed: {}",
                        e
                    );
                }
            },
        )?;
        Ok(Self::over(device))
    }

    fn over(device: StaDevice<FilterWheelCom>) -> Self {
        Self {
            device: device.stopped_as(|| {
                DeviceOpError::not_connected(None, "ASCOM filter wheel worker has stopped")
            }),
        }
    }

    pub async fn connect(&self) -> Result<(), DeviceOpError> {
        self.device
            .run_as("connect", Timeouts::connection(), connect)
            .await
    }

    pub async fn disconnect(&self) -> Result<(), DeviceOpError> {
        self.device
            .run("disconnect", Timeouts::connection(), |fw| fw.disconnect())
            .await
    }

    pub async fn connected(&self) -> Result<bool, DeviceOpError> {
        self.device
            .run("connected", Timeouts::property_read(), |fw| {
                fw.is_connected()
            })
            .await
    }

    pub async fn position(&self) -> Result<i32, DeviceOpError> {
        self.device
            .run("get_position", Timeouts::property_read(), |fw| {
                let result = fw.position();
                if let Err(e) = &result {
                    tracing::error!("[ASCOM FW] GetPosition failed: {}", e);
                }
                result
            })
            .await
    }

    /// `Position` set. An IFilterWheelV2 driver may return only once the
    /// wheel is there.
    pub async fn set_position(&self, slot: i32) -> Result<(), DeviceOpError> {
        self.device
            .run("move_to_position", Timeouts::filter_wheel(), move |fw| {
                fw.set_position(slot)
            })
            .await
    }

    pub async fn names(&self) -> Result<Vec<String>, DeviceOpError> {
        self.device
            .run("get_filter_names", Timeouts::property_read(), |fw| {
                let result = fw.names();
                if let Err(e) = &result {
                    tracing::error!("ASCOM FilterWheel GetNames failed: {}", e);
                }
                result
            })
            .await
    }

    pub async fn focus_offsets(&self) -> Result<Vec<i32>, DeviceOpError> {
        self.device
            .run("get_focus_offsets", Timeouts::property_read(), |fw| {
                fw.focus_offsets()
            })
            .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ascom_wrapper::fake_com::{not_implemented, refused, Answer, Call, Scripted};
    use skotiq_ascom::com::{ComValue, Dispatch};
    use std::sync::{Arc, Mutex};

    fn wheel(
        script: impl FnMut(&Call<'_>) -> Answer + Send + 'static,
    ) -> (AscomFilterWheelWrapper, Arc<Mutex<Vec<String>>>) {
        let seen: Arc<Mutex<Vec<String>>> = Default::default();
        let log = Arc::clone(&seen);
        let device = StaDevice::on_test_thread(
            "FilterWheel",
            move || {
                FilterWheelCom::over(Scripted::com(script, move |line| {
                    log.lock().expect("lock seen").push(line)
                }))
            },
            |_| {},
        );
        (AscomFilterWheelWrapper::over(device), seen)
    }

    /// A wheel whose `Names` fails after connect fails the connect and is
    /// released; the bridge dispatch then drops the wrapper, so the device
    /// is never registered.
    #[tokio::test]
    async fn a_wheel_without_names_fails_the_connect() {
        let (wrapper, seen) = wheel(|call| match call.member {
            "Names" => Err(refused(call, "COM error 0x80004005")),
            other => Err(not_implemented(other)),
        });
        let error = wrapper
            .connect()
            .await
            .expect_err("Names failure must propagate");
        assert!(error.to_string().contains("Names"), "{error}");
        assert_eq!(
            seen.lock().expect("lock seen").as_slice(),
            ["connection.connect", "get Names", "connection.disconnect"]
        );
    }

    #[tokio::test]
    async fn focus_offsets_are_read_from_the_driver() {
        let (wrapper, _) = wheel(|call| match (call.dispatch, call.member) {
            (Dispatch::Get, "FocusOffsets") => Ok(ComValue::I4Array {
                data: vec![0, 120, 240],
                dim1: 3,
                dim2: 1,
            }),
            (_, other) => Err(not_implemented(other)),
        });
        assert_eq!(wrapper.focus_offsets().await.unwrap(), vec![0, 120, 240]);
    }
}
