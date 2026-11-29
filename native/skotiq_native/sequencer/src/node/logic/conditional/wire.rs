use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConditionalConfig {
    pub condition: ConditionalCheck,
    /// Target a specific safety monitor when the condition is
    /// [`ConditionalCheck::SafetyMonitorSafe`]. `None` falls back to the
    /// profile-default / aggregated safety monitor (current behaviour for
    /// single-monitor setups). When set, the value is passed through to
    /// [`crate::device_ops::DeviceOps::safety_is_safe`] as
    /// `Some(safety_id)` so multi-safety-monitor configurations can wire a
    /// conditional branch to one specific device. Ignored for any other
    /// `ConditionalCheck` variant.
    #[serde(default)]
    pub safety_monitor_id: Option<String>,
}

impl Default for ConditionalConfig {
    fn default() -> Self {
        Self {
            condition: ConditionalCheck::Always,
            safety_monitor_id: None,
        }
    }
}

/// Conditions for conditional nodes.
///
/// Wire format:
///
/// The Dart sequence executor emits the conditional payload as
/// `{"type": "<Variant>", "value": <data>}` (see
/// `sequence_executor.dart::ConditionalNode` case in the build-payload
/// switch). With the default externally-tagged serde representation the
/// non-unit variants (HfrBelow, GuidingRmsBelow, AltitudeAbove,
/// MoonSeparationAbove, TimeAfter) failed to deserialize at the FFI
/// boundary — Dart sent `{"type":"HfrBelow","value":1.5}` and serde
/// expects `{"HfrBelow":1.5}`, silently breaking every non-`Always`
/// conditional at runtime.
///
/// So `#[serde(tag = "type", content = "value")]` makes the Rust struct match
/// the Dart wire format. Unit variants serialise as
/// `{"type":"Always"}` (the content tag is omitted for unit variants);
/// tuple variants serialise as `{"type":"HfrBelow","value":1.5}`. The
/// `#[serde(default)]` on `ConditionalConfig.safety_monitor_id` is
/// unaffected — it lives on the containing struct.
///
/// All Rust-side construction goes through the typed enum (grep:
/// `ConditionalCheck::`); no JSON literal in the Rust tree depends on the
/// externally-tagged shape outside the unit tests below.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", content = "value")]
pub enum ConditionalCheck {
    Always,
    /// Check if altitude is above threshold
    AltitudeAbove(f64),
    TimeAfter(i64),
    /// Check if guiding RMS is below threshold
    GuidingRmsBelow(f64),
    /// Check if HFR is below threshold
    HfrBelow(f64),
    WeatherSafe,
    /// Check if moon separation is above degrees
    MoonSeparationAbove(f64),
    /// Check if safety monitor is safe
    SafetyMonitorSafe,
}
