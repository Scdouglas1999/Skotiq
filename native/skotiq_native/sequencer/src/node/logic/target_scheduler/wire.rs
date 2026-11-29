use serde::{Deserialize, Serialize};

/// How the scheduler should drive multi-filter cycling within a
/// single dispatch on a target whose subtree contains a
/// [`SmartExposureConfig`](crate::SmartExposureConfig) (typical for mosaic
/// panels with LRGB / SHO plans).
///
/// Under `SingleFilter` the scheduler picks a target, executes its subtree, and
/// the SmartExposure node inside that subtree uses whatever `rotate_filters` /
/// `batch_size` it was authored with. In the mosaic + scheduler composition
/// that gives one panel one filter burst per dispatch — a 4-panel LRGB mosaic
/// of 50/50/50/50 frames needs 200 separate scheduler ticks instead of
/// interleaving filters within the panel visit, wasting meridian-flip headroom
/// and producing uneven coverage.
///
/// `RoundRobin { frames_per_burst }` overrides each `SmartExposure` node in
/// the picked subtree for the duration of that dispatch: the rotation flag is
/// forced on and the per-visit batch size is set to `frames_per_burst`. The
/// override is installed on `ExecutionContext` immediately before the picked
/// child executes and cleared on return, so it does NOT leak into sibling
/// dispatches and does NOT mutate the saved sequence definition on disk.
///
/// The default is `SingleFilter`, and the field is `#[serde(default)]` so
/// existing sequence JSON deserialises unchanged.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Default)]
#[serde(tag = "mode", rename_all = "snake_case")]
pub enum FilterCycleMode {
    /// The historical behaviour — the scheduler does NOT override the picked
    /// subtree's SmartExposure config. Whatever the node was authored with
    /// (`rotate_filters` / `batch_size`) wins, and a single dispatch typically
    /// produces a burst of one filter.
    #[default]
    SingleFilter,
    /// Force each `SmartExposure` node in the picked subtree to rotate
    /// across all filters with `batch_size = frames_per_burst`. The dispatch
    /// continues until either: (a) every plan in that SmartExposure node is
    /// exhausted, (b) the SmartExposure node's own `integration_budget_secs`
    /// (if set) fires, or (c) the scheduler's recompute cadence yields the
    /// dispatch back so the surrounding loop can re-rank targets.
    RoundRobin {
        /// Frames per filter visit before rotating. Must be >= 1 — values of
        /// 0 are clamped to 1 by [`FilterCycleMode::frames_per_burst_clamped`]
        /// because rotating after zero frames is a no-op infinite loop.
        frames_per_burst: u32,
    },
}

impl FilterCycleMode {
    /// True when the mode is anything other than `SingleFilter`. The
    /// dispatch path skips its subtree-walk entirely when this returns false.
    pub fn is_active(&self) -> bool {
        !matches!(self, FilterCycleMode::SingleFilter)
    }

    /// Clamp `frames_per_burst` to the legal `>= 1` band. SingleFilter
    /// returns `None` (no override applies).
    pub fn frames_per_burst_clamped(&self) -> Option<u32> {
        match self {
            FilterCycleMode::SingleFilter => None,
            FilterCycleMode::RoundRobin { frames_per_burst } => Some((*frames_per_burst).max(1)),
        }
    }
}

/// Configuration for the
/// [`NodeType::TargetScheduler`](crate::NodeType::TargetScheduler) container
/// node.
///
/// Mirrors the Dart-side `TargetSchedulerNode` config. Default values are
/// `0.25 / 0.25 / 0.20 / 0.15 / 0.15` weights, 30-point minimum
/// score, no automatic recompute mid-target, and the "finish the current loop
/// iteration before switching" guard turned on so a partially-finished
/// exposure burst is not abandoned mid-frame.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TargetSchedulerConfig {
    /// Per-axis weights passed through to the scheduling::scoring layer.
    #[serde(default = "default_scheduler_altitude_weight")]
    pub altitude_weight: f64,
    #[serde(default = "default_scheduler_moon_distance_weight")]
    pub moon_distance_weight: f64,
    #[serde(default = "default_scheduler_transit_proximity_weight")]
    pub transit_proximity_weight: f64,
    #[serde(default = "default_scheduler_darkness_weight")]
    pub darkness_weight: f64,
    #[serde(default = "default_scheduler_airmass_weight")]
    pub airmass_weight: f64,
    /// Minimum total score (0..=100) below which the scheduler treats every
    /// target as unrunnable. When no child clears the floor the node returns
    /// `Skipped`.
    #[serde(default = "default_scheduler_min_score_to_run")]
    pub min_score_to_run: f64,
    /// Recompute the schedule every N exposures completed inside the
    /// currently-running target's subtree. `0` means "only re-decide when the
    /// current target finishes" (boundary-only mode).
    #[serde(default)]
    pub recompute_every_n_exposures: u32,
    /// Once a target's subtree starts, finish its current `Loop` iteration
    /// before switching even if a recompute would otherwise pick someone else.
    /// Prevents abandoning a partially-completed exposure burst.
    #[serde(default = "default_scheduler_finish_iteration_on_switch")]
    pub finish_iteration_on_switch: bool,

    /// Optional HARD moon-avoidance gate in degrees. When set, the scheduler
    /// marks any target within this angular separation of an up, at-least-10%
    /// illuminated moon as not-runnable (with a skip reason), regardless of its
    /// score — matching NINA/Ekos moon avoidance. `None` (default) keeps only
    /// the existing soft moon-distance score.
    #[serde(default)]
    pub min_moon_separation_deg: Option<f64>,

    // Sky-conditions-aware adaptive target swap.
    //
    // When `swap_on_conditions_below` is `Some(threshold)`, the scheduler
    // consults `crate::scheduling::adaptive_swap::pick_target_for_conditions`
    // at every decision point. If the live composite ConditionsScore is at
    // or below the threshold AND the currently-running target's
    // brightness_tier_hint no longer accepts the score, the scheduler swaps
    // to the highest-scoring brighter backup. `None` => adaptive swap is
    // disabled (the ordinary ranking runs unchanged).
    /// Conditions-score floor below which adaptive swap engages. `None`
    /// disables the feature for this scheduler instance.
    #[serde(default)]
    pub swap_on_conditions_below: Option<f64>,

    /// Minimum seconds between consecutive adaptive swaps. Stops the
    /// scheduler from thrashing between targets when conditions hover
    /// around the threshold. Default 180s (3 minutes).
    #[serde(default = "default_scheduler_swap_hysteresis_secs")]
    pub swap_hysteresis_secs: f64,

    /// Tier preferences (per-tier conditions-score floors). Defaults
    /// are faint ≥ 70, medium ≥ 50, bright ≥ 30.
    #[serde(default)]
    pub brightness_tier_preferences: crate::scheduling::BrightnessTierPreferences,

    /// Score readings older than this are treated as "telemetry missing"
    /// and the scheduler falls back to the ordinary ranking. Default 300s.
    #[serde(default = "default_scheduler_max_score_age_secs")]
    pub max_conditions_score_age_secs: i64,

    /// multi-filter cycle mode for SmartExposure-bearing
    /// children. `SingleFilter` (the default) preserves the historical
    /// "one filter per dispatch" behaviour; `RoundRobin { frames_per_burst }`
    /// overrides each `SmartExposure` in the picked subtree to rotate
    /// across all filters with the given batch size, so a mosaic panel
    /// visit produces an LRGB cycle within one dispatch instead of one
    /// dispatch per (panel, filter) pair.
    #[serde(default)]
    pub filter_cycle_mode: FilterCycleMode,

    /// Optional per-azimuth horizon mask (local obstructions: trees,
    /// buildings, roof lines). When present, the scheduler marks any
    /// target whose current altitude sits below the horizon's
    /// min-altitude at the target's current azimuth as not-runnable
    /// (with a skip reason naming the azimuth) — the Rust mirror of the
    /// Dart `HorizonProfile.minAltitudeAt(az)` constraint. `None`
    /// (default) keeps the flat-floor-only behaviour. Matches
    /// NINA/SGP/Ekos horizon profiles. Wire format matches the Dart
    /// `HorizonProfile` samples (`{"samples":[{"az":..,"alt":..}]}`).
    #[serde(default)]
    pub horizon_profile: Option<crate::scheduling::HorizonProfile>,
}

impl Default for TargetSchedulerConfig {
    fn default() -> Self {
        Self {
            altitude_weight: default_scheduler_altitude_weight(),
            moon_distance_weight: default_scheduler_moon_distance_weight(),
            transit_proximity_weight: default_scheduler_transit_proximity_weight(),
            darkness_weight: default_scheduler_darkness_weight(),
            airmass_weight: default_scheduler_airmass_weight(),
            min_score_to_run: default_scheduler_min_score_to_run(),
            // Sane self-driving default (matches the Dart node default): re-rank
            // every 5 exposures so the scheduler adapts over the night instead
            // of picking a target once and never reconsidering.
            recompute_every_n_exposures: 5,
            finish_iteration_on_switch: default_scheduler_finish_iteration_on_switch(),
            min_moon_separation_deg: None,
            swap_on_conditions_below: None,
            swap_hysteresis_secs: default_scheduler_swap_hysteresis_secs(),
            brightness_tier_preferences: crate::scheduling::BrightnessTierPreferences::default(),
            max_conditions_score_age_secs: default_scheduler_max_score_age_secs(),
            filter_cycle_mode: FilterCycleMode::default(),
            horizon_profile: None,
        }
    }
}

impl TargetSchedulerConfig {
    /// Construct a `ScoringWeights` view for the scheduling layer.
    pub fn weights(&self) -> crate::scheduling::ScoringWeights {
        crate::scheduling::ScoringWeights {
            altitude_weight: self.altitude_weight,
            moon_distance_weight: self.moon_distance_weight,
            transit_proximity_weight: self.transit_proximity_weight,
            darkness_weight: self.darkness_weight,
            airmass_weight: self.airmass_weight,
            min_moon_separation_deg: self.min_moon_separation_deg,
        }
    }

    /// True when the weights sum to ~1.0 (validator warning rule). Returns
    /// `true` for sums in `[0.95, 1.05]` to leave headroom for floating-point
    /// rounding from UI sliders.
    pub fn weights_normalised(&self) -> bool {
        let sum = self.weights().sum();
        (0.95..=1.05).contains(&sum)
    }
}

fn default_scheduler_altitude_weight() -> f64 {
    crate::scheduling::ScoringWeights::default().altitude_weight
}

fn default_scheduler_moon_distance_weight() -> f64 {
    crate::scheduling::ScoringWeights::default().moon_distance_weight
}

fn default_scheduler_transit_proximity_weight() -> f64 {
    crate::scheduling::ScoringWeights::default().transit_proximity_weight
}

fn default_scheduler_darkness_weight() -> f64 {
    crate::scheduling::ScoringWeights::default().darkness_weight
}

fn default_scheduler_airmass_weight() -> f64 {
    crate::scheduling::ScoringWeights::default().airmass_weight
}

fn default_scheduler_min_score_to_run() -> f64 {
    30.0
}

fn default_scheduler_finish_iteration_on_switch() -> bool {
    true
}

fn default_scheduler_swap_hysteresis_secs() -> f64 {
    180.0
}

fn default_scheduler_max_score_age_secs() -> i64 {
    300
}
