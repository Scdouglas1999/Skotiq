//! What a connected device supports: feature flags, ranges and fixed lists
//! that change only when the hardware does. A connected device answers through
//! its handle (`read_capabilities`) and the answer is cached. Readings that
//! change while the device runs (temperatures, positions, motion, states,
//! switch values) are not capabilities; they come from the status reads.

use crate::device_capabilities::cache::{
    capability_cache, CapabilityCacheEntry, CAPABILITY_CACHE_TTL,
};
use crate::device_capabilities::types::DeviceCapabilities;
use crate::error::SkotiqError;
use std::time::Instant;

pub(crate) mod cache;
pub(crate) mod driver;
#[cfg(test)]
mod tests;
pub mod types;

/// `device_id`'s capabilities, read once and then served from the cache.
pub async fn get_device_capabilities(device_id: &str) -> Result<DeviceCapabilities, SkotiqError> {
    {
        let cached = {
            let mut cache = capability_cache().lock().await;
            match cache.get(device_id) {
                Some(entry) if entry.timestamp.elapsed() < CAPABILITY_CACHE_TTL => {
                    Some(entry.capabilities.clone())
                }
                Some(_) => {
                    cache.remove(device_id);
                    None
                }
                None => None,
            }
        };
        if let Some(capabilities) = cached {
            return Ok(capabilities);
        }
    }

    let capabilities = read_capabilities(device_id).await?;

    let mut cache = capability_cache().lock().await;
    cache.insert(
        device_id.to_string(),
        CapabilityCacheEntry {
            capabilities: capabilities.clone(),
            timestamp: Instant::now(),
        },
    );

    Ok(capabilities)
}

/// What the device supports, read through its handle.
///
/// Only a connected device has a handle to ask. Any other id, whatever its
/// type and protocol, answers that it is not connected (or not registered):
/// opening a device just to read what it supports would claim it behind the
/// app's back, and a driver that is not open has nothing real to report.
async fn read_capabilities(device_id: &str) -> Result<DeviceCapabilities, SkotiqError> {
    crate::device_manager::get_device_manager()
        .handle(device_id)
        .await?
        .capabilities(device_id)
        .await
}
