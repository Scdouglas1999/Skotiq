//! QHY Camera SDK Wrapper
//!
//! Provides native support for QHY cameras by wrapping the QHY SDK.
//! QHY cameras support advanced features like readout modes and sensor chamber readings.
//!
//! ## Thread Safety
//!
//! The QHY SDK is NOT thread-safe. Its function table is only reachable through
//! the guard from `QhySdk::lock()`, which holds the SDK's lock. QHY filter wheels
//! (CFW) are controlled through the camera SDK, so they share that lock.
//!
//! ## Safety Measures for Discovery
//!
//! The QHY SDK has been known to crash or hang during device enumeration on certain
//! systems. This module includes several safety measures:
//!
//! 1. **Enable/Disable Flag**: the user can switch QHY discovery off
//! 2. **Bounded scan**: discovery runs as an `SdkScan` on a blocking task, so a
//!    panic is reported as an error and a stall as a timeout (10 seconds unless
//!    the quirks database sets another); a timed-out scan keeps the `QhySdk`
//!    lock until the SDK returns, and the next discovery scans again

use crate::buffer_pool::global_u8_pool;
use crate::utils::c_text;
use async_trait::async_trait;
use skotiq_device::camera::*;
use skotiq_device::Vendor;
use skotiq_device::*;
use std::ffi::{c_char, c_double, c_int, c_uint, c_void, CString};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

mod camera;
mod camera_ops;
mod discovery;
mod ffi;
mod filter_wheel;
mod sdk;
mod session;
#[cfg(test)]
mod tests;

// What the driver files share through `use super::*`; the public names
// are the ones below.
use camera::*;
use ffi::*;
use sdk::*;

pub use camera::QhyCamera;
pub use discovery::{discover_devices, is_sdk_available, QhyCameraInfo};
pub use ffi::QhyControl;
pub use filter_wheel::{discover_filter_wheels, QhyFilterWheel, QhyFilterWheelInfo};
pub use sdk::{is_qhy_discovery_enabled, set_qhy_discovery_enabled, QhyDiscoveryConfig};
