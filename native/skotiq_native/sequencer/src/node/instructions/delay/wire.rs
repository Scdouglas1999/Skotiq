use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DelayConfig {
    pub seconds: f64,
}

impl Default for DelayConfig {
    fn default() -> Self {
        Self { seconds: 5.0 }
    }
}
