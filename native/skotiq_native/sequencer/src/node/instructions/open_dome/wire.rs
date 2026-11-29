use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct DomeConfig {
    pub shutter_only: bool, // If true, only open/close shutter, don't park/unpark dome
}
