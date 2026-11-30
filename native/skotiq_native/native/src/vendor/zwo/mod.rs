//! ZWO ASI Camera SDK Wrapper
//!
//! Provides native support for ZWO ASI cameras by wrapping the ASI SDK.
//! The SDK is typically provided as a DLL (Windows) or shared library (macOS/Linux).
//!
//! ## Thread Safety
//!
//! The ZWO SDKs are NOT thread-safe. Each of the three libraries has its own
//! lock, owned by its SDK slot, and a function table is only reachable through
//! the guard that holds that lock (`AsiSdk::lock()`, `EafSdk::lock()`,
//! `EfwSdk::lock()`):
//! - `AsiSdk` - ASI Camera SDK (ASICamera2.dll)
//! - `EafSdk` - EAF Focuser SDK (EAF_focuser.dll)
//! - `EfwSdk` - EFW Filter Wheel SDK (EFW_filter.dll)

// c_long is i32 on Windows and i64 on Linux (LP64), so the `as i32` casts on
// SDK control values are identity on one platform and a real (documented,
// range-checked-by-contract) narrowing on the other. clippy::unnecessary_cast
// fires on whichever platform the cast is the identity — allow it file-wide
// rather than decorating every site; each cast carries its own comment.
#![allow(clippy::unnecessary_cast)]

use crate::buffer_pool::global_u8_pool;
use crate::utils::{c_static_text, c_text, calculate_buffer_size_i32, CleanupGuard};
use crate::vendor::sdk_loader::OpenRegistry;
use async_trait::async_trait;
use skotiq_device::camera::*;
use skotiq_device::Vendor;
use skotiq_device::*;
use std::ffi::{c_char, c_int, c_long, c_uchar};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};

mod camera;
mod camera_ops;
mod discovery;
mod ffi;
mod filter_wheel;
mod focuser;
mod sdk;
#[cfg(test)]
mod tests;

pub use camera::*;
pub use discovery::*;
use ffi::*;
pub use filter_wheel::*;
pub use focuser::*;
use sdk::*;

// Connected-device registries (EAF + EFW). The ZWO SDKs share a single
// OS-level handle per device ID; calling Close on a connected device's ID
// closes the session's handle, and the session's next call answers
// EAF_ERROR_CLOSED / EFW_ERROR_CLOSED (9). Discovery lists these from the
// registry instead of opening them. The lock order is `OpenRegistry`'s.

/// Cached EAF discovery metadata stored for a connected focuser.
/// Mirrors the fields of `ZwoFocuserDiscoveryInfo` exactly so discovery can
/// reconstruct a complete entry without opening the device.
#[derive(Clone)]
struct ConnectedEafEntry {
    focuser_id: i32,
    name: String,
    serial_number: Option<String>,
    sdk_version: Option<String>,
}

/// Cached EFW discovery metadata stored for a connected filter wheel.
/// Mirrors the fields of `ZwoFilterWheelDiscoveryInfo` exactly.
#[derive(Clone)]
struct ConnectedEfwEntry {
    filterwheel_id: i32,
    name: String,
    slot_count: i32,
    serial_number: Option<String>,
    sdk_version: Option<String>,
}

/// Connected EAF focusers by SDK device ID (`ZwoFocuser::focuser_id`).
static CONNECTED_EAF: OpenRegistry<i32, ConnectedEafEntry> = OpenRegistry::new();

/// Connected EFW wheels by SDK device ID (`ZwoFilterWheel::filterwheel_id`).
static CONNECTED_EFW: OpenRegistry<i32, ConnectedEfwEntry> = OpenRegistry::new();

/// Whether `id` is among the devices an EAF or EFW SDK lists. `count` is the
/// SDK's `*GetNum`, which also refreshes the SDK's id table: `*Open` answers
/// INVALID_ID for an id the table does not hold yet.
fn id_is_listed(count: c_int, get_id: impl Fn(c_int, &mut c_int) -> c_int, id: c_int) -> bool {
    (0..count).any(|index| {
        let mut listed: c_int = -1;
        get_id(index, &mut listed) == 0 && listed == id
    })
}

/// An EAF or EFW serial number as Skotiq has always shown it: the bytes in hex
/// up to the first zero byte; `None` when the first byte is zero.
fn accessory_serial(id: [c_uchar; 8]) -> Option<String> {
    let serial: String = id
        .iter()
        .take_while(|&&b| b != 0)
        .map(|&b| format!("{:02X}", b))
        .collect();
    (!serial.is_empty()).then_some(serial)
}
