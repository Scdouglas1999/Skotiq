//! Live-stacking broadcast session.
//!
//! The [`crate::NodeType::LiveStacking`] instruction arms a
//! [`BroadcastSession`] in the executor's [`BroadcastSlot`]; the bridge's
//! `api_broadcast_*` functions read it for the broadcast endpoints the Dart
//! headless API serves. One session at a time: the Dart broadcast handler binds
//! a single port, and a second LiveStacking node in a plan replaces the first.

use crate::shared_slot::SharedSlot;
use crate::{LiveStackingConfig, LiveStackingMode, StackMethod};

/// The broadcast a LiveStacking node armed, with everything the broadcast
/// endpoints show.
#[derive(Debug, Clone)]
pub struct BroadcastSession {
    /// `NodeDefinition.id` of the LiveStacking node that armed the
    /// session. Surfaced in logs and the broadcast `/info` endpoint.
    pub node_id: String,
    /// Configuration of the active broadcast (mode, port, watermark,
    /// stack method, …).
    pub config: LiveStackingConfig,
    /// Shown by the broadcast `/info` endpoint as "Broadcasting since 22:14:03".
    pub activated_at: chrono::DateTime<chrono::Utc>,
}

impl BroadcastSession {
    pub fn from_config(node_id: &str, config: &LiveStackingConfig) -> Self {
        Self {
            node_id: node_id.to_string(),
            config: config.clone(),
            activated_at: chrono::Utc::now(),
        }
    }

    /// The stack method as the broadcast page names it.
    pub fn stack_method_label(&self) -> &'static str {
        match self.config.stack_method {
            StackMethod::Average => "Average",
            StackMethod::MedianRej => "Median+Rej",
            StackMethod::Sigma => "Sigma-clipped",
        }
    }

    /// The mode as the broadcast page names it.
    pub fn mode_label(&self) -> &'static str {
        match self.config.mode {
            LiveStackingMode::BroadcastOnly => "Broadcast only",
            LiveStackingMode::RecordAndBroadcast => "Record + broadcast",
        }
    }
}

/// Where the executor keeps the armed broadcast session.
pub type BroadcastSlot = SharedSlot<BroadcastSession>;
