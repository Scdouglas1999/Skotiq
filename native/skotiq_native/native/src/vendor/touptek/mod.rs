//! ToupTek-family cameras.
//!
//! ToupTek builds one camera SDK and ships it under each brand that sells its
//! cameras, with the brand's own library and function prefix (toupcam /
//! `Toupcam_`, ogmacam / `Ogmacam_`, altaircam / `Altaircam_`, ...). The
//! brands this driver loads are the rows of [`TOUPTEK_BRANDS`]; every brand
//! library is driven by the same code through one function table.

use crate::camera_core::{CameraCore, SdkHandle};
use crate::utils::c_text_present;
#[cfg(not(windows))]
use crate::utils::{c_static_text, c_text};
use crate::vendor::sdk_loader::{SdkLock, SdkLockHeld, SdkSlot, SdkUnavailable};
use async_trait::async_trait;
use libloading::Library;
use skotiq_device::camera::{
    CameraCapabilities, CameraState, CameraStatus, ExposureParams, ImageData, SensorInfo, SubFrame,
    VendorFeatures,
};
use skotiq_device::Vendor;
use skotiq_device::{CameraDriver, DeviceDriver, DriverError};
use skotiq_frame::BayerPattern;
use std::collections::HashMap;
#[cfg(not(windows))]
use std::ffi::CString;
use std::ffi::{c_char, c_int, c_uint, c_ushort, c_void};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Mutex, OnceLock};

mod camera;
mod camera_ops;
mod discovery;
mod ffi;
mod sdk;
#[cfg(test)]
mod tests;

// What the driver files share through `use super::*`; the public names
// are the ones below.
use camera::*;
use discovery::*;
use ffi::*;

pub use camera::TouptekCamera;
pub use discovery::{
    discover_devices, discover_devices_for_brand, is_sdk_available, TouptekDeviceInfo,
};
pub use ffi::{
    OgmacamChar, OgmacamDeviceV2, OgmacamFrameInfoV3, OgmacamModelV2, OgmacamResolution,
};
use sdk::*;
