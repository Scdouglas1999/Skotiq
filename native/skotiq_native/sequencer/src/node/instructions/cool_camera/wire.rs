use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CoolConfig {
    pub target_temp: f64,
    pub duration_mins: Option<f64>,
}

impl Default for CoolConfig {
    fn default() -> Self {
        Self {
            target_temp: -10.0,
            duration_mins: Some(10.0),
        }
    }
}

impl CoolConfig {
    /// How long the cooler has to bring the sensor to the set-point: the
    /// step's duration, else 15 minutes, ample for any TEC ramp, so a stuck
    /// cooler cannot hold the run forever.
    pub fn settle_budget(&self) -> std::time::Duration {
        const DEFAULT_SETTLE: std::time::Duration = std::time::Duration::from_secs(900);
        const LONGEST_SETTLE: std::time::Duration = std::time::Duration::from_secs(24 * 3600);
        match self.duration_mins {
            None => DEFAULT_SETTLE,
            Some(mins) => std::time::Duration::try_from_secs_f64((mins * 60.0).max(0.0))
                .map_or(DEFAULT_SETTLE, |budget| budget.min(LONGEST_SETTLE)),
        }
    }
}
