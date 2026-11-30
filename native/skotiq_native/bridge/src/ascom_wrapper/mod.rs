//! ASCOM STA-thread wrappers grouped by device class.
//!
//! Each submodule wraps one ICamera/IMount/etc. interface with the
//! single-threaded apartment marshalling required for Win32 COM. See
//! the per-file module-level docs for the as-cast / unwrap_or policy
//! that applies to that interface.

mod accessory;
pub mod camera;
pub(crate) mod com;
pub mod covercalibrator;
pub mod dome;
#[cfg(test)]
pub(crate) mod fake_com;
pub mod filterwheel;
pub mod focuser;
pub mod mount;
pub mod rotator;
pub mod safetymonitor;
pub(crate) mod sta_device;
pub mod sta_worker;
pub mod switch;
pub mod weather;

use crate::device_manager::error::DeviceOpError;
use std::time::Duration;
use tokio::sync::oneshot;

/// The STA worker's answer to one command for a `device` ("Mount"). A worker
/// that stopped answering took the driver with it; a command past `timeout`
/// is reported as a timeout.
pub(crate) async fn recv_with_timeout<T, E: From<DeviceOpError>>(
    device: &str,
    rx: oneshot::Receiver<Result<T, E>>,
    timeout: Duration,
    operation: &str,
) -> Result<T, E> {
    match tokio::time::timeout(timeout, rx).await {
        Ok(Ok(result)) => result,
        Ok(Err(_)) => Err(DeviceOpError::not_connected(
            None,
            format!("Worker thread dead during {operation}"),
        )
        .into()),
        Err(_) => Err(DeviceOpError::Timeout {
            device_id: None,
            detail: format!("{device} {operation} timed out after {timeout:?}"),
        }
        .into()),
    }
}

/// Runs a device's command pump on a thread of its own, as the STA worker
/// would, for a test that has no worker.
#[cfg(test)]
pub(crate) fn pump_on_test_thread(make: impl FnOnce() -> sta_worker::DevicePump + Send + 'static) {
    std::thread::spawn(move || {
        let mut pump = make();
        loop {
            match pump() {
                sta_worker::PumpOutcome::DidWork => {}
                sta_worker::PumpOutcome::Idle => {
                    std::thread::sleep(std::time::Duration::from_millis(1))
                }
                sta_worker::PumpOutcome::Finished => break,
            }
        }
    });
}

/// [`ascom_error`] for a failure inside `what` ("Failed to set cooler").
pub(crate) fn ascom_error_in(
    what: &str,
    error: skotiq_ascom::AscomError,
) -> skotiq_device::DriverError {
    DeviceOpError::caused_by(None, format!("{what}: {error}"), error).into()
}

/// An ASCOM failure as a driver error, in the driver's words and of the kind
/// it named.
pub(crate) fn ascom_error(error: skotiq_ascom::AscomError) -> skotiq_device::DriverError {
    DeviceOpError::from(error).into()
}
