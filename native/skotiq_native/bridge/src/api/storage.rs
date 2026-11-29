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

pub async fn api_get_active_profile() -> Result<Option<EquipmentProfile>, SkotiqError> {
    Ok(get_state().get_profile().await)
}

#[flutter_rust_bridge::frb(sync)]
pub fn api_get_location() -> Result<Option<ObserverLocation>, SkotiqError> {
    get_state()
        .get_observer_location()
        .map_err(SkotiqError::operation_failed)
}

/// Set the observing site; `None` means the user has none.
#[flutter_rust_bridge::frb(sync)]
pub fn api_set_location(location: Option<ObserverLocation>) -> Result<(), SkotiqError> {
    get_state()
        .set_observer_location(location)
        .map_err(SkotiqError::operation_failed)
}
