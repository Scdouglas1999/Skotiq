use serde::{Deserialize, Serialize};

/// Calibrator on configuration (for flat panel brightness control)
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CalibratorOnConfig {
    /// Brightness level (0-max, typically 0-255)
    pub brightness: i32,
    /// Timeout in seconds for calibrator to reach ready state (default: 30)
    #[serde(default = "default_calibrator_timeout")]
    pub timeout_secs: u32,
}

fn default_calibrator_timeout() -> u32 {
    30
}

impl Default for CalibratorOnConfig {
    fn default() -> Self {
        Self {
            brightness: 128,
            timeout_secs: 30,
        }
    }
}
