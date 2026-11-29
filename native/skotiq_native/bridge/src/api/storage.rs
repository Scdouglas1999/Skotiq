use crate::error::SkotiqError;
use crate::state::{get_state, EquipmentProfile};
use crate::storage::ObserverLocation;

// Equipment profiles

fn profiles() -> Result<&'static crate::storage::ProfileStore, SkotiqError> {
    crate::host::profiles().map_err(SkotiqError::OperationFailed)
}

/// Get all equipment profiles
#[flutter_rust_bridge::frb(sync)]
pub fn api_get_profiles() -> Result<Vec<EquipmentProfile>, SkotiqError> {
    profiles()?
        .load_profiles()
        .map_err(SkotiqError::OperationFailed)
}

/// Save an equipment profile
#[flutter_rust_bridge::frb(sync)]
pub fn api_save_profile(profile: EquipmentProfile) -> Result<(), SkotiqError> {
    profiles()?
        .save_profile(&profile)
        .map_err(SkotiqError::OperationFailed)
}

/// Delete an equipment profile
#[flutter_rust_bridge::frb(sync)]
pub fn api_delete_profile(profile_id: String) -> Result<(), SkotiqError> {
    profiles()?
        .delete_profile(&profile_id)
        .map_err(SkotiqError::OperationFailed)
}

/// Load a profile and set as active
pub async fn api_load_profile(profile_id: String) -> Result<(), SkotiqError> {
    let profile = profiles()?
        .get_profile(&profile_id)
        .map_err(SkotiqError::OperationFailed)?;
    get_state().set_profile(Some(profile)).await;
    Ok(())
}

/// Get the currently active profile
pub async fn api_get_active_profile() -> Result<Option<EquipmentProfile>, SkotiqError> {
    Ok(get_state().get_profile().await)
}

/// Get observer location
#[flutter_rust_bridge::frb(sync)]
pub fn api_get_location() -> Result<Option<ObserverLocation>, SkotiqError> {
    get_state()
        .get_observer_location()
        .map_err(|e| SkotiqError::OperationFailed(e))
}

/// Set observer location
#[flutter_rust_bridge::frb(sync)]
pub fn api_set_location(location: Option<ObserverLocation>) -> Result<(), SkotiqError> {
    match &location {
        Some(loc) => {
            tracing::info!(
                "[API] api_set_location called with lat={}, lon={}, elev={}",
                loc.latitude,
                loc.longitude,
                loc.elevation
            );
        }
        None => {
            tracing::info!("[API] api_set_location called with None");
        }
    }
    let result = get_state().set_observer_location(location);
    match &result {
        Ok(_) => {
            tracing::debug!("[API] api_set_location succeeded");
        }
        Err(ref e) => {
            tracing::error!("[API] api_set_location failed: {}", e);
        }
    }
    result.map_err(|e| SkotiqError::OperationFailed(e))
}
