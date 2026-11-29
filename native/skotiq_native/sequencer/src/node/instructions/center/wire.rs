use crate::default_enabled;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CenterConfig {
    pub use_target_coords: bool,
    pub custom_ra: Option<f64>,
    pub custom_dec: Option<f64>,
    /// How close to the target counts as centered, in arcseconds. `None`, as
    /// every Center step and every recenter of a run is, takes the
    /// operator's Settings > Plate solving > Centering tolerance; a value
    /// here is for a caller that decides it itself (manual centering passes
    /// that same setting, the obstruction probe only wants a solve).
    #[serde(default)]
    pub accuracy_arcsec: Option<f64>,
    pub max_attempts: u32,
    pub exposure_duration: f64,
    pub filter: Option<String>,
    /// Whether each correction syncs the mount to the solve and slews to the
    /// target again. Off, the correction is an offset slew by the measured
    /// error and the mount's pointing model is left alone.
    #[serde(default = "default_enabled")]
    pub sync_mount: bool,
}

impl CenterConfig {
    /// How a run centers its target again by itself: after a mount fault,
    /// after a weather hold and when the drift trigger fires. Three attempts
    /// of 5 s frames at the operator's centering tolerance; `sync_mount` says
    /// whether each correction syncs.
    pub fn run_recenter(sync_mount: bool) -> Self {
        Self {
            use_target_coords: true,
            custom_ra: None,
            custom_dec: None,
            accuracy_arcsec: None,
            max_attempts: 3,
            exposure_duration: 5.0,
            filter: None,
            sync_mount,
        }
    }
}

impl Default for CenterConfig {
    fn default() -> Self {
        Self {
            use_target_coords: true,
            custom_ra: None,
            custom_dec: None,
            accuracy_arcsec: None,
            max_attempts: 5,
            exposure_duration: 5.0,
            filter: None,
            sync_mount: true,
        }
    }
}
