use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ScriptConfig {
    pub script_path: String,
    pub arguments: Vec<String>,
    pub timeout_secs: Option<u32>,
}
