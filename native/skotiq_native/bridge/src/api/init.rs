use crate::error::SkotiqError;

/// Where a host keeps what the native side writes. The app resolves each
/// directory (honoring `SKOTIQ_DATA_DIR` and `SKOTIQ_DATABASE_DIR`) and
/// creates it before the call.
pub struct HostPaths {
    /// Defect maps and camera files kept when a download failed.
    pub data_directory: String,
    /// The native rolling log.
    pub log_directory: String,
    /// Equipment profiles, settings, the plate-solver choice and DepthLock
    /// goals.
    pub profile_directory: String,
}

/// Start the native side of a host: logging, device manager, hotplug, the
/// processing hooks, the stores rooted at `paths`, and the sequencer event
/// bridges. Called once at app start, before any other API call.
#[flutter_rust_bridge::frb(sync)]
pub fn api_init_host(paths: HostPaths) -> Result<(), SkotiqError> {
    crate::host::start(&paths)
}

/// Get the version of the native library
#[flutter_rust_bridge::frb(sync)]
pub fn api_get_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// Get the current log file path (today's log)
#[flutter_rust_bridge::frb(sync)]
pub fn api_get_current_log_file() -> Option<String> {
    crate::logging::current_log_file()
}
