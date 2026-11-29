use crate::node::instructions::dither::wire::{
    default_dither_pixels, default_dither_settle_pixels, default_dither_settle_time,
    default_dither_settle_timeout,
};
use serde::{Deserialize, Serialize};
use skotiq_frame::FrameType;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ExposureTrigger {
    pub condition: TriggerCondition,
    pub action: TriggerAction,
    pub debounce_secs: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum TriggerCondition {
    GuidingRmsAbove(f64),
    HfrAbove(f64),
    DriftAbove { ra_px: f64, dec_px: f64 },
}

/// What an exposure trigger does when its condition holds after a frame.
///
/// HFR, guiding RMS and drift are the software's judgment of the frames, and
/// that judgment can be wrong, so the action the node editor gives a new
/// trigger is `Notify` (owner decision 2026-10-06: only a risk to the hardware
/// stops a run by itself). `PauseAndRecalibrate` and `Abort` stay for the
/// operator who picks them.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum TriggerAction {
    /// Hold the run before the step's next frame until the operator resumes
    /// it. On the step's last frame there is none to hold: it only tells.
    PauseAndRecalibrate,
    Autofocus,
    /// End the run as failed, after the frame that crossed the limit.
    Abort,
    /// Tell the operator once per episode (the first frame the condition
    /// holds after one where it did not) and keep imaging.
    Notify,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ExposureConfig {
    pub duration_secs: f64,
    pub count: u32,
    pub filter: Option<String>,
    /// Filter position (0-based index). When specified, this is used instead of filter name
    /// for more reliable filter changes that don't depend on name matching.
    #[serde(default)]
    pub filter_index: Option<i32>,
    pub gain: Option<i32>,
    pub offset: Option<i32>,
    /// The read mode this step's frames are taken in, by the name the
    /// camera lists. `None` takes the equipment profile's default.
    #[serde(default)]
    pub readout_mode: Option<String>,
    pub binning: Binning,
    pub dither_every: Option<u32>,
    #[serde(default = "default_dither_pixels")]
    pub dither_pixels: f64,
    #[serde(default = "default_dither_settle_pixels")]
    pub dither_settle_pixels: f64,
    #[serde(default = "default_dither_settle_time")]
    pub dither_settle_time: f64,
    #[serde(default = "default_dither_settle_timeout")]
    pub dither_settle_timeout: f64,
    #[serde(default)]
    pub dither_ra_only: bool,
    pub save_to: Option<String>,
    #[serde(default)]
    pub triggers: Vec<ExposureTrigger>,
    /// Image Grading: per-node image-quality thresholds. When
    /// `None`, the executor falls back to the global grading settings
    /// installed in the runtime config (`RunConfig::default_quality_check`).
    /// `#[serde(default)]` keeps old sequence JSON loadable.
    #[serde(default)]
    pub quality_check: Option<crate::quality::ImageQualityCheck>,
    /// sky-brightness adaptive exposure config. When
    /// `Some(...)`, the executor consults the live sky-brightness
    /// reading at capture time and may extend (or shrink) the burst's
    /// per-frame duration to keep SNR roughly constant across changing
    /// sky conditions. `None` falls back to the runtime default
    /// (`RunConfig::default_adaptive_exposure`) and finally to using
    /// `duration_secs` as-is. `#[serde(default)]` keeps old JSON
    /// loadable without an adaptive section.
    #[serde(default)]
    pub adaptive_exposure: Option<crate::scheduling::AdaptiveExposureConfig>,
    /// What every frame this node captures is.
    pub frame_type: FrameType,
}

impl Default for ExposureConfig {
    fn default() -> Self {
        Self {
            duration_secs: 60.0,
            count: 10,
            filter: None,
            filter_index: None,
            gain: None,
            offset: None,
            readout_mode: None,
            binning: Binning::One,
            dither_every: Some(1),
            dither_pixels: default_dither_pixels(),
            dither_settle_pixels: default_dither_settle_pixels(),
            dither_settle_time: default_dither_settle_time(),
            dither_settle_timeout: default_dither_settle_timeout(),
            dither_ra_only: false,
            save_to: None,
            triggers: Vec::new(),
            quality_check: None,
            adaptive_exposure: None,
            frame_type: FrameType::default(),
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
pub enum Binning {
    #[default]
    One,
    Two,
    Three,
    Four,
}

impl Binning {
    pub fn as_str(&self) -> &'static str {
        match self {
            Binning::One => "1x1",
            Binning::Two => "2x2",
            Binning::Three => "3x3",
            Binning::Four => "4x4",
        }
    }
}
