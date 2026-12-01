use serde::{Deserialize, Serialize};

/// Stacking method used by the LiveStacking node.
///
/// The names are kebab-cased on the wire (so the same JSON loads on Dart
/// without bespoke conversion).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum StackMethod {
    /// Pure mean of accepted frames. Cheapest, but does not reject outliers.
    #[default]
    Average,
    /// Median with sigma rejection. Best for hot-pixel / satellite-trail
    /// suppression at the cost of a slightly noisier-looking preview at
    /// low frame counts.
    MedianRej,
    /// Sigma-clipped mean. Compromise between Average and MedianRej —
    /// rejects outliers but converges faster than median for the same
    /// frame count.
    Sigma,
}

impl StackMethod {
    /// Lower-case stable string for the bridge layer and tracing logs.
    pub fn as_str(&self) -> &'static str {
        match self {
            StackMethod::Average => "average",
            StackMethod::MedianRej => "median_rej",
            StackMethod::Sigma => "sigma",
        }
    }
}

/// Operating mode for the LiveStacking node.
///
/// `BroadcastOnly` keeps the on-disk captured sub completely untouched —
/// the stack lives only in memory and is published to the broadcast
/// service. `RecordAndBroadcast` additionally writes the stacked JPEG
/// snapshot to the session's save directory on every frame so the user
/// keeps a record of the building image alongside the regular FITS.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum LiveStackingMode {
    #[default]
    BroadcastOnly,
    RecordAndBroadcast,
}

impl LiveStackingMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            LiveStackingMode::BroadcastOnly => "broadcast_only",
            LiveStackingMode::RecordAndBroadcast => "record_and_broadcast",
        }
    }
}

/// Configuration for the [`NodeType::LiveStacking`](crate::NodeType::LiveStacking)
/// node.
///
/// The broadcast is served by the host's API server under `/broadcast`, on
/// that server's port; the node carries no address of its own. Sequences
/// saved while it did (`broadcast_port`, `broadcast_path`) still load: serde
/// ignores the unknown keys.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct LiveStackingConfig {
    /// `BroadcastOnly` or `RecordAndBroadcast`.
    #[serde(default)]
    pub mode: LiveStackingMode,
    /// Stacking method (average / median+rej / sigma-clipped).
    #[serde(default)]
    pub stack_method: StackMethod,
    /// Hard cap on number of frames added to the stack. `0` = unlimited.
    /// Useful at long outreach events to keep memory bounded.
    #[serde(default)]
    pub max_frames_to_stack: u32,
    /// Whether the broadcast endpoint is enabled. When `false` the
    /// stacker still runs (for the local preview), but the HTTP endpoint
    /// returns 404 on `/api/broadcast/live-stack`. The user can flip
    /// this mid-sequence by editing the node when paused.
    #[serde(default = "default_broadcast_enabled")]
    pub broadcast_enabled: bool,
    /// Optional shared secret. When `Some` and non-empty, every
    /// broadcast endpoint requires `?token=…` matching this value.
    /// `None` (or `Some("")`) = public access.
    #[serde(default)]
    pub auth_token: Option<String>,
    /// Optional watermark text rendered on the broadcast JPEG. Supports
    /// the variable interpolation engine — e.g. `"M42 — L
    /// ${integration.hms}"`. `None` disables the watermark entirely.
    #[serde(default)]
    pub watermark_text: Option<String>,
    /// Output thumbnail size (width × height) for the broadcast JPEG.
    /// Larger sizes give a more detailed preview at the cost of LAN
    /// bandwidth. Default 1280×720 (HD).
    #[serde(default = "default_thumbnail_width")]
    pub thumbnail_width: u32,
    #[serde(default = "default_thumbnail_height")]
    pub thumbnail_height: u32,
    // NOTE (OSC scope): the manual OSC / colour-stacking path lives entirely in
    // the bridge stacker (`api::live_stacking`: sensor_mode / bayer_pattern /
    // demosaic_quality on `ApiLiveStackingConfig`) and its Dart surfaces
    // (Stack-and-Share + the live-stacking panel). The unattended sequencer
    // broadcast path does NOT yet feed frames into a colour debayer — the
    // executor's `FrameAccepted` handler does not call
    // `LiveStackingBroadcastService.publishFrame`, and the broadcast renders
    // mono JPEGs. Carrying inert OSC fields on this config (with comments
    // describing a Dart consumer that reads them back) advertised wiring that
    // does not exist, so the fields were removed rather than left dead. When the
    // broadcast frame-feed is implemented, reintroduce them alongside the actual
    // consumer.
}

fn default_broadcast_enabled() -> bool {
    true
}

fn default_thumbnail_width() -> u32 {
    1280
}

fn default_thumbnail_height() -> u32 {
    720
}

impl Default for LiveStackingConfig {
    fn default() -> Self {
        Self {
            mode: LiveStackingMode::default(),
            stack_method: StackMethod::default(),
            max_frames_to_stack: 0,
            broadcast_enabled: default_broadcast_enabled(),
            auth_token: None,
            watermark_text: None,
            thumbnail_width: default_thumbnail_width(),
            thumbnail_height: default_thumbnail_height(),
        }
    }
}

#[cfg(test)]
mod live_stacking_config_tests {
    use super::LiveStackingConfig;

    /// A legacy persisted blob must still deserialize via serde defaults. This
    /// includes blobs from the brief window when an OSC-capable editor wrote
    /// `sensor_mode` / `bayer_pattern` / `demosaic_quality` keys: now that the
    /// unattended broadcast path does not consume them, those keys are unknown
    /// and must be tolerated (serde ignores unknown fields by default) rather
    /// than failing the load of an existing sequence.
    #[test]
    fn legacy_json_with_unknown_osc_keys_still_deserializes() {
        let json = r#"{
            "mode": "record_and_broadcast",
            "stack_method": "average",
            "max_frames_to_stack": 0,
            "broadcast_enabled": true,
            "broadcast_port": 8081,
            "broadcast_path": "/broadcast",
            "auth_token": null,
            "watermark_text": null,
            "thumbnail_width": 1280,
            "thumbnail_height": 720,
            "sensor_mode": "osc",
            "bayer_pattern": "RGGB",
            "demosaic_quality": "vng"
        }"#;

        let config: LiveStackingConfig = serde_json::from_str(json)
            .expect("legacy config with now-removed OSC keys must still deserialize");
        // The fields the broadcast still has load; the port and path a
        // node once carried are ignored with the rest.
        assert_eq!(config.mode, crate::LiveStackingMode::RecordAndBroadcast);
        assert!(config.broadcast_enabled);
    }

    /// An empty persisted blob must load entirely via serde defaults.
    #[test]
    fn empty_json_object_deserializes_to_defaults() {
        let config: LiveStackingConfig =
            serde_json::from_str("{}").expect("empty object must deserialize via serde defaults");
        assert_eq!(config, LiveStackingConfig::default());
    }
}
