use crate::{DitherConfig, MeridianFlipConfig};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StartGuidingConfig {
    /// Settle threshold in pixels
    pub settle_pixels: f64,
    /// Time to remain settled (seconds)
    pub settle_time: f64,
    /// Maximum time to wait for settling (seconds)
    pub settle_timeout: f64,
    /// Whether to auto-select a guide star if none selected
    pub auto_select_star: bool,
    /// Maximum allowable deviation of
    /// `|ra_angle - dec_angle|` from 90° before we fail the StartGuiding
    /// instruction. A wildly off-perpendicular calibration is a strong
    /// signal that the mount pulse responses were wrong (mirror flip,
    /// wrong direction wiring, etc.) and that the night's guiding will
    /// drift instead of correct.
    #[serde(default = "default_max_cal_axis_error_deg")]
    pub max_calibration_axis_error_deg: f64,
    /// Ceiling on guiding RMS sampled over the post-settle window.
    /// Defaults to 3.0 pixels — well above any reasonable rig but low
    /// enough to catch outright broken calibrations that nevertheless
    /// passed settle (e.g. settle_pixels was set permissively high).
    #[serde(default = "default_max_post_settle_rms_pixels")]
    pub max_post_settle_rms_pixels: f64,
    /// Allow the user to skip post-start validation if needed (legacy
    /// drivers that don't report calibration angles, for example).
    /// Default `true`: validation always runs.
    #[serde(default = "default_validate_calibration")]
    pub validate_calibration: bool,
}

fn default_max_cal_axis_error_deg() -> f64 {
    20.0
}

fn default_max_post_settle_rms_pixels() -> f64 {
    3.0
}

fn default_validate_calibration() -> bool {
    true
}

impl Default for StartGuidingConfig {
    fn default() -> Self {
        Self {
            settle_pixels: GuiderSettle::START_GUIDING.pixels,
            settle_time: GuiderSettle::START_GUIDING.time_secs,
            settle_timeout: GuiderSettle::START_GUIDING.timeout_secs,
            auto_select_star: true,
            max_calibration_axis_error_deg: default_max_cal_axis_error_deg(),
            max_post_settle_rms_pixels: default_max_post_settle_rms_pixels(),
            validate_calibration: default_validate_calibration(),
        }
    }
}

/// A guider settle bar: how close, for how long, and how long to wait.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct GuiderSettle {
    /// Guide error, in guide-camera pixels, the guider must stay within.
    pub pixels: f64,
    /// Seconds it must stay within `pixels`.
    pub time_secs: f64,
    /// Seconds the guider is given to settle.
    pub timeout_secs: f64,
}

impl Default for GuiderSettle {
    fn default() -> Self {
        Self::DITHER
    }
}

impl GuiderSettle {
    /// After a dither.
    pub const DITHER: Self = Self {
        pixels: 1.5,
        time_secs: 30.0,
        timeout_secs: 120.0,
    };

    /// A Start Guiding step.
    pub const START_GUIDING: Self = Self {
        pixels: 1.5,
        time_secs: 10.0,
        timeout_secs: 60.0,
    };

    /// Getting a lost guide star back. A reacquire that cannot settle inside
    /// the timeout is a failure for the retry policy, not something to wait
    /// on while the target drifts.
    pub const REACQUIRE: Self = Self {
        pixels: 2.0,
        time_secs: 10.0,
        timeout_secs: 120.0,
    };

    /// The bar every restart of guiding (after a move, autofocus, a flip or
    /// a guide-star recovery) settles at: the looser of the guider and dither settle thresholds,
    /// so a restart never waits on a bar the rig cannot meet. Settle time
    /// is the guider's; the timeout is the longer of the two.
    pub fn restart_bar(dither: GuiderSettle, guiding: Option<GuiderSettle>) -> GuiderSettle {
        match guiding {
            None => dither,
            Some(guiding) => GuiderSettle {
                pixels: guiding.pixels.max(dither.pixels),
                time_secs: guiding.time_secs,
                timeout_secs: guiding.timeout_secs.max(dither.timeout_secs),
            },
        }
    }
}

impl From<&MeridianFlipConfig> for GuiderSettle {
    fn from(config: &MeridianFlipConfig) -> Self {
        Self {
            pixels: config.guider_settle_pixels,
            time_secs: config.guider_settle_time,
            timeout_secs: config.guider_settle_timeout,
        }
    }
}

impl From<&DitherConfig> for GuiderSettle {
    fn from(config: &DitherConfig) -> Self {
        Self {
            pixels: config.settle_pixels,
            time_secs: config.settle_time,
            timeout_secs: config.settle_timeout,
        }
    }
}

#[cfg(test)]
mod guider_settle_tests {
    use super::GuiderSettle;

    /// The rig's settings on 2026-10-24/25: guider settle 0.5 px / 10 s /
    /// 30 s against a guiding RMS of about 0.6 px, dither settle 1.5 px /
    /// 30 s / 120 s. A planned restart settles at the looser bar.
    #[test]
    fn a_planned_restart_settles_at_the_looser_of_the_guider_and_dither_bars() {
        let dither = GuiderSettle {
            pixels: 1.5,
            time_secs: 30.0,
            timeout_secs: 120.0,
        };
        let guiding = GuiderSettle {
            pixels: 0.5,
            time_secs: 10.0,
            timeout_secs: 30.0,
        };
        assert_eq!(
            GuiderSettle::restart_bar(dither, Some(guiding)),
            GuiderSettle {
                pixels: 1.5,
                time_secs: 10.0,
                timeout_secs: 120.0,
            }
        );
        assert_eq!(GuiderSettle::restart_bar(dither, None), dither);
    }
}
