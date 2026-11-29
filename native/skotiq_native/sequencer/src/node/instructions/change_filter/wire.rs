use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct FilterConfig {
    pub filter_name: String,
    pub filter_index: Option<i32>,
    /// Timeout in seconds for filter wheel change operation.
    /// If None, uses default of 120 seconds.
    /// Some filter wheels (especially those with many positions or motorized covers)
    /// may require longer timeouts.
    #[serde(default)]
    pub timeout_secs: Option<u32>,
}
