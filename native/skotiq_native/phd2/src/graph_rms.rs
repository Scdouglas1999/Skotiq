//! The guide RMS PHD2 shows under its graph, computed the way PHD2 computes
//! it so Skotiq's number and PHD2's agree for the same steps.
//!
//! PHD2 (OpenPHDGuiding/phd2 `src/graph.cpp`, `src/guiding_stats.cpp`):
//! - each axis is the population standard deviation (mean removed) of the
//!   step's mount-axis offset, `RADistanceRaw` / `DECDistanceRaw`, in guide
//!   camera pixels; one sample or none reads 0;
//! - the total is `hypot(ra, dec)`;
//! - the window is the last `/graph/length` accepted steps, 100 unless the
//!   user changed the graph's x-axis length (a setting the event server does
//!   not expose);
//! - the first step after a dither, and every step while PHD2 settles (from
//!   `SettleBegin` to `SettleDone`), is left out;
//! - the window is kept across guiding stops and starts; PHD2 clears it on
//!   its graph's Clear button, a profile change or a restart.
//!
//! Arcseconds are pixels times PHD2's `get_pixel_scale`.

use std::collections::VecDeque;

/// The graph length PHD2 uses until the user changes it.
pub const PHD2_DEFAULT_GRAPH_LENGTH: usize = 100;

/// PHD2's per-axis and total guide RMS, in guide-camera pixels.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct GraphRms {
    pub ra_px: f64,
    pub dec_px: f64,
    pub total_px: f64,
    /// Steps in the window.
    pub samples: usize,
}

#[derive(Debug, Clone)]
pub struct GuideRmsWindow {
    length: usize,
    ra: VecDeque<f64>,
    dec: VecDeque<f64>,
    dither_started: bool,
    settling: bool,
}

impl Default for GuideRmsWindow {
    fn default() -> Self {
        Self::new(PHD2_DEFAULT_GRAPH_LENGTH)
    }
}

impl GuideRmsWindow {
    pub fn new(length: usize) -> Self {
        let length = length.max(1);
        Self {
            length,
            ra: VecDeque::with_capacity(length + 1),
            dec: VecDeque::with_capacity(length + 1),
            dither_started: false,
            settling: false,
        }
    }

    pub fn guide_step(&mut self, ra_px: f64, dec_px: f64) {
        if self.dither_started {
            self.dither_started = false;
            return;
        }
        if self.settling || !ra_px.is_finite() || !dec_px.is_finite() {
            return;
        }
        self.ra.push_back(ra_px);
        self.dec.push_back(dec_px);
        if self.ra.len() > self.length {
            self.ra.pop_front();
            self.dec.pop_front();
        }
    }

    /// PHD2's `GuidingDithered`.
    pub fn dithered(&mut self) {
        self.dither_started = true;
    }

    /// PHD2's `SettleBegin`.
    pub fn settle_began(&mut self) {
        self.settling = true;
    }

    /// PHD2's `SettleDone`, whether the settle succeeded or not.
    pub fn settle_done(&mut self) {
        self.settling = false;
    }

    pub fn clear(&mut self) {
        self.ra.clear();
        self.dec.clear();
        self.dither_started = false;
        self.settling = false;
    }

    pub fn rms(&self) -> GraphRms {
        let ra_px = population_sigma(&self.ra);
        let dec_px = population_sigma(&self.dec);
        GraphRms {
            ra_px,
            dec_px,
            total_px: ra_px.hypot(dec_px),
            samples: self.ra.len(),
        }
    }
}

fn population_sigma(values: &VecDeque<f64>) -> f64 {
    let n = values.len();
    if n < 2 {
        return 0.0;
    }
    let mean = values.iter().sum::<f64>() / n as f64;
    let variance = values.iter().map(|v| (v - mean) * (v - mean)).sum::<f64>() / n as f64;
    variance.sqrt()
}
