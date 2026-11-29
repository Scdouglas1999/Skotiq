use crate::GuiderSettle;
use serde::{Deserialize, Serialize};

/// Method to determine when meridian flip should trigger
#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default, PartialEq)]
pub enum MeridianTriggerMethod {
    #[default]
    MinutesPastMeridian,
    MinutesBeforeLimit,
    HourAngleThreshold,
    /// Flip when mount stops tracking due to hitting its custom tracking limits.
    /// Uses a heuristic (connected, not slewing/parked, pre-flip pier side, HA > 0)
    /// to distinguish limit hits from actual errors.
    OnTrackingLimitHit,
}

/// What a run does when the mount stops tracking on the west side of the pier
/// before the configured flip window, as a mount does at its own tracking
/// limit.
///
/// `FlipEarly` flips to the east side as soon as the stop is adopted, so the
/// mount tracks again within minutes; a mount that refuses that slew (the new
/// pointing is outside its east-side limit) falls back to waiting.
/// `WaitForFlipWindow` holds with tracking off until the configured flip
/// window opens. Neither restarts tracking into the limit.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default, PartialEq, Eq)]
pub enum TrackingLimitPolicy {
    #[default]
    FlipEarly,
    WaitForFlipWindow,
}

/// Action when flip fails after all retries
#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default, PartialEq)]
pub enum FlipFailureAction {
    #[default]
    PauseAndAlert,
    AbortAndPark,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MeridianFlipConfig {
    // Trigger conditions
    pub trigger_method: MeridianTriggerMethod,
    pub minutes_past_meridian: f64,
    pub minutes_before_limit: f64,
    pub hour_angle_threshold: f64,
    /// Minutes to wait after tracking limit is detected before flipping (0 = immediate).
    /// Only used with OnTrackingLimitHit trigger method.
    #[serde(default)]
    pub tracking_limit_wait_minutes: f64,
    /// Stop tracking this many minutes before the target reaches the meridian
    /// and take no frames until the flip at `minutes_past_meridian` (N.I.N.A.'s
    /// "pause before meridian"), for a rig whose tube hits the tripod near the
    /// meridian. 0 is off. Only used with the MinutesPastMeridian method; see
    /// `instructions::pre_meridian_hold`.
    #[serde(default)]
    pub pause_before_meridian_minutes: f64,
    /// What to do when the mount stops tracking on the pre-flip side before
    /// the flip window. See [`TrackingLimitPolicy`].
    #[serde(default)]
    pub tracking_limit_policy: TrackingLimitPolicy,

    // Flip sequence options
    pub pause_guiding: bool,
    pub auto_center: bool,
    pub refocus_after: bool,
    pub settle_time: f64,
    pub resume_guiding: bool,

    // Error handling
    pub max_retries: u32,
    pub retry_delays_secs: Vec<f64>,
    pub failure_action: FlipFailureAction,

    /// Minimum altitude (degrees) the target must be at, after the flip, for
    /// the executor to proceed. Below ~10° atmospheric refraction makes
    /// plate-solve unreliable and most amateur mounts approach their lower
    /// limit.
    #[serde(default = "default_min_post_flip_altitude_deg")]
    pub min_post_flip_altitude_deg: f64,

    /// Tolerance (degrees) for the RA/Dec coordinate-fallback pier-side
    /// verification used when the mount does not report pier side natively.
    /// Defaults to 1 arcminute.
    #[serde(default = "default_flip_coordinate_tolerance_deg")]
    pub flip_coordinate_tolerance_deg: f64,

    /// How many times to retry mount park / abort-slew / set-tracking calls
    /// inside `execute_failure_action` before giving up.
    #[serde(default = "default_safety_action_retry_count")]
    pub safety_action_retry_count: u32,

    /// Delay (seconds) between safety-action retries.
    #[serde(default = "default_safety_action_retry_delay_secs")]
    pub safety_action_retry_delay_secs: f64,

    // Post-flip guider re-lock settle. These mirror StartGuidingConfig and come
    // from the user's guiding settle settings, so the re-lock is held to the same
    // standard the normal Start Guiding path applies; `#[serde(default)]` keeps
    // previously-saved sequences loading.
    /// Guider settle threshold (pixels) for the post-flip re-lock. Sourced from
    /// the user's guiding settle settings.
    #[serde(default = "default_guider_settle_pixels")]
    pub guider_settle_pixels: f64,

    /// Guider settle stabilisation time (seconds) for the post-flip re-lock —
    /// how long guiding must stay under the threshold.
    #[serde(default = "default_guider_settle_time")]
    pub guider_settle_time: f64,

    /// Guider settle timeout (seconds) for the post-flip re-lock.
    #[serde(default = "default_guider_settle_timeout")]
    pub guider_settle_timeout: f64,

    /// Ceiling on post-settle guiding RMS (pixels) sampled after the re-lock
    /// before declaring guiding good. Mirrors StartGuidingConfig's gate so a
    /// poor post-flip re-lock fails (→ failure_action) instead of resuming
    /// imaging on bad guiding.
    #[serde(default = "default_meridian_max_post_settle_rms_pixels")]
    pub max_post_settle_rms_pixels: f64,
}

// Exposed as `pub(crate)` so executor tests can reference the canonical
// defaults without re-hardcoding them.
pub(crate) fn default_min_post_flip_altitude_deg() -> f64 {
    10.0
}

pub(crate) fn default_flip_coordinate_tolerance_deg() -> f64 {
    1.0 / 60.0
}

pub(crate) fn default_safety_action_retry_count() -> u32 {
    3
}

pub(crate) fn default_safety_action_retry_delay_secs() -> f64 {
    5.0
}

// The post-flip guider settle is the Start Guiding one, so an operator who
// does not override it gets the same behavior on both paths.
pub(crate) fn default_guider_settle_pixels() -> f64 {
    GuiderSettle::START_GUIDING.pixels
}

pub(crate) fn default_guider_settle_time() -> f64 {
    GuiderSettle::START_GUIDING.time_secs
}

pub(crate) fn default_guider_settle_timeout() -> f64 {
    GuiderSettle::START_GUIDING.timeout_secs
}

pub(crate) fn default_meridian_max_post_settle_rms_pixels() -> f64 {
    3.0
}

impl Default for MeridianFlipConfig {
    fn default() -> Self {
        Self {
            trigger_method: MeridianTriggerMethod::MinutesPastMeridian,
            minutes_past_meridian: 5.0,
            minutes_before_limit: 10.0,
            hour_angle_threshold: 0.5,
            tracking_limit_wait_minutes: 0.0,
            pause_before_meridian_minutes: 0.0,
            tracking_limit_policy: TrackingLimitPolicy::FlipEarly,
            pause_guiding: true,
            auto_center: true,
            refocus_after: false,
            settle_time: 10.0,
            resume_guiding: true,
            max_retries: 3,
            retry_delays_secs: vec![30.0, 60.0, 120.0],
            failure_action: FlipFailureAction::PauseAndAlert,
            // These defaults equal StartGuidingConfig's defaults.
            min_post_flip_altitude_deg: default_min_post_flip_altitude_deg(),
            flip_coordinate_tolerance_deg: default_flip_coordinate_tolerance_deg(),
            safety_action_retry_count: default_safety_action_retry_count(),
            safety_action_retry_delay_secs: default_safety_action_retry_delay_secs(),
            guider_settle_pixels: default_guider_settle_pixels(),
            guider_settle_time: default_guider_settle_time(),
            guider_settle_timeout: default_guider_settle_timeout(),
            max_post_settle_rms_pixels: default_meridian_max_post_settle_rms_pixels(),
        }
    }
}
