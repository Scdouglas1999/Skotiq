use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RotatorConfig {
    pub target_angle: f64,
    pub relative: bool,
}

impl Default for RotatorConfig {
    fn default() -> Self {
        Self {
            target_angle: 0.0,
            relative: false,
        }
    }
}
