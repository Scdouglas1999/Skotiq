use crate::{DitherConfig, MeridianFlipConfig};
use serde::{Deserialize, Serialize};

/// Trigger types that run in parallel
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum TriggerType {
    /// Trigger when HFR degrades beyond acceptable limits.
    ///
    /// Two modes of operation:
    /// - **Relative mode** (`threshold_percent`): Triggers when HFR increases by
    ///   more than this percentage above the baseline HFR (set after autofocus).
    /// - **Absolute mode** (`absolute_threshold`): Triggers when HFR exceeds a
    ///   fixed value in arcseconds/pixels, regardless of baseline.
    ///
    /// `consecutive_frames` prevents false positives from momentary seeing spikes
    /// by requiring multiple consecutive frames above the threshold before firing.
    HfrDegraded {
        /// Percentage above baseline HFR that triggers (e.g., 20.0 = 20% above baseline).
        /// Used in relative mode. Set to 0.0 or leave at default to disable relative check.
        threshold_percent: f64,
        /// Absolute HFR threshold in arcseconds/pixels. When current HFR exceeds this
        /// value, the trigger fires regardless of baseline. Set to 0.0 to disable.
        #[serde(default)]
        absolute_threshold: f64,
        /// Number of consecutive frames that must exceed the threshold before triggering.
        /// Prevents false positives from momentary seeing spikes. Default is 1 (trigger immediately).
        #[serde(default = "default_consecutive_frames")]
        consecutive_frames: u32,
    },
    /// Trigger when meridian flip is needed
    MeridianFlip { config: MeridianFlipConfig },
    /// Trigger when guiding fails
    GuidingFailed {
        rms_threshold: f64,
        duration_secs: f64,
        /// how many seconds of guiding-RMS history to retain.
        /// `update_guiding_rms` trims the rolling window to this duration so
        /// older (stale) samples cannot mask a recent spike. Default 300 s.
        #[serde(default = "default_guiding_rms_retention_secs")]
        rms_retention_secs: u64,
    },
    /// The target is below the site's altitude floor in the direction it
    /// stands, or below `min_altitude` when the step names a limit of its
    /// own. With both, it must clear both.
    AltitudeLimit {
        #[serde(default)]
        min_altitude: Option<f64>,
    },
    /// Trigger when weather unsafe
    WeatherUnsafe,
    /// Trigger when temperature changes
    TemperatureShift { degrees: f64 },
    /// Trigger on filter change
    FilterChange,
    /// Trigger when dawn is approaching (astronomical twilight)
    DawnApproaching { minutes_before: f64 },
    /// Autofocus every N exposures, or every so many minutes, whichever comes
    /// first. 0 turns that cadence off; both 0 turns the trigger off.
    AutofocusInterval {
        every_n_frames: u32,
        #[serde(default)]
        every_minutes: u32,
    },
    /// Trigger dither every N exposures
    DitherInterval { every_n_frames: u32 },
    /// Mount tracking was lost during exposure
    MountTrackingLost,
    /// Dome shutter is not open when expected
    DomeShutterNotOpen,
    /// Guide star lost - guider reports no star or lost lock
    GuideStarLost,
    /// Focus drift detection - monotonically increasing HFR moving average over N frames
    /// Unlike HfrDegraded which catches sudden spikes, this detects gradual drift
    FocusDrift {
        /// Number of HFR samples to track in the moving window
        window_size: usize,
        /// Minimum number of consecutive increases before triggering (must be >= 2)
        min_increasing_count: usize,
        /// Minimum total HFR increase (last - first in the increasing run) to fire
        min_total_increase: f64,
    },
    /// Humidity threshold - fire when humidity exceeds max_percent
    HumidityThreshold {
        /// Maximum humidity percentage before triggering (e.g., 85.0)
        max_percent: f64,
    },
    /// Plate-solve drift trigger. Fires when the most recent
    /// plate-solve reports an accumulated drift from the target exceeding
    /// `max_pixels`. The drift is computed by `TriggerState::calculate_drift_pixels`
    /// using the last plate-solve coordinates, the target coordinates, and the
    /// solver-reported pixel scale; both the RA and Dec axes are summed in
    /// quadrature so a small drift in either axis cannot mask a large drift
    /// in the other. Default standard recovery is `Recenter`.
    DriftLimit {
        /// Maximum drift in pixels before the trigger fires.
        max_pixels: f64,
    },
    /// cloud-motion-aware trigger.
    ///
    /// Fires when the live cloud-motion analyzer predicts that significant
    /// cloud cover will arrive at the user's location within `minutes_before`
    /// minutes AND the predicted coverage exceeds `coverage_threshold` percent.
    /// The novelty over the legacy `WeatherUnsafe` boolean is that this fires
    /// *before* clouds arrive, giving the recovery layer enough lead time to
    /// pause-and-track or slew to a clear gap rather than abort mid-exposure.
    ///
    /// The trigger is fed by Dart's `CloudMotionAnalyzer` (see
    /// `packages/skotiq_core/lib/src/services/weather/cloud_motion_analyzer.dart`)
    /// pushed via `SequenceExecutor::update_cloud_motion`. When the analyzer is
    /// unavailable (e.g. no radar fetch yet) the trigger stays quiescent —
    /// `state.predicted_cloud_arrival_minutes` is `None` and the evaluator
    /// returns false.
    CloudArrivingIn {
        /// Fire when arrival time is at or below this many minutes.
        minutes_before: f64,
        /// Only fire when predicted coverage exceeds this percentage (0-100).
        coverage_threshold: f64,
    },
    /// positive cloud-motion trigger.
    ///
    /// Fires when the analyzer predicts a clear opening (gap in the cloud
    /// field) within `minutes_before` minutes whose duration is at least
    /// `minimum_duration_secs`. Used in combination with
    /// `RecoveryAction::PauseAndWaitForClear` so a paused sequence resumes
    /// once the clear window is imminent.
    ///
    /// Edge-triggered: fires once when the predicted opening crosses the
    /// threshold; the cooldown prevents a noisy analyzer from re-firing the
    /// same opening over and over.
    CloudOpeningIn {
        /// Fire when the opening is within this many minutes.
        minutes_before: f64,
        /// Reject openings shorter than this (a 30-second hole in the clouds
        /// is not useful for imaging — the sequence would slew, settle, and
        /// expose into the next cloud cell).
        minimum_duration_secs: f64,
    },
    /// current cloud cover threshold.
    ///
    /// Fires when the live cloud cover (from `CloudMotionAnalyzer` or the
    /// Open-Meteo cloud-cover provider) exceeds `max_percent` for at least
    /// `duration_secs` consecutive seconds. The duration acts as a debounce
    /// so a single noisy reading does not force a recovery.
    CloudCoverThreshold {
        /// Maximum allowed cloud coverage percentage (0-100).
        max_percent: f64,
        /// Required duration (seconds) above the threshold before firing.
        /// Zero is allowed and means "fire immediately on the first sample".
        duration_secs: f64,
    },
    /// Science — transparency-adaptive trigger.
    ///
    /// Fires when the live sky transparency reading (pushed in via
    /// `SequenceExecutor::update_transparency` from the Dart science
    /// pipeline) drops below `below_threshold` (fraction of clear-sky
    /// reference; 1.0 = perfectly clear, 0.0 = totally opaque) for at
    /// least `duration_secs` consecutive seconds. The duration acts as
    /// a debounce so a brief gust of haze does not force a target swap.
    ///
    /// Paired with [`RecoveryAction::SwitchTargetOrFilter`] for the
    /// "swap from RGB faint target to Lum bright backup" workflow.
    TransparencyDropped {
        /// Trip threshold as a fraction of clear-sky reference (0.0..=1.0).
        /// A common operator default is 0.7 — "drop more than 30% from
        /// best".
        below_threshold: f64,
        /// Required duration (seconds) at or below the threshold before
        /// firing. Zero is allowed for tests; production sequences should
        /// use at least 30s to debounce single-frame haze samples.
        duration_secs: f64,
    },
}

fn default_consecutive_frames() -> u32 {
    1
}

/// Default rolling-window length (seconds) for guiding-RMS history retained
/// in `TriggerState::guiding_rms_history`.
pub fn default_guiding_rms_retention_secs() -> u64 {
    300
}

/// Default focus-drift window size (samples) for the standard `FocusDrift`
/// trigger. Named here so config loaders and the standard-trigger builder
/// share the same default.
pub fn default_focus_drift_window_size() -> usize {
    10
}

/// Default minimum-consecutive-increasing-frame count for the standard
/// `FocusDrift` trigger.
pub fn default_focus_drift_min_increasing_count() -> usize {
    5
}

/// Default minimum total HFR increase across the increasing run for the
/// standard `FocusDrift` trigger.
pub fn default_focus_drift_min_total_increase() -> f64 {
    0.5
}

/// Default cadence (frames between autofocus runs) used by
/// the standard `AutofocusInterval` trigger seeded by
/// `TriggerManager::create_standard_triggers`. 25 frames matches a typical
/// "autofocus every ~30 minutes" cadence for 60-90 s sub-exposures. Exposed
/// as a function so config loaders and the builder share the same default
/// — and so the value can be overridden in a downstream profile JSON via
/// the standard `#[serde(default = "...")]` pattern.
pub fn default_autofocus_interval_frames() -> u32 {
    25
}

/// Recovery action to take when a trigger fires or error occurs.
///
/// - `Dither(DitherConfig)` gives the standard `DitherInterval` trigger a real
///   action to run; without it the trigger silently drops into the catch-all
///   match arm.
/// - `CustomBranch` is retained for serialized on-disk compatibility with
///   stored sequences but is rejected as a configuration error at runtime
///   (the executor emits an error event and pauses the sequence) until a
///   child-node recovery branch is wired. Treating it as a no-op is a silent
///   drop — refusing it loudly is the policy.
/// - `Recenter` gives the `DriftLimit` trigger a non-destructive recovery
///   path: re-slew to the target and plate-solve instead of pausing the whole
///   sequence.
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub enum RecoveryAction {
    /// Continue execution (ignore error)
    #[default]
    Continue,
    /// Pause the sequence
    Pause,
    /// Run autofocus
    Autofocus,
    /// Skip to next target
    NextTarget,
    /// Retry the failed node
    Retry { max_attempts: u32 },
    /// Park and abort
    ParkAndAbort,
    /// Reserved variant — see the enum-level rustdoc. Stored sequences may
    /// still contain this value, so it must round-trip; the executor refuses
    /// it at runtime instead of silently treating it as a no-op.
    CustomBranch,
    /// Run a meridian flip with the flip trigger's config. A saved sequence
    /// may still carry a config here; it is read and ignored.
    MeridianFlip {},
    /// Run a dither using the supplied config. Used by the standard
    /// `DitherInterval` trigger so periodic dithering is honored even when
    /// no explicit Dither instruction node is in the sequence.
    Dither(DitherConfig),
    /// Re-slew to the target and plate-solve. Used by the `DriftLimit` trigger
    /// when accumulated drift exceeds the configured pixel
    /// budget — a recenter is the lowest-risk recovery (no flip, no abort).
    Recenter,
    /// pause the sequence and wait for a cloud-opening
    /// trigger (or operator) to resume. Distinct from generic `Pause` because
    /// the cloud-aware recovery layer keeps polling the analyzer in the
    /// background; when `CloudOpeningIn` fires the executor auto-resumes.
    /// Mounted with `RecoveryCause::WeatherUnsafe` so the Recovery
    /// Mode banner / audible alert fires as well.
    PauseAndWaitForClear,
    /// re-slew to a target in a clear sky direction.
    ///
    /// Uses `ExecutionContext::predicted_clear_sky_direction` (populated by
    /// the most recent `UpdateCloudMotion` command) to choose a (alt, az)
    /// destination. Falls back to `PauseAndWaitForClear` when no clear
    /// direction is reported, rather than silently ignoring the request.
    SlewToGapAndContinue,
    /// Transparency-adaptive sequence swap, paired with
    /// [`TriggerType::TransparencyDropped`]. The runtime reads
    /// `SkyFeed::transparency_backup` (populated by the Dart layer
    /// at sequence start) and:
    ///   1. If a `backup_filter` is set, issues a single ChangeFilter to
    ///      that filter (the user typically picks Lum/Clear here because
    ///      those bands tolerate haze better than narrowband).
    ///   2. If a `backup_target_id` is set, requests a `skip_to_node` to
    ///      that node id so the executor jumps to a brighter backup
    ///      target's subtree.
    ///   3. If BOTH are set, the filter swap is applied to the new
    ///      target after the skip.
    ///   4. If NEITHER is set (no operator-configured fallback), the
    ///      action falls back to `PauseAndWaitForClear` rather than
    ///      silently no-oping.
    SwitchTargetOrFilter,
    /// Tell the operator and keep imaging. On a trigger: once per episode (a
    /// TriggerFired with action `Notify` and a Warning), then nothing more
    /// until the trigger has been quiet for its cooldown and a minute. On a
    /// Recovery node whose steps keep failing: the node reports Success after
    /// its retries and the operator gets a "Problem noticed — the run
    /// continues" notice. What the node editor gives a quality trigger (HFR,
    /// focus drift, guiding RMS, drift, transparency) — owner decision
    /// 2026-10-06: only a risk to the hardware stops a run by itself.
    Notify,
}

#[cfg(test)]
mod recovery_action_serde_tests {
    use super::RecoveryAction;
    use crate::NodeType;

    /// A Recovery node saved before the flip action lost its config copy
    /// carries the config twice: in its trigger and in its action. It still
    /// loads, and the flip runs on the trigger's copy.
    #[test]
    fn a_saved_recovery_node_with_both_flip_configs_still_reads() {
        let config = r#"{
                "trigger_method": "MinutesPastMeridian",
                "minutes_past_meridian": 12.0,
                "minutes_before_limit": 10.0,
                "hour_angle_threshold": 0.5,
                "tracking_limit_wait_minutes": 0.0,
                "pause_before_meridian_minutes": 0.0,
                "tracking_limit_policy": "FlipEarly",
                "pause_guiding": true,
                "auto_center": false,
                "refocus_after": true,
                "settle_time": 15.0,
                "resume_guiding": true,
                "max_retries": 2,
                "retry_delays_secs": [30.0, 60.0],
                "failure_action": "AbortAndPark",
                "min_post_flip_altitude_deg": 15.0,
                "flip_coordinate_tolerance_deg": 1.0,
                "safety_action_retry_count": 3,
                "safety_action_retry_delay_secs": 5.0,
                "guider_settle_pixels": 1.5,
                "guider_settle_time": 10.0,
                "guider_settle_timeout": 60.0,
                "max_post_settle_rms_pixels": 2.0
            }"#;
        let json = format!(
            r#"{{
            "type": "Recovery",
            "trigger": {{ "MeridianFlip": {{ "config": {config} }} }},
            "recovery_action": {{ "MeridianFlip": {config} }},
            "max_retries": 3
        }}"#
        );
        let node: NodeType = serde_json::from_str(&json).expect("a saved flip Recovery node");
        let NodeType::Recovery(recovery) = node else {
            panic!("expected a Recovery node");
        };
        assert!(matches!(
            recovery.recovery_action,
            RecoveryAction::MeridianFlip {}
        ));
        let mut manager = crate::triggers::TriggerManager::new();
        manager.add_trigger(crate::triggers::Trigger::new(
            "saved",
            "Saved flip",
            recovery.trigger.expect("a flip trigger"),
            recovery.recovery_action,
        ));
        let flip = manager.flip_config_for("saved");
        assert!((flip.minutes_past_meridian - 12.0).abs() < 1e-9);
        assert!(!flip.auto_center);
        assert!(flip.refocus_after);
        assert_eq!(flip.max_retries, 2);
        assert_eq!(flip.failure_action, crate::FlipFailureAction::AbortAndPark);

        let written = serde_json::to_value(RecoveryAction::MeridianFlip {}).unwrap();
        assert_eq!(written, serde_json::json!({ "MeridianFlip": {} }));
    }

    /// `RecoveryAction::Retry` is a STRUCT variant `Retry { max_attempts }`, so
    /// serde's externally-tagged default requires the object form
    /// `{"Retry": {"max_attempts": N}}`. The Dart serializer
    /// (`sequence_serializer.dart` `_recoveryActionToRust`) emits this
    /// shape. This test pins the exact node-level JSON the bridge's
    /// `api_sequencer_load_json` reads for
    /// a Recovery node whose action is Retry, so a regression that reverts to a
    /// bare `"Retry"` string fails here instead of silently aborting the whole
    /// sequence load with InvalidInput.
    #[test]
    fn recovery_node_with_retry_struct_variant_deserializes() {
        // Mirrors the Dart `_nodeToConfig` Recovery case: internally `type`-
        // tagged NodeType plus flattened RecoveryConfig fields.
        let json = r#"{
            "type": "Recovery",
            "trigger": null,
            "recovery_action": { "Retry": { "max_attempts": 5 } },
            "max_retries": 5
        }"#;

        let node: NodeType = serde_json::from_str(json)
            .expect("Recovery node with struct-variant Retry must deserialize");

        match node {
            NodeType::Recovery(cfg) => match cfg.recovery_action {
                RecoveryAction::Retry { max_attempts } => {
                    assert_eq!(max_attempts, 5, "max_attempts must round-trip");
                }
                other => panic!("expected RecoveryAction::Retry, got {other:?}"),
            },
            other => panic!("expected NodeType::Recovery, got {other:?}"),
        }
    }

    /// A bare `"Retry"` string is rejected by serde
    /// for a struct variant. If this ever starts succeeding, serde's
    /// representation of `RecoveryAction` changed and the Dart serializer must
    /// be revisited.
    #[test]
    fn bare_retry_string_is_rejected() {
        let json = r#"{
            "type": "Recovery",
            "trigger": null,
            "recovery_action": "Retry",
            "max_retries": 3
        }"#;

        let result: Result<NodeType, _> = serde_json::from_str(json);
        assert!(
            result.is_err(),
            "bare-string \"Retry\" must NOT deserialize into the struct variant"
        );
    }

    /// Unit variants use the bare-string form; this pins the common path.
    #[test]
    fn unit_variant_recovery_action_still_deserializes() {
        let json = r#"{
            "type": "Recovery",
            "trigger": null,
            "recovery_action": "Continue",
            "max_retries": 3
        }"#;

        let node: NodeType = serde_json::from_str(json)
            .expect("Recovery node with unit-variant action must deserialize");
        match node {
            NodeType::Recovery(cfg) => {
                assert!(matches!(cfg.recovery_action, RecoveryAction::Continue));
            }
            other => panic!("expected NodeType::Recovery, got {other:?}"),
        }
    }

    /// A Take Exposures step names its frame type in the IMAGETYP spelling;
    /// a step without one, or with another spelling, is refused.
    #[test]
    fn exposure_frame_type_is_required_and_round_trips() {
        let without = r#"{
            "type": "TakeExposure",
            "duration_secs": 60.0,
            "count": 5,
            "filter": null,
            "gain": null,
            "offset": null,
            "binning": "One",
            "dither_every": null,
            "save_to": null
        }"#;
        assert!(serde_json::from_str::<NodeType>(without).is_err());
        assert!(serde_json::from_str::<NodeType>(&without.replace(
            "\"save_to\": null",
            "\"save_to\": null, \"frame_type\": \"dark\""
        ))
        .is_err());

        let dark = r#"{
            "type": "TakeExposure",
            "duration_secs": 30.0,
            "count": 20,
            "filter": null,
            "gain": null,
            "offset": null,
            "binning": "One",
            "dither_every": 3,
            "save_to": null,
            "frame_type": "Dark"
        }"#;
        let node: NodeType = serde_json::from_str(dark)
            .expect("TakeExposure with explicit frame_type must deserialize");
        match node {
            NodeType::TakeExposure(cfg) => assert_eq!(cfg.frame_type, crate::FrameType::Dark),
            other => panic!("expected NodeType::TakeExposure, got {other:?}"),
        }
    }
}
