use crate::Binning;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AutofocusFilterConfig {
    /// Exposure override when this imaging filter is active.
    #[serde(default)]
    pub af_exposure_time: Option<f64>,
    /// Autofocus filter override when this imaging filter is active.
    #[serde(default)]
    pub af_filter_name: Option<String>,
    #[serde(default)]
    pub binning: Binning,
    #[serde(default)]
    pub gain: Option<i32>,
    #[serde(default)]
    pub offset: Option<i32>,
}

impl Default for AutofocusFilterConfig {
    fn default() -> Self {
        Self {
            af_exposure_time: None,
            af_filter_name: None,
            binning: Binning::One,
            gain: None,
            offset: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AutofocusConfig {
    #[serde(default)]
    pub method: AutofocusMethod,
    #[serde(default = "default_af_step_size")]
    pub step_size: i32,
    #[serde(default = "default_af_steps_out")]
    pub steps_out: u32,
    #[serde(default = "default_af_exposure_duration")]
    pub exposure_duration: f64,
    #[serde(default)]
    pub filter: Option<String>,
    /// Runtime overrides keyed by the imaging filter active when AF begins.
    #[serde(default)]
    pub filter_settings: std::collections::HashMap<String, AutofocusFilterConfig>,
    /// The gain autofocus frames are taken at. `None` takes the profile's
    /// default gain.
    #[serde(default)]
    pub gain: Option<i32>,
    /// The offset autofocus frames are taken at. `None` takes the profile's
    /// default offset.
    #[serde(default)]
    pub offset: Option<i32>,
    #[serde(default)]
    pub binning: Binning,
    /// Backlash compensation in focuser steps, as the OPERATOR entered it.
    /// Zero means they have not entered one.
    #[serde(default = "default_af_backlash_compensation")]
    pub backlash_compensation: i32,
    /// Backlash this app measured on the focuser this run is about to drive,
    /// from a stored per-focuser calibration. `None` when that focuser has
    /// never been calibrated.
    ///
    /// This never overrides [`AutofocusConfig::backlash_compensation`]: a
    /// figure the operator typed outranks one we measured. It only sizes the
    /// final run-up when they have left theirs at the shipped 0, which is the
    /// case this exists for.
    #[serde(default)]
    pub measured_backlash_in: Option<i32>,
    /// Sigma threshold for autofocus outlier rejection. Use 0 to disable.
    #[serde(default = "default_af_outlier_rejection_sigma")]
    pub outlier_rejection_sigma: f64,
    /// Maximum duration in seconds before the autofocus run is aborted.
    /// Default 600s (10 minutes).
    #[serde(default = "default_af_max_duration")]
    pub max_duration_secs: f64,
    /// Minimum number of stars per V-curve frame for the result to count as
    /// a valid sample. Frames with fewer stars are rejected;
    /// if more than half the frames are rejected the autofocus run fails.
    /// Default 10 — matches the previous hardcoded `MIN_STAR_COUNT` constant.
    #[serde(default = "default_af_min_star_count")]
    pub min_star_count: u32,
    /// Full-sweep attempts before reporting failure.
    #[serde(default = "default_af_number_of_attempts")]
    pub number_of_attempts: u32,
    /// Frames measured and median-combined at each focus position.
    #[serde(default = "default_af_exposures_per_point")]
    pub exposures_per_point: u32,
    /// Minimum acceptable curve-fit R².
    #[serde(default = "default_af_r_squared_threshold")]
    pub r_squared_threshold: f64,
    /// Central image fraction retained for star measurement (0, 1].
    #[serde(default = "default_af_outer_crop_ratio")]
    pub outer_crop_ratio: f64,
    /// Central image fraction excluded from star measurement [0, outer).
    #[serde(default)]
    pub inner_crop_ratio: f64,
    /// Brightest stars used for HFR; zero means all eligible stars. On by
    /// default (10): see [`default_af_use_brightest_n_stars`].
    #[serde(default = "default_af_use_brightest_n_stars")]
    pub use_brightest_n_stars: u32,
    /// Extra mechanical settle after the driver first reports idle.
    #[serde(default = "default_af_focuser_settle_time_ms")]
    pub focuser_settle_time_ms: u64,
    /// Outward-direction backlash compensation in focuser steps.
    #[serde(default)]
    pub backlash_out_compensation: i32,
    /// Pause an active guider for the complete filter-switch + focus run.
    #[serde(default)]
    pub disable_guiding_during_af: bool,
    /// How far above the reference HFR the frames may sit, as a multiple, and
    /// still be called usable after autofocus has failed.
    ///
    /// A failed autofocus never parks the mount or ends the run (owner decision
    /// 2026-10-06: "Failed AF should never park the rig, just notify the
    /// user"). The focuser goes back to where it started, the operator is
    /// notified, and imaging carries on at that focus. This ratio only decides
    /// what the notice says: at 1.6, a run whose reference HFR is 2.5 is told
    /// its frames at 3.8 (1.52x) are slightly soft, and at 10 (4x) that they
    /// are past the limit and focus needs checking. It is a ratio rather than
    /// an absolute HFR because the same number means different things at
    /// different focal lengths and pixel scales.
    ///
    /// Autofocus also borrows it as the landing tolerance (see
    /// `instructions::autofocus`), falling back to the shipped ratio when it is
    /// at or below 1.
    ///
    /// A profile saved before the decision may still carry a `failure_action`
    /// key next to this one (`AbortAndPark` or `PauseAndAlert`). Unknown keys
    /// are ignored when the config is read, so that stored value has nothing
    /// left to select.
    #[serde(default = "default_af_failure_hfr_tolerance_ratio")]
    pub failure_hfr_tolerance_ratio: f64,
}

pub(crate) fn default_af_failure_hfr_tolerance_ratio() -> f64 {
    1.6
}

fn default_af_max_duration() -> f64 {
    600.0
}

fn default_af_step_size() -> i32 {
    100
}

fn default_af_steps_out() -> u32 {
    7
}

fn default_af_exposure_duration() -> f64 {
    3.0
}

/// Backlash is a property of the operator's focuser, not something this
/// app can know. Shipping a guess moves their drawtube by that guess on the
/// first autofocus; zero means the compensation stays off until it is
/// measured and entered.
fn default_af_backlash_compensation() -> i32 {
    0
}

pub(crate) fn default_af_outlier_rejection_sigma() -> f64 {
    3.0
}

pub(crate) fn default_af_min_star_count() -> u32 {
    10
}

fn default_af_number_of_attempts() -> u32 {
    // Two sweeps, not one. A single failed sweep is weak evidence — the
    // common causes (a passing cloud, a gust, a sparse field) are transient
    // and a second sweep usually succeeds before the operator is told that
    // autofocus failed.
    2
}

fn default_af_exposures_per_point() -> u32 {
    1
}

fn default_af_r_squared_threshold() -> f64 {
    0.7
}

/// Star selection on, measuring the brightest 10 stars. Counting every
/// detection lets faint, noisy sources dominate the mean: an in-focus frame of
/// 2.12 px by an independent PSF fit reads 13.8 px over every star and 3.2 px
/// over its brightest 10. A stored value, zero included, still wins.
pub(crate) fn default_af_use_brightest_n_stars() -> u32 {
    10
}

pub(crate) fn default_af_outer_crop_ratio() -> f64 {
    1.0
}

pub(crate) fn default_af_focuser_settle_time_ms() -> u64 {
    500
}

impl AutofocusConfig {
    /// Points in one sweep: `steps_out` either side of its center, and the
    /// center.
    pub fn sweep_point_count(&self) -> u32 {
        self.steps_out.saturating_mul(2).saturating_add(1)
    }
}

impl Default for AutofocusConfig {
    fn default() -> Self {
        Self {
            method: AutofocusMethod::VCurve,
            step_size: default_af_step_size(),
            steps_out: default_af_steps_out(),
            exposure_duration: default_af_exposure_duration(),
            filter: None,
            filter_settings: std::collections::HashMap::new(),
            gain: None,
            offset: None,
            binning: Binning::One,
            backlash_compensation: default_af_backlash_compensation(),
            measured_backlash_in: None,
            outlier_rejection_sigma: default_af_outlier_rejection_sigma(),
            max_duration_secs: default_af_max_duration(),
            min_star_count: default_af_min_star_count(),
            number_of_attempts: default_af_number_of_attempts(),
            exposures_per_point: default_af_exposures_per_point(),
            r_squared_threshold: default_af_r_squared_threshold(),
            outer_crop_ratio: default_af_outer_crop_ratio(),
            inner_crop_ratio: 0.0,
            use_brightest_n_stars: default_af_use_brightest_n_stars(),
            focuser_settle_time_ms: default_af_focuser_settle_time_ms(),
            backlash_out_compensation: 0,
            disable_guiding_during_af: false,
            failure_hfr_tolerance_ratio: default_af_failure_hfr_tolerance_ratio(),
        }
    }
}

impl From<&AutofocusConfig> for crate::autofocus::AutofocusConfig {
    fn from(config: &AutofocusConfig) -> Self {
        Self {
            method: config.method.into(),
            step_size: config.step_size,
            steps_out: config.steps_out,
            exposure_duration: config.exposure_duration,
            backlash_compensation: config.backlash_compensation,
            backlash_out_compensation: config.backlash_out_compensation,
            outlier_rejection_sigma: config.outlier_rejection_sigma,
            max_duration_secs: config.max_duration_secs,
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
pub enum AutofocusMethod {
    #[default]
    VCurve,
    Quadratic,
    Hyperbolic,
}

/// The wire enum and the curve-fitting engine's enum are deliberately
/// separate types — one is a serde contract with Dart, the other is internal
/// to [`crate::autofocus`] — so the crossing is spelled out once, here.
impl From<AutofocusMethod> for crate::autofocus::AutofocusMethod {
    fn from(method: AutofocusMethod) -> Self {
        match method {
            AutofocusMethod::VCurve => Self::VCurve,
            AutofocusMethod::Quadratic => Self::Quadratic,
            AutofocusMethod::Hyperbolic => Self::Hyperbolic,
        }
    }
}
