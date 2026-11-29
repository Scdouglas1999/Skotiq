use crate::error::SkotiqError;
use crate::state::{get_state, EquipmentProfile};
use crate::storage::ObserverLocation;

/// Make `profile` the rig the native side runs with: the devices each role
/// resolves to and the guide camera. The app's database owns the profiles;
/// the native side keeps only the active one, in memory.
pub async fn api_set_active_profile(profile: EquipmentProfile) -> Result<(), SkotiqError> {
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
