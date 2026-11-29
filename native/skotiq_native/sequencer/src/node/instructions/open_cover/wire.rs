use serde::{Deserialize, Serialize};

/// Cover calibrator configuration (for dust cover / flat panel devices)
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct CoverCalibratorConfig {
    /// Timeout in seconds for cover movement (default: 60)
    #[serde(default = "default_cover_timeout")]
    pub timeout_secs: u32,
}

fn default_cover_timeout() -> u32 {
    60
}
