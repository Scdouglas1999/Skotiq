use crate::GuiderSettle;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
pub enum DitherPattern {
    /// Random offsets (classic dither)
    #[default]
    Random,
    /// Walk through an NxN grid, cycling back to start after all positions visited
    Grid,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DitherConfig {
    pub pixels: f64,
    pub settle_pixels: f64,
    pub settle_time: f64,
    pub settle_timeout: f64,
    pub ra_only: bool,
    /// Dither pattern: Random (classic) or Grid (systematic NxN walk)
    #[serde(default)]
    pub pattern: DitherPattern,
    /// Grid size N for Grid pattern (NxN grid). Ignored for Random pattern.
    /// Default is 3 (3x3 = 9 positions).
    #[serde(default = "default_grid_size")]
    pub grid_size: u32,
}

fn default_grid_size() -> u32 {
    3
}

impl Default for DitherConfig {
    fn default() -> Self {
        Self {
            pixels: default_dither_pixels(),
            settle_pixels: default_dither_settle_pixels(),
            settle_time: default_dither_settle_time(),
            settle_timeout: default_dither_settle_timeout(),
            ra_only: false,
            pattern: DitherPattern::default(),
            grid_size: default_grid_size(),
        }
    }
}

pub(crate) const fn default_dither_pixels() -> f64 {
    5.0
}

pub(crate) const fn default_dither_settle_pixels() -> f64 {
    GuiderSettle::DITHER.pixels
}

pub(crate) const fn default_dither_settle_time() -> f64 {
    GuiderSettle::DITHER.time_secs
}

pub(crate) const fn default_dither_settle_timeout() -> f64 {
    GuiderSettle::DITHER.timeout_secs
}
