//! The native side of a host process: the stores rooted at its profile
//! directory and the hooks other crates call back through. Started by
//! `api_init_host`.

use crate::storage::{ProfileStore, SettingsStore};
use std::path::Path;
use std::sync::OnceLock;

static PROFILES: OnceLock<ProfileStore> = OnceLock::new();
static SETTINGS: OnceLock<SettingsStore> = OnceLock::new();

/// Open the profile store in `dir`.
pub(crate) fn open_profile_store(dir: &Path) -> Result<(), String> {
    PROFILES
        .set(ProfileStore::open_in(dir)?)
        .map_err(|_| "Profile storage already initialized".to_string())
}

/// Open the settings, plate-solver and DepthLock stores in `dir` and load the
/// observing site into memory.
pub(crate) fn open_settings_stores(dir: &Path) -> Result<(), String> {
    SETTINGS
        .set(SettingsStore::open_in(dir)?)
        .map_err(|_| "Settings storage already initialized".to_string())?;
    crate::solver::preference::open(dir)?;
    // DepthLock installs its verdict source on the executor here, so a bound
    // plan is honored from the first run of the launch.
    crate::depthlock_service::init(dir)?;
    crate::state::get_state().load_observer_location_from_settings();
    Ok(())
}

pub(crate) fn profiles() -> Result<&'static ProfileStore, String> {
    PROFILES
        .get()
        .ok_or_else(|| "Profile storage not initialized".to_string())
}

pub(crate) fn settings() -> Result<&'static SettingsStore, String> {
    SETTINGS
        .get()
        .ok_or_else(|| "Settings storage not initialized".to_string())
}

/// Hand the processing crate the bridge's callbacks: pass reports onto the
/// event bus, and Darkroom's lookup of an in-memory live stack.
pub(crate) fn install_hooks() {
    crate::api::post_session::publish_pass_reports();
    crate::api::live_stacking::register_darkroom_live_stack_resolver();
}
