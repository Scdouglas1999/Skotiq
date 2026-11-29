use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FlatWizardConfig {
    /// Target ADU value for flats
    pub target_adu: u16,
    /// Minimum exposure time to try (seconds)
    pub min_exposure: f64,
    /// Maximum exposure time to try (seconds)
    pub max_exposure: f64,
    /// ADU tolerance percentage (default: 5%)
    pub tolerance_percent: f64,
    /// Where flats are taken from (panel, dawn sky, dusk sky)
    pub panel_location: PanelLocation,
    pub filter: Option<String>,
    /// Filter position (0-based index). When specified, used instead of filter name.
    #[serde(default)]
    pub filter_index: Option<i32>,
    /// Initial brightness for flat panel (0-255, ignored for sky flats)
    #[serde(default = "default_brightness")]
    pub brightness: i32,
    /// Whether to auto-adjust brightness if target ADU can't be reached
    #[serde(default)]
    pub auto_adjust_brightness: bool,
    /// Minimum brightness to try when auto-adjusting
    #[serde(default = "default_min_brightness")]
    pub min_brightness: i32,
    /// Maximum brightness to try when auto-adjusting
    #[serde(default = "default_max_brightness")]
    pub max_brightness: i32,
    /// Number of flat frames the wizard captures and saves after finding optimal exposure
    #[serde(default = "default_flat_count")]
    pub flat_count: u32,
    /// Test exposures the search may take to find the flat exposure: the
    /// app's "Exposure calibration attempts" setting. Clamped to
    /// 1..=[`MAX_FLAT_CALIBRATION_ATTEMPTS`].
    #[serde(default = "default_flat_calibration_attempts")]
    pub max_iterations: u32,
}

/// Default for the "Exposure calibration attempts" flat setting. Twilight
/// skies and dim panels need many tries.
pub const DEFAULT_FLAT_CALIBRATION_ATTEMPTS: u32 = 20;

/// Ceiling on that setting.
pub const MAX_FLAT_CALIBRATION_ATTEMPTS: u32 = 100;

fn default_flat_calibration_attempts() -> u32 {
    DEFAULT_FLAT_CALIBRATION_ATTEMPTS
}

fn default_brightness() -> i32 {
    128
}

fn default_min_brightness() -> i32 {
    10
}

fn default_max_brightness() -> i32 {
    255
}

fn default_flat_count() -> u32 {
    30
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum PanelLocation {
    DawnSky,
    DuskSky,
    FlatPanel,
}

impl Default for FlatWizardConfig {
    fn default() -> Self {
        Self {
            target_adu: 32000,
            min_exposure: 0.001,
            max_exposure: 10.0,
            tolerance_percent: 5.0,
            panel_location: PanelLocation::DuskSky,
            filter: None,
            filter_index: None,
            brightness: 128,
            auto_adjust_brightness: false,
            min_brightness: 10,
            max_brightness: 255,
            flat_count: default_flat_count(),
            max_iterations: DEFAULT_FLAT_CALIBRATION_ATTEMPTS,
        }
    }
}
