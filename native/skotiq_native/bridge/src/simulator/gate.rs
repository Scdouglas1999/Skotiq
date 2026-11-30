//! The simulator's not-connected sentences, and the status reads of the
//! simulated focuser, filter wheel and rotator.
//!
//! `device_manager::connection::connect_simulator` flips a simulator
//! singleton's `connected` flag; a read here answers from the singleton only
//! while it is connected and otherwise says so, as a real driver that lost
//! its handle does. Each read consults the fault registry first
//! (`<device>.status`, see [`crate::simulator::faults`]). The simulated camera
//! and mount hold their own gates in `simulator::driver`.

use crate::device::{FilterWheelStatus, FocuserStatus, RotatorStatus};
use crate::device_manager::error::DeviceOpError;
use crate::simulator::filter_wheel::get_sim_filterwheel;
use crate::simulator::focuser::get_sim_focuser;
use crate::simulator::rotator::get_sim_rotator;

/// Format the not-connected error message uniformly across all simulator
/// device types. Keeping the wording centralized means tests can match on
/// a single substring (`"is not connected"`) without coupling to the exact
/// phrasing of each device type.
pub(crate) fn not_connected(kind: &str) -> DeviceOpError {
    DeviceOpError::not_connected(
        None,
        format!(
            "Simulator {} is not connected. Call connect_device first.",
            kind
        ),
    )
}

/// Message for a simulator device that was connected and then *lost its
/// handle* mid-session, as opposed to one that was never connected.
///
/// Worded to match [`not_connected`] on the substring tests match against
/// (`"is not connected"`) while still naming the injected fault, so a log from
/// a fault-injection run cannot be mistaken for a real disconnection.
pub(crate) fn not_connected_injected(key: &str) -> String {
    format!(
        "Simulator device for '{}' is not connected: the driver handle was lost \
         mid-session (injected fault).",
        key
    )
}

/// Consult the fault registry for `key`, mapping a fired fault to `Err`.
///
/// Every gate below calls this before doing its normal work, which is what lets
/// a test arm a fault without touching any call site. Keys are the
/// `"<device>.<operation>"` strings documented on [`faults::arm`].
async fn faults(key: &str) -> Result<(), DeviceOpError> {
    crate::simulator::faults::check(key).await
}

#[inline]
pub(crate) fn not_connected_focuser() -> DeviceOpError {
    not_connected("focuser")
}

#[inline]
pub(crate) fn not_connected_filterwheel() -> DeviceOpError {
    not_connected("filter wheel")
}

#[inline]
pub(crate) fn not_connected_rotator() -> DeviceOpError {
    not_connected("rotator")
}

/// Read-side helper for focuser ops.
pub(crate) async fn read_focuser_status() -> Result<FocuserStatus, DeviceOpError> {
    faults("focuser.status").await?;
    let focuser = get_sim_focuser().read().await;
    if !focuser.status.connected {
        return Err(not_connected("focuser"));
    }
    let mut status = focuser.status.clone();
    crate::simulator::focuser::sim_focuser_status_now(&mut status);
    if status.temperature.is_some() {
        status.temperature = Some(crate::simulator::focuser::sim_focuser_temperature_c());
    }
    Ok(status)
}

/// Read-side helper for filter wheel ops.
pub(crate) async fn read_filterwheel_status() -> Result<FilterWheelStatus, DeviceOpError> {
    faults("filterwheel.status").await?;
    let fw = get_sim_filterwheel().read().await;
    if !fw.status.connected {
        return Err(not_connected("filter wheel"));
    }
    Ok(fw.status.clone())
}

/// Read-side helper for rotator ops.
pub(crate) async fn read_rotator_status() -> Result<RotatorStatus, DeviceOpError> {
    faults("rotator.status").await?;
    let rotator = get_sim_rotator().read().await;
    if !rotator.status.connected {
        return Err(not_connected("rotator"));
    }
    Ok(rotator.status.clone())
}
