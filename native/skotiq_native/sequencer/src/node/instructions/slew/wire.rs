use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SlewConfig {
    pub use_target_coords: bool,
    pub custom_ra: Option<f64>,
    pub custom_dec: Option<f64>,
}

impl Default for SlewConfig {
    fn default() -> Self {
        Self {
            use_target_coords: true,
            custom_ra: None,
            custom_dec: None,
        }
    }
}
