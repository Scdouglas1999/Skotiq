use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct WaitTimeConfig {
    pub wait_until: Option<i64>, // Unix timestamp
    pub wait_for_twilight: Option<TwilightType>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum TwilightType {
    Civil,
    Nautical,
    Astronomical,
}
