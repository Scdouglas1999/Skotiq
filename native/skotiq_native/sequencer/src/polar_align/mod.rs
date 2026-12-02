//! Three-point polar alignment (TPPA): the one run behind the Polar
//! Alignment screen and the PolarAlignment sequence node.
//!
//! The run ([`perform_polar_alignment`]) optionally slews to the pole region,
//! captures and solves three frames separated by an RA rotation, fits the
//! mount's axis, then reports the live (Δaz, Δalt) error while the operator
//! turns the bolts. It is a [`crate::wizard::Wizard`] (slew, three points,
//! adjustment), so a checkpoint sink can resume it at the next point.

mod math;
mod motion;
mod preview;
mod run;
mod solve;
#[cfg(test)]
mod tests;

pub use math::{
    calculate_alignment_error_arcmin, fit_mount_axis, fit_rotation_axis,
    fit_rotation_axis_with_dec_moves, rotate_axis_by_attitude_change, up_position_angle_deg,
    AlignmentPoint, CameraAttitude, MountAxisFit, RotationAxisFit,
};
pub use motion::{
    normalize_hour_angle, pole_region_target, rotate_for_next_point, rotation_step_target,
    slew_to_pole_region, step_crosses_meridian, SlewOutcome, POLE_REGION_MERIDIAN_MARGIN_HOURS,
    POLE_REGION_OFFSET_DEG, POLE_SLEW_SETTLE_SECS, POLE_SLEW_TIMEOUT_SECS,
};
pub(crate) use preview::FramePreview;
pub use run::{manual_rotation_done, perform_polar_alignment};
pub use solve::{
    adjustment_binning, adjustment_solve_hint, polar_solve_downsample, polar_solve_hint_from_mount,
    ADJUSTMENT_SOLVE_SEARCH_RADIUS_DEG, ASTAP_MAX_SEARCH_RADIUS_DEG,
    DEFAULT_POLAR_SOLVE_TIMEOUT_SECS, POLAR_SOLVE_SEARCH_RADIUS_DEG,
};

/// The middle of an exposure of `exposure_secs` started at `started`: the
/// instant a polar-alignment frame's solve describes.
pub fn polar_mid_exposure(
    started: chrono::DateTime<chrono::Utc>,
    exposure_secs: f64,
) -> chrono::DateTime<chrono::Utc> {
    let half_us = (exposure_secs.max(0.0) * 500_000.0).round() as i64;
    started + chrono::Duration::microseconds(half_us)
}

/// Image data for polar alignment UI display.
#[derive(Debug, Clone)]
pub struct PolarAlignmentImageData {
    pub image_data: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub solved_ra: Option<f64>,
    pub solved_dec: Option<f64>,
    /// Current measurement point (1-3) or 0 for adjustment phase.
    pub point: i32,
    /// Phase: "measuring" or "adjusting".
    pub phase: String,
}

/// What a polar alignment run is doing, as its status names it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum PolarAlignStep {
    /// Slewing to the pole region before the first point.
    SlewToPole,
    /// Exposing a measurement point.
    Capture,
    /// Plate solving a measurement point.
    Solve,
    /// The mount turning in RA from the status's point to the next one.
    Rotate,
    /// Waiting for the operator to turn the mount from the status's point to
    /// the next one.
    RotateByHand,
    /// Fitting the axis from the three points.
    Calculate,
    /// The adjustment loop, or an all-sky alignment's measurements.
    Adjust,
    Complete,
    Stopped,
    Failed,
}

impl PolarAlignStep {
    /// The phase the app shows for this step.
    pub fn phase(self) -> &'static str {
        match self {
            Self::SlewToPole | Self::Capture | Self::Solve | Self::Rotate | Self::RotateByHand => {
                "measuring"
            }
            Self::Calculate | Self::Adjust => "adjusting",
            Self::Complete => "complete",
            Self::Stopped => "idle",
            Self::Failed => "error",
        }
    }
}

/// What the rig is doing for a polar alignment run at a status.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum PolarAlignActivity {
    /// The camera is exposing a frame.
    Exposing,
    /// The exposure time has passed and the frame has not arrived: the camera
    /// is reading it out and sending it.
    Downloading,
    /// The plate solver is solving a frame.
    Solving,
    /// The mount is slewing.
    Slewing,
    /// The run waits while the operator turns the mount by hand.
    RotatingByHand,
    /// The run fits the mount's axis from the three points.
    Calculating,
    /// A frame failed; the next one starts after a pause.
    Retrying,
}

/// One status line of a polar alignment run.
#[derive(Debug, Clone, PartialEq)]
pub struct PolarAlignStatus {
    pub step: PolarAlignStep,
    /// The measurement point the step is at (1-3), 0 before the first and in
    /// the adjustment loop.
    pub point: i32,
    pub text: String,
    /// The mount may still be moving after the run ended (a refused stop).
    pub warning: bool,
    /// What the rig is doing; `None` for a status that only reports.
    pub activity: Option<PolarAlignActivity>,
    /// When the activity began.
    pub since: chrono::DateTime<chrono::Utc>,
    /// How long the activity is meant to take: the exposure, the hand
    /// rotation's wait, the pause before a retry.
    pub duration_secs: Option<f64>,
    /// The plate solver a solve runs.
    pub solver: Option<String>,
    /// The adjustment frame the status is about, from 1; 0 while measuring.
    pub iteration: u32,
    /// When the last adjustment frame solved.
    pub last_solved: Option<chrono::DateTime<chrono::Utc>>,
}

impl PolarAlignStatus {
    pub fn new(step: PolarAlignStep, point: i32, text: impl Into<String>) -> Self {
        Self {
            step,
            point,
            text: text.into(),
            warning: false,
            activity: None,
            since: chrono::Utc::now(),
            duration_secs: None,
            solver: None,
            iteration: 0,
            last_solved: None,
        }
    }
}

/// Where a polar alignment run sends its status lines and previews.
pub trait PolarAlignReport: Send + Sync {
    fn status(&self, status: PolarAlignStatus);
    fn image(&self, image: PolarAlignmentImageData);
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct PolarAlignConfig {
    pub step_size: f64,
    pub exposure_time: f64,
    pub solve_timeout: f64,
    pub manual_rotation: bool,
    pub rotate_east: bool,
    pub gain: Option<i32>,
    pub offset: Option<i32>,
    pub binning: Option<i32>,
    // These three were added after the original config shape shipped, so
    // sequence JSON authored before the serializer emitted them (or by an
    // older client) must still deserialize — without the defaults a single
    // Polar Alignment node hard-failed the WHOLE sequence load with
    // "missing field `start_from_current`". Defaults mirror `Default`.
    #[serde(default = "default_start_from_current")]
    pub start_from_current: bool,
    #[serde(default = "default_is_north")]
    pub is_north: bool,
    /// Auto-complete threshold in arcseconds (default 30").
    #[serde(default = "default_auto_complete_threshold")]
    pub auto_complete_threshold: f64,
}

fn default_start_from_current() -> bool {
    true
}

fn default_is_north() -> bool {
    true
}

fn default_auto_complete_threshold() -> f64 {
    30.0
}

impl Default for PolarAlignConfig {
    fn default() -> Self {
        Self {
            step_size: 15.0,
            exposure_time: 5.0,
            solve_timeout: 30.0,
            manual_rotation: false,
            rotate_east: true,
            gain: None,
            offset: None,
            binning: Some(2),
            start_from_current: true,
            is_north: true,
            auto_complete_threshold: 30.0,
        }
    }
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct PolarAlignResult {
    pub azimuth_error: f64,
    pub altitude_error: f64,
    pub total_error: f64,
    pub current_ra: f64,
    pub current_dec: f64,
    pub target_ra: f64,
    pub target_dec: f64,
}

#[cfg(test)]
mod config_serde_tests {
    use super::PolarAlignConfig;

    /// Sequence JSON authored before the serializer emitted
    /// `start_from_current` / `is_north` / `auto_complete_threshold` (or by an
    /// older client) must still deserialize — without the serde defaults a
    /// single Polar Alignment node hard-failed the WHOLE sequence load.
    #[test]
    fn legacy_config_without_late_fields_deserializes_to_defaults() {
        let legacy = r#"{
            "step_size": 20.0,
            "exposure_time": 2.0,
            "solve_timeout": 60.0,
            "manual_rotation": false,
            "rotate_east": true,
            "gain": null,
            "offset": null,
            "binning": 2
        }"#;
        let cfg: PolarAlignConfig =
            serde_json::from_str(legacy).expect("legacy polar config must parse");
        assert!(cfg.start_from_current);
        assert!(cfg.is_north);
        assert!((cfg.auto_complete_threshold - 30.0).abs() < 1e-9);
    }
}
