//! The native side of a host process: the stores rooted at its profile
//! directory and the hooks other crates call back through. Started by
//! `api_init_host`.

use crate::api::init::HostPaths;
use crate::error::SkotiqError;
use crate::event::system::SystemEvent;
use crate::state::get_state;
use crate::storage::{ProfileStore, SettingsStore};
use std::path::Path;
use std::sync::{Mutex, OnceLock, PoisonError};

/// The directories a host started on.
#[derive(Debug, Clone, PartialEq, Eq)]
struct StartedOn {
    data: String,
    log: String,
    profile: String,
}

impl StartedOn {
    fn of(paths: &HostPaths) -> Self {
        Self {
            data: paths.data_directory.clone(),
            log: paths.log_directory.clone(),
            profile: paths.profile_directory.clone(),
        }
    }
}

impl std::fmt::Display for StartedOn {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "data={} log={} profile={}",
            self.data, self.log, self.profile
        )
    }
}

static STARTED: Mutex<Option<StartedOn>> = Mutex::new(None);

/// Start the native side on `paths`, once per process. Asking again with the
/// same directories is a no-op; other directories are refused, since the
/// stores and the log already live in the first ones.
pub(crate) fn start(paths: &HostPaths) -> Result<(), SkotiqError> {
    start_once(&STARTED, paths, start_on)
}

fn start_once(
    started: &Mutex<Option<StartedOn>>,
    paths: &HostPaths,
    run: impl FnOnce(&HostPaths) -> Result<(), SkotiqError>,
) -> Result<(), SkotiqError> {
    let mut started = started.lock().unwrap_or_else(PoisonError::into_inner);
    let asked = StartedOn::of(paths);
    match started.as_ref() {
        Some(on) if *on == asked => return Ok(()),
        Some(on) => {
            return Err(SkotiqError::OperationFailed(format!(
                "The native side already runs on {on}; it cannot start again on {asked}"
            )))
        }
        None => {}
    }
    run(paths)?;
    *started = Some(asked);
    Ok(())
}

/// The data root comes first: the device manager keeps its positions under
/// it.
fn start_on(paths: &HostPaths) -> Result<(), SkotiqError> {
    crate::data_root::set(std::path::PathBuf::from(&paths.data_directory))
        .map_err(SkotiqError::OperationFailed)?;
    crate::init_panic_handler();
    crate::catch_panic_sync(|| {
        crate::logging::start(Path::new(&paths.log_directory));
        crate::ensure_runtime()?;
        // One ASCOM apartment and message pump for the process, before any
        // device connects; a headless host has no Flutter loop to pump it.
        #[cfg(windows)]
        crate::ascom_wrapper::sta_worker::ensure_sta_worker();
        Ok(())
    })?;
    tracing::info!("Skotiq Native API initialized");
    crate::simulator::faults::arm_from_env();
    let _ = get_state();
    install_hooks();
    // After the runtime: hotplug messages invalidate discovery caches and
    // fan out through the event stream.
    crate::hotplug::start_os_hotplug_listener();
    let _ = crate::device_manager::get_device_manager();
    get_state().publish_system_event(SystemEvent::Initialized);

    tracing::info!(
        "Host paths: data={} log={} profile={}",
        paths.data_directory,
        paths.log_directory,
        paths.profile_directory
    );
    let profile_directory = Path::new(&paths.profile_directory);
    open_profile_store(profile_directory).map_err(SkotiqError::OperationFailed)?;
    open_settings_stores(profile_directory).map_err(SkotiqError::OperationFailed)?;
    crate::api::sequencer::event_bridge::start_sequencer_event_bridges()
}

static PROFILES: OnceLock<ProfileStore> = OnceLock::new();
static SETTINGS: OnceLock<SettingsStore> = OnceLock::new();

/// Open the profile store in `dir`.
fn open_profile_store(dir: &Path) -> Result<(), String> {
    PROFILES
        .set(ProfileStore::open_in(dir)?)
        .map_err(|_| "Profile storage already initialized".to_string())
}

/// Open the settings, plate-solver and DepthLock stores in `dir` and load the
/// observing site into memory.
fn open_settings_stores(dir: &Path) -> Result<(), String> {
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn paths(root: &str) -> HostPaths {
        HostPaths {
            data_directory: format!("{root}/data"),
            log_directory: format!("{root}/logs"),
            profile_directory: format!("{root}/profile"),
        }
    }

    #[test]
    fn a_second_start_on_the_same_directories_does_nothing() {
        let started = Mutex::new(None);
        let runs = Cell::new(0);
        let run = |_: &HostPaths| {
            runs.set(runs.get() + 1);
            Ok(())
        };
        start_once(&started, &paths("/srv/a"), run).unwrap();
        start_once(&started, &paths("/srv/a"), run).unwrap();
        assert_eq!(runs.get(), 1);
    }

    #[test]
    fn a_start_on_other_directories_is_refused() {
        let started = Mutex::new(None);
        start_once(&started, &paths("/srv/a"), |_| Ok(())).unwrap();
        let error = start_once(&started, &paths("/srv/b"), |_| {
            panic!("the native side started twice")
        })
        .expect_err("other directories");
        assert!(error.to_string().contains("/srv/a/profile"), "{error}");
    }

    #[test]
    fn a_failed_start_can_be_tried_again() {
        let started = Mutex::new(None);
        start_once(&started, &paths("/srv/a"), |_| {
            Err(SkotiqError::OperationFailed("disk full".into()))
        })
        .expect_err("first start fails");
        let runs = Cell::new(0);
        start_once(&started, &paths("/srv/a"), |_| {
            runs.set(1);
            Ok(())
        })
        .unwrap();
        assert_eq!(runs.get(), 1);
    }
}
