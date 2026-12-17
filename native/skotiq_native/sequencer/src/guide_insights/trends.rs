//! The guider's step stream reduced to what the run judges: how fast Dec
//! drifts while guiding, whether step errors are correlated, and episodes of
//! guide error growing through long corrections.
//!
//! Steps taken while the guider settles, and the first step after a dither,
//! are commanded moves rather than guiding errors and are left out, as PHD2
//! leaves them out of its own statistics.

use serde::{Deserialize, Serialize};
use std::collections::VecDeque;

/// How much guiding the statistics look back over, in seconds.
pub const TREND_WINDOW_SECS: f64 = 20.0 * 60.0;

/// The least guiding, in seconds and in steps, the drift fit and the step
/// correlation are worked out from.
pub const MIN_TREND_SECS: f64 = 10.0 * 60.0;
pub const MIN_TREND_STEPS: usize = 150;

/// Two steps further apart than this belong to different stretches of
/// guiding (a stop, a recenter, an autofocus between them) and are not
/// compared.
const MAX_STEP_GAP_SECS: f64 = 20.0;

/// A correction at least this long counts toward a pull: PHD2 sends one only
/// for an error several times its minimum move.
pub const LONG_CORRECTION_MS: u32 = 1000;

/// Long corrections in a row on one axis, in one direction, after each of
/// which the error had grown, before a pull is recorded.
pub const PULL_CORRECTIONS: u32 = 4;

/// ... and by how much the error must have grown over them.
pub const PULL_GROWTH_RATIO: f64 = 1.5;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum GuideAxis {
    Ra,
    Dec,
}

impl GuideAxis {
    pub fn label(self) -> &'static str {
        match self {
            GuideAxis::Ra => "RA",
            GuideAxis::Dec => "Dec",
        }
    }
}

/// The way a guide pulse moves the mount.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PulseDirection {
    North,
    South,
    East,
    West,
}

impl PulseDirection {
    /// PHD2's spelling (`North`, `N`, ...); `None` for none or an unknown word.
    pub fn parse(word: &str) -> Option<Self> {
        match word.trim().to_ascii_lowercase().as_str() {
            "north" | "n" => Some(Self::North),
            "south" | "s" => Some(Self::South),
            "east" | "e" => Some(Self::East),
            "west" | "w" => Some(Self::West),
            _ => None,
        }
    }

    pub fn word(self) -> &'static str {
        match self {
            Self::North => "north",
            Self::South => "south",
            Self::East => "east",
            Self::West => "west",
        }
    }

    /// The sign the drift fit gives a pulse this way. Which way is positive
    /// does not change the drift the fit finds, only the sign of the mount's
    /// response.
    fn sign(self) -> f64 {
        match self {
            Self::North | Self::East => 1.0,
            Self::South | Self::West => -1.0,
        }
    }
}

/// One correction a guide step sent on one axis.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GuidePulse {
    pub direction: PulseDirection,
    pub ms: u32,
}

impl GuidePulse {
    /// A pulse from PHD2's duration and direction fields; `None` when the step
    /// sent none on the axis.
    pub fn from_phd2(ms: i64, direction: &str) -> Option<Self> {
        let direction = PulseDirection::parse(direction)?;
        let ms = u32::try_from(ms).ok().filter(|ms| *ms > 0)?;
        Some(Self { direction, ms })
    }

    fn signed_secs(self) -> f64 {
        self.direction.sign() * f64::from(self.ms) / 1000.0
    }
}

/// One guide step: when it was taken, the star's offset from the lock
/// position on each mount axis (guide-camera pixels) and the corrections it
/// sent.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GuideStepSample {
    pub at_secs: f64,
    pub ra_px: f64,
    pub dec_px: f64,
    pub ra_pulse: Option<GuidePulse>,
    pub dec_pulse: Option<GuidePulse>,
}

impl GuideStepSample {
    fn error(&self, axis: GuideAxis) -> f64 {
        match axis {
            GuideAxis::Ra => self.ra_px,
            GuideAxis::Dec => self.dec_px,
        }
    }

    fn pulse(&self, axis: GuideAxis) -> Option<GuidePulse> {
        match axis {
            GuideAxis::Ra => self.ra_pulse,
            GuideAxis::Dec => self.dec_pulse,
        }
    }
}

/// Guide error that grew through long corrections on one axis.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct GuidePull {
    /// Counts the pulls recorded since the trends started, from 1.
    pub episode: u32,
    pub axis: GuideAxis,
    pub direction: PulseDirection,
    /// The error before the first of the corrections and after the last,
    /// guide-camera pixels.
    pub from_px: f64,
    pub to_px: f64,
    pub corrections: u32,
    pub at_secs: f64,
}

/// A straight-line fit of Dec error change against time and correction:
/// `change = drift * dt + response * pulse`, over the trend window.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct DecDrift {
    /// How fast Dec drifts while guiding, guide-camera pixels per second,
    /// whichever way.
    pub px_per_sec: f64,
    /// How far one second of Dec correction moved the star, pixels.
    pub response_px_per_sec: f64,
    /// The share of Dec correction time sent in its most common direction.
    pub one_way_share: f64,
    /// The direction most of the Dec corrections went.
    pub correction_direction: PulseDirection,
    pub span_secs: f64,
    pub steps: usize,
}

/// How each axis's guide errors relate from one step to the next.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct StepNoise {
    pub ra: AxisNoise,
    pub dec: AxisNoise,
    /// Mean time between guide steps, seconds.
    pub step_secs: f64,
    pub span_secs: f64,
    pub steps: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct AxisNoise {
    /// Lag-1 autocorrelation of the error: near 1 for slow wander the guider
    /// can follow, near 0 when each step's error says nothing of the next.
    pub lag1: f64,
    /// Population standard deviation of the error, pixels.
    pub rms_px: f64,
    /// Share of steps that sent a correction on the axis.
    pub corrected_share: f64,
}

/// What [`GuideTrends`] has seen.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct GuideTrendsSnapshot {
    pub dec_drift: Option<DecDrift>,
    pub step_noise: Option<StepNoise>,
    /// The latest pull, if any.
    pub last_pull: Option<GuidePull>,
    /// When the newest step in the window was taken, on the guider's clock,
    /// so pull times can be compared without trusting the two hosts' clocks
    /// to agree.
    pub newest_step_secs: Option<f64>,
}

/// A run of corrections on one axis through which the error kept growing.
#[derive(Debug, Clone, Copy)]
struct PullRun {
    direction: PulseDirection,
    from_px: f64,
    growths: u32,
    recorded: bool,
}

#[derive(Debug, Clone, Default)]
pub struct GuideTrends {
    steps: VecDeque<GuideStepSample>,
    /// Beside each counted step: whether it follows the one before it in the
    /// same stretch of guiding, with no dither, settle or gap between.
    follows: VecDeque<bool>,
    dither_started: bool,
    settling: bool,
    /// The last step counted, the start of the next comparison.
    previous: Option<GuideStepSample>,
    pull_runs: [Option<PullRun>; 2],
    pulls: u32,
    last_pull: Option<GuidePull>,
}

impl GuideTrends {
    pub fn new() -> Self {
        Self::default()
    }

    /// The guider moved its lock position for a dither.
    pub fn dithered(&mut self) {
        self.dither_started = true;
        self.break_runs();
    }

    pub fn settle_began(&mut self) {
        self.settling = true;
        self.break_runs();
    }

    /// The settle ended, whether it succeeded or not.
    pub fn settle_done(&mut self) {
        self.settling = false;
    }

    pub fn guide_step(&mut self, step: GuideStepSample) {
        if self.dither_started {
            self.dither_started = false;
            return;
        }
        if self.settling || !step.ra_px.is_finite() || !step.dec_px.is_finite() {
            return;
        }
        let follows = self
            .previous
            .filter(|p| step.at_secs > p.at_secs && step.at_secs - p.at_secs <= MAX_STEP_GAP_SECS);
        match follows {
            Some(previous) => {
                for axis in [GuideAxis::Ra, GuideAxis::Dec] {
                    self.follow_pull(axis, &previous, &step);
                }
            }
            None => self.break_runs(),
        }
        self.previous = Some(step);
        self.steps.push_back(step);
        self.follows.push_back(follows.is_some());
        while self
            .steps
            .front()
            .is_some_and(|s| step.at_secs - s.at_secs > TREND_WINDOW_SECS)
        {
            self.steps.pop_front();
            self.follows.pop_front();
        }
    }

    fn break_runs(&mut self) {
        self.pull_runs = [None, None];
        self.previous = None;
    }

    /// Whether `previous`'s long correction left the error on `axis` larger at
    /// `step`, and whether that completes a pull.
    fn follow_pull(&mut self, axis: GuideAxis, previous: &GuideStepSample, step: &GuideStepSample) {
        let slot = &mut self.pull_runs[axis as usize];
        let long = previous
            .pulse(axis)
            .filter(|p| p.ms >= LONG_CORRECTION_MS)
            .map(|p| p.direction);
        let before = previous.error(axis).abs();
        let after = step.error(axis).abs();
        let grew = match long {
            Some(direction) if after > before => Some(direction),
            _ => None,
        };
        let Some(direction) = grew else {
            *slot = None;
            return;
        };
        if !matches!(slot, Some(run) if run.direction == direction) {
            *slot = Some(PullRun {
                direction,
                from_px: before,
                growths: 0,
                recorded: false,
            });
        }
        let Some(run) = slot.as_mut() else {
            return;
        };
        run.growths += 1;
        if run.recorded || run.growths < PULL_CORRECTIONS || after < run.from_px * PULL_GROWTH_RATIO
        {
            return;
        }
        run.recorded = true;
        let from_px = run.from_px;
        let corrections = run.growths;
        self.pulls += 1;
        self.last_pull = Some(GuidePull {
            episode: self.pulls,
            axis,
            direction,
            from_px,
            to_px: after,
            corrections,
            at_secs: step.at_secs,
        });
    }

    pub fn snapshot(&self) -> GuideTrendsSnapshot {
        GuideTrendsSnapshot {
            dec_drift: self.dec_drift(),
            step_noise: self.step_noise(),
            last_pull: self.last_pull,
            newest_step_secs: self.steps.back().map(|s| s.at_secs),
        }
    }

    fn span_secs(&self) -> Option<f64> {
        let span = self.steps.back()?.at_secs - self.steps.front()?.at_secs;
        (span >= MIN_TREND_SECS && self.steps.len() >= MIN_TREND_STEPS).then_some(span)
    }

    /// Consecutive counted steps of one stretch of guiding.
    fn pairs(&self) -> impl Iterator<Item = (&GuideStepSample, &GuideStepSample)> {
        self.steps
            .iter()
            .zip(self.steps.iter().skip(1))
            .zip(self.follows.iter().skip(1))
            .filter_map(|(pair, follows)| follows.then_some(pair))
    }

    fn dec_drift(&self) -> Option<DecDrift> {
        let span_secs = self.span_secs()?;
        // Least squares of `change = response * pulse + drift * dt`.
        let (mut s_pp, mut s_pt, mut s_tt, mut s_py, mut s_ty) = (0.0, 0.0, 0.0, 0.0, 0.0);
        for (a, b) in self.pairs() {
            let pulse = a.dec_pulse.map_or(0.0, GuidePulse::signed_secs);
            let dt = b.at_secs - a.at_secs;
            let change = b.dec_px - a.dec_px;
            s_pp += pulse * pulse;
            s_pt += pulse * dt;
            s_tt += dt * dt;
            s_py += pulse * change;
            s_ty += dt * change;
        }
        let det = s_pp * s_tt - s_pt * s_pt;
        if !(det.is_finite() && det > 1e-9 * s_pp.max(1.0) * s_tt.max(1.0)) {
            return None;
        }
        let response = (s_py * s_tt - s_ty * s_pt) / det;
        let drift = (s_pp * s_ty - s_pt * s_py) / det;

        let (mut north, mut south) = (0u64, 0u64);
        for step in &self.steps {
            match step.dec_pulse {
                Some(GuidePulse {
                    direction: PulseDirection::North,
                    ms,
                }) => north += u64::from(ms),
                Some(GuidePulse {
                    direction: PulseDirection::South,
                    ms,
                }) => south += u64::from(ms),
                _ => {}
            }
        }
        let total = north + south;
        if total == 0 {
            return None;
        }
        let correction_direction = if south >= north {
            PulseDirection::South
        } else {
            PulseDirection::North
        };
        Some(DecDrift {
            px_per_sec: drift.abs(),
            response_px_per_sec: response.abs(),
            one_way_share: north.max(south) as f64 / total as f64,
            correction_direction,
            span_secs,
            steps: self.steps.len(),
        })
    }

    fn step_noise(&self) -> Option<StepNoise> {
        let span_secs = self.span_secs()?;
        let pairs: Vec<_> = self.pairs().collect();
        if pairs.is_empty() {
            return None;
        }
        let step_secs = pairs
            .iter()
            .map(|(a, b)| b.at_secs - a.at_secs)
            .sum::<f64>()
            / pairs.len() as f64;
        let axis = |axis: GuideAxis| -> Option<AxisNoise> {
            let n = self.steps.len() as f64;
            let mean = self.steps.iter().map(|s| s.error(axis)).sum::<f64>() / n;
            let variance = self
                .steps
                .iter()
                .map(|s| (s.error(axis) - mean).powi(2))
                .sum::<f64>();
            if variance <= 0.0 {
                return None;
            }
            // Each sum is averaged over its own count: dithers and gaps drop
            // pairs, and summing over unequal counts would pull lag-1 toward 0.
            let covariance = pairs
                .iter()
                .map(|(a, b)| (a.error(axis) - mean) * (b.error(axis) - mean))
                .sum::<f64>()
                / pairs.len() as f64;
            let corrected = self
                .steps
                .iter()
                .filter(|s| s.pulse(axis).is_some())
                .count() as f64;
            Some(AxisNoise {
                lag1: covariance / (variance / n),
                rms_px: (variance / n).sqrt(),
                corrected_share: corrected / n,
            })
        };
        Some(StepNoise {
            ra: axis(GuideAxis::Ra)?,
            dec: axis(GuideAxis::Dec)?,
            step_secs,
            span_secs,
            steps: self.steps.len(),
        })
    }
}
