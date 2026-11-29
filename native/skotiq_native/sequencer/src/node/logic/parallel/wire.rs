use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ParallelConfig {
    pub required_successes: Option<usize>,
}
