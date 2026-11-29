use crate::{RecoveryAction, TriggerType};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecoveryConfig {
    pub trigger: Option<TriggerType>,
    pub recovery_action: RecoveryAction,
    pub max_retries: u32,
}

impl Default for RecoveryConfig {
    fn default() -> Self {
        Self {
            trigger: None,
            recovery_action: RecoveryAction::default(),
            max_retries: 3,
        }
    }
}
