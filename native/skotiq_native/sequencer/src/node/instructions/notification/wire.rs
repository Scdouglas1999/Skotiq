use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct NotificationConfig {
    pub title: String,
    pub message: String,
    pub level: NotificationLevel,
    /// per-node override list of NotificationTransportKind
    /// names (Dart-side enum, serialised as string). When set, the Dart
    /// NotificationRouter dispatches via these transports instead of the
    /// matrix's `custom` rule. `None` (or empty) = inherit matrix routing.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub explicit_transports: Option<Vec<String>>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
pub enum NotificationLevel {
    #[default]
    Info,
    Warning,
    Error,
    Success,
}
