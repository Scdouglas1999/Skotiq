//! What the guide steps say about the rig, told to the operator while a run
//! carries on: a polar alignment error worked out from one-way Dec drift,
//! guide error growing through long corrections (something pushing or
//! pulling the mount), and step errors so uncorrelated that the corrections
//! chase seeing. Each only notifies; none moves the rig or holds the run.
//!
//! [`trends`] reduces the steps the guider reports to statistics; the guider
//! keeps them and the run reads them through
//! [`crate::GuiderOps::guider_guide_trends`]. [`GuideInsightWatch`] judges them
//! once per monitor tick and words what it finds.

pub mod trends;

#[cfg(test)]
mod replay_tests;

use chrono::{DateTime, Utc};
pub use trends::{
    AxisNoise, DecDrift, GuideAxis, GuidePull, GuidePulse, GuideStepSample, GuideTrends,
    GuideTrendsSnapshot, PulseDirection, StepNoise,
};

/// A pull more than this older than the newest guide step (one from before
/// the run started) is not told.
pub const PULL_FRESH_SECS: f64 = 5.0 * 60.0;

/// A polar alignment error estimate at or above this, arcminutes, is told.
pub const POLAR_NOTICE_ARCMIN: f64 = 10.0;

/// The least share of Dec correction time going one way for the drift to
/// count as one-way.
pub const ONE_WAY_DEC_SHARE: f64 = 0.75;

/// A polar alignment recorded this long before is tonight's.
pub const POLAR_ALIGNMENT_SESSION_HOURS: i64 = 12;

/// An axis whose lag-1 error correlation lies within this of zero has errors
/// that say nothing of the next step.
pub const UNCORRELATED_LAG1: f64 = 0.15;

/// ... and its corrections chase them when at least this share of steps
/// sends one.
pub const CHASING_CORRECTED_SHARE: f64 = 0.5;

/// Guiding steadier than this on an axis, arcseconds RMS (pixels when the
/// guider reports no pixel scale), has nothing worth tuning.
pub const TUNING_MIN_RMS: f64 = 1.0;

/// Arcminutes of polar alignment error per arcsecond-per-minute of Dec drift
/// (`4 / (2 pi) * 60`, from the sidereal rate): PHD2's Guiding Assistant
/// estimate. Drift at one pointing shows only part of the error, so this is a
/// lower bound.
const POLAR_ARCMIN_PER_DRIFT: f64 = 3.8197;

/// One thing worth telling, with the decision row's details.
#[derive(Debug, Clone, PartialEq)]
pub struct GuideInsight {
    pub kind: GuideInsightKind,
    /// What noticed it, the notice's lead.
    pub source: &'static str,
    pub problem: String,
    pub details: serde_json::Value,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GuideInsightKind {
    PolarAlignment,
    MountPulled,
    ChasingNoise,
    ScopesMoving,
}

impl GuideInsightKind {
    /// Whether it is told as a suggestion rather than a problem: guiding
    /// copes and the frames are not hurt, so it offers something to try.
    /// The others are the rig going wrong under the frames.
    pub fn is_suggestion(self) -> bool {
        match self {
            Self::ChasingNoise => true,
            Self::PolarAlignment | Self::MountPulled | Self::ScopesMoving => false,
        }
    }
}

/// What the run knows about the guider this tick.
#[derive(Debug, Clone, Copy)]
pub struct GuideReading<'a> {
    pub trends: Option<&'a GuideTrendsSnapshot>,
    /// Guide camera arcseconds per pixel.
    pub pixel_scale: Option<f64>,
    /// When the last polar alignment Skotiq recorded finished.
    pub last_polar_alignment: Option<DateTime<Utc>>,
    /// Whether the guider says it is guiding now. The trends keep the last
    /// stretch of guiding after it stops, which is not news to a new run.
    pub guiding: bool,
    pub now: DateTime<Utc>,
}

/// Judges the guide trends for a run and tells each finding once: the polar
/// estimate and the tuning hint once per run, each pull once.
#[derive(Debug)]
pub struct GuideInsightWatch {
    polar_told: bool,
    tuning_told: bool,
    /// When the last pull seen happened. Kept as a time, not an episode
    /// number, because the count restarts when PHD2 reconnects.
    last_pull_seen_at: f64,
}

impl Default for GuideInsightWatch {
    fn default() -> Self {
        Self {
            polar_told: false,
            tuning_told: false,
            last_pull_seen_at: f64::NEG_INFINITY,
        }
    }
}

impl GuideInsightWatch {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn judge(&mut self, reading: GuideReading<'_>) -> Vec<GuideInsight> {
        let Some(trends) = reading.trends.filter(|_| reading.guiding) else {
            return Vec::new();
        };
        let scale = reading.pixel_scale.filter(|s| s.is_finite() && *s > 0.0);
        let mut found = Vec::new();
        if let Some(pull) = trends
            .last_pull
            .filter(|p| p.at_secs > self.last_pull_seen_at)
        {
            self.last_pull_seen_at = pull.at_secs;
            let newest = trends.newest_step_secs.unwrap_or(pull.at_secs);
            if newest - pull.at_secs <= PULL_FRESH_SECS {
                found.push(pull_insight(&pull, scale));
            }
        }
        if !self.polar_told {
            if let Some(insight) = trends
                .dec_drift
                .and_then(|drift| polar_insight(&drift, scale, &reading))
            {
                self.polar_told = true;
                found.push(insight);
            }
        }
        if !self.tuning_told {
            if let Some(insight) = trends
                .step_noise
                .and_then(|noise| tuning_insight(&noise, trends.dec_drift.as_ref(), scale))
            {
                self.tuning_told = true;
                found.push(insight);
            }
        }
        found
    }
}

/// The polar alignment error, arcminutes, that a Dec drift of
/// `arcsec_per_sec` shows at least.
pub fn polar_error_arcmin(arcsec_per_sec: f64) -> f64 {
    POLAR_ARCMIN_PER_DRIFT * arcsec_per_sec.abs() * 60.0
}

/// An angle in arcminutes as coarsely as an estimate deserves.
fn rough_angle(arcmin: f64) -> String {
    if arcmin >= 60.0 {
        format!("{:.1}°", (arcmin / 30.0).round() / 2.0)
    } else {
        format!("{:.0}′", (arcmin / 5.0).round().max(1.0) * 5.0)
    }
}

fn minutes(secs: f64) -> f64 {
    (secs / 60.0).round()
}

fn pixels_and_arcsec(px: f64, scale: Option<f64>) -> String {
    match scale {
        Some(scale) => format!("{px:.0} px ({:.0}″)", px * scale),
        None => format!("{px:.0} px"),
    }
}

fn polar_insight(
    drift: &DecDrift,
    scale: Option<f64>,
    reading: &GuideReading<'_>,
) -> Option<GuideInsight> {
    let scale = scale?;
    if drift.one_way_share < ONE_WAY_DEC_SHARE {
        return None;
    }
    let arcsec_per_sec = drift.px_per_sec * scale;
    let arcmin = polar_error_arcmin(arcsec_per_sec);
    if arcmin < POLAR_NOTICE_ARCMIN {
        return None;
    }
    let tonight = reading
        .last_polar_alignment
        .filter(|at| reading.now - *at <= chrono::Duration::hours(POLAR_ALIGNMENT_SESSION_HOURS));
    let alignment = match tonight {
        None => "No polar alignment was recorded in Skotiq tonight. Guiding keeps up for now; \
                 a polar alignment would cut the Dec corrections and the field rotation."
            .to_string(),
        Some(at) => {
            let ago = (reading.now - at).num_minutes().max(0);
            format!(
                "A polar alignment was recorded {}, so the mount may have moved since, or \
                 something else drifts Dec, such as flexure.",
                if ago < 90 {
                    format!("{ago} min ago")
                } else {
                    format!("{:.1} h ago", ago as f64 / 60.0)
                }
            )
        }
    };
    let problem = format!(
        "while guiding, Dec drifts one way at {arcsec_per_sec:.1}″/s ({:.0}% of the Dec \
         correction time over the last {:.0} min went {}). That puts the mount's polar axis at \
         least about {} from the pole. {alignment}",
        drift.one_way_share * 100.0,
        minutes(drift.span_secs),
        drift.correction_direction.word(),
        rough_angle(arcmin),
    );
    Some(GuideInsight {
        kind: GuideInsightKind::PolarAlignment,
        source: "Polar alignment",
        problem,
        details: serde_json::json!({
            "dec_drift_arcsec_per_sec": arcsec_per_sec,
            "dec_drift_px_per_sec": drift.px_per_sec,
            "dec_response_px_per_sec": drift.response_px_per_sec,
            "one_way_share": drift.one_way_share,
            "polar_error_arcmin_at_least": arcmin,
            "span_secs": drift.span_secs,
            "steps": drift.steps,
            "polar_aligned_tonight": tonight.is_some(),
        }),
    })
}

fn pull_insight(pull: &GuidePull, scale: Option<f64>) -> GuideInsight {
    let problem = format!(
        "{} guide error grew from {} to {} through {} long {} corrections in a row, so \
         something pushed or pulled the mount harder than the guider corrected. Check cables \
         and tripod: a snagged or tight cable, a leg settling, or wind on the rig.",
        pull.axis.label(),
        pixels_and_arcsec(pull.from_px, scale),
        pixels_and_arcsec(pull.to_px, scale),
        pull.corrections,
        pull.direction.word(),
    );
    GuideInsight {
        kind: GuideInsightKind::MountPulled,
        source: "Mount is being pulled",
        problem,
        details: serde_json::json!({
            "axis": pull.axis.label(),
            "direction": pull.direction.word(),
            "from_px": pull.from_px,
            "to_px": pull.to_px,
            "corrections": pull.corrections,
            "pixel_scale": scale,
        }),
    }
}

/// The notice for the main camera's field sliding while guiding holds
/// ([`crate::frame_watch::field_slide`]).
pub fn field_slide_insight(
    slide: &crate::frame_watch::field_slide::FieldSlideReport,
) -> GuideInsight {
    let problem = format!(
        "the main camera's field moved {:.1}′ {} on the sky over {:.0} min of guided frames \
         ({:.2}′/min) while the guider held its star, so the main and guide scopes are moving \
         relative to each other. Recentering puts the target back but not the cause: check the \
         guide scope's rings and mount, the focuser lock, and anything that can sag or shift, \
         such as a heavy camera or a pulled cable.",
        slide.arcmin,
        slide.toward,
        minutes(slide.secs),
        slide.arcmin_per_min(),
    );
    GuideInsight {
        kind: GuideInsightKind::ScopesMoving,
        source: "Main and guide scopes",
        problem,
        details: serde_json::json!({
            "slide_arcmin": slide.arcmin,
            "guided_secs": slide.secs,
            "toward": slide.toward,
            "frames": slide.frames,
        }),
    }
}

/// Whether the corrections on an axis chase noise: errors uncorrelated step
/// to step, a correction on most steps, and guiding loose enough to gain.
fn chases_noise(axis: &AxisNoise, scale: Option<f64>) -> bool {
    let rms = axis.rms_px * scale.unwrap_or(1.0);
    axis.lag1.abs() <= UNCORRELATED_LAG1
        && axis.corrected_share >= CHASING_CORRECTED_SHARE
        && rms >= TUNING_MIN_RMS
}

fn tuning_insight(
    noise: &StepNoise,
    dec_drift: Option<&DecDrift>,
    scale: Option<f64>,
) -> Option<GuideInsight> {
    let ra = chases_noise(&noise.ra, scale);
    let dec_one_way = dec_drift.is_some_and(|d| d.one_way_share >= ONE_WAY_DEC_SHARE);
    let dec = chases_noise(&noise.dec, scale) && !dec_one_way;
    let axes = match (ra, dec) {
        (true, true) => "RA and Dec",
        (true, false) => "RA",
        (false, true) => "Dec",
        (false, false) => return None,
    };
    let correlation = match (ra, dec) {
        (true, true) => format!("RA {:.2}, Dec {:.2}", noise.ra.lag1, noise.dec.lag1),
        (true, false) => format!("{:.2}", noise.ra.lag1),
        _ => format!("{:.2}", noise.dec.lag1),
    };
    let corrected = if ra { noise.ra } else { noise.dec }.corrected_share;
    let keep_dec = if ra && dec_one_way {
        " Dec drifts one way, so keep its corrections at full strength."
    } else {
        ""
    };
    let problem = format!(
        "over the last {:.0} min, {axes} guide errors were uncorrelated from one step to the \
         next (lag-1 correlation {correlation}) while the guider corrected on {:.0}% of steps, \
         one step every {:.1} s, so the corrections may be chasing the seeing. You could try a \
         longer guide exposure or a lower {axes} aggression, and keep the change if the guide \
         RMS improves.{keep_dec}",
        minutes(noise.span_secs),
        corrected * 100.0,
        noise.step_secs,
    );
    Some(GuideInsight {
        kind: GuideInsightKind::ChasingNoise,
        source: "Guide settings",
        problem,
        details: serde_json::json!({
            "ra_lag1": noise.ra.lag1,
            "dec_lag1": noise.dec.lag1,
            "ra_rms_px": noise.ra.rms_px,
            "dec_rms_px": noise.dec.rms_px,
            "ra_corrected_share": noise.ra.corrected_share,
            "dec_corrected_share": noise.dec.corrected_share,
            "step_secs": noise.step_secs,
            "span_secs": noise.span_secs,
            "steps": noise.steps,
            "dec_one_way": dec_one_way,
        }),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const NEWEST_STEP_SECS: f64 = 1_797_479_548.0;

    fn now() -> DateTime<Utc> {
        "2026-12-17T03:52:28Z".parse().unwrap()
    }

    fn drift(px_per_sec: f64, one_way_share: f64) -> DecDrift {
        DecDrift {
            px_per_sec,
            response_px_per_sec: 6.6,
            one_way_share,
            correction_direction: PulseDirection::South,
            span_secs: 1200.0,
            steps: 400,
        }
    }

    fn snapshot(dec_drift: Option<DecDrift>, step_noise: Option<StepNoise>) -> GuideTrendsSnapshot {
        GuideTrendsSnapshot {
            dec_drift,
            step_noise,
            last_pull: None,
            newest_step_secs: Some(NEWEST_STEP_SECS),
        }
    }

    fn reading<'a>(
        trends: &'a GuideTrendsSnapshot,
        last_polar_alignment: Option<DateTime<Utc>>,
    ) -> GuideReading<'a> {
        GuideReading {
            trends: Some(trends),
            pixel_scale: Some(1.41),
            last_polar_alignment,
            guiding: true,
            now: now(),
        }
    }

    #[test]
    fn the_polar_estimate_follows_phd2s_guiding_assistant() {
        // 1.1"/s is 66"/min of drift.
        assert!((polar_error_arcmin(1.1) - 252.1).abs() < 0.1);
        assert_eq!(rough_angle(252.1), "4.0°");
        assert_eq!(rough_angle(23.0), "25′");
    }

    #[test]
    fn one_way_drift_without_an_alignment_tonight_says_so_once() {
        let trends = snapshot(Some(drift(1.1 / 1.41, 0.93)), None);
        let mut watch = GuideInsightWatch::new();
        let found = watch.judge(reading(&trends, None));
        assert_eq!(found.len(), 1, "{found:?}");
        let text = &found[0].problem;
        assert!(text.contains("1.1″/s"), "{text}");
        assert!(text.contains("at least about 4.0°"), "{text}");
        assert!(text.contains("No polar alignment was recorded"), "{text}");
        assert!(watch.judge(reading(&trends, None)).is_empty(), "told once");
    }

    #[test]
    fn an_alignment_tonight_is_named_and_an_old_one_is_not() {
        let trends = snapshot(Some(drift(1.1 / 1.41, 0.93)), None);
        let earlier = now() - chrono::Duration::minutes(40);
        let found = GuideInsightWatch::new().judge(reading(&trends, Some(earlier)));
        assert!(
            found[0].problem.contains("recorded 40 min ago"),
            "{found:?}"
        );

        let last_week = now() - chrono::Duration::days(7);
        let found = GuideInsightWatch::new().judge(reading(&trends, Some(last_week)));
        assert!(found[0].problem.contains("No polar alignment"), "{found:?}");
    }

    #[test]
    fn drift_both_ways_small_or_without_a_scale_is_not_told() {
        let mut watch = GuideInsightWatch::new();
        let both_ways = snapshot(Some(drift(1.0, 0.6)), None);
        assert!(watch.judge(reading(&both_ways, None)).is_empty());
        // 0.01 px/s at 1.41"/px is about 3'.
        let small = snapshot(Some(drift(0.01, 0.95)), None);
        assert!(watch.judge(reading(&small, None)).is_empty());
        let one_way = snapshot(Some(drift(1.0, 0.95)), None);
        let mut no_scale = reading(&one_way, None);
        no_scale.pixel_scale = None;
        assert!(watch.judge(no_scale).is_empty());
    }

    fn noise(ra_lag1: f64, dec_lag1: f64) -> StepNoise {
        StepNoise {
            ra: AxisNoise {
                lag1: ra_lag1,
                rms_px: 3.0,
                corrected_share: 0.9,
            },
            dec: AxisNoise {
                lag1: dec_lag1,
                rms_px: 2.8,
                corrected_share: 0.9,
            },
            step_secs: 3.0,
            span_secs: 1200.0,
            steps: 400,
        }
    }

    #[test]
    fn uncorrelated_errors_suggest_gentler_guiding_but_not_on_a_drifting_dec() {
        let trends = snapshot(Some(drift(1.0, 0.93)), Some(noise(0.02, -0.07)));
        let found = GuideInsightWatch::new().judge(reading(&trends, None));
        let tuning: Vec<_> = found
            .iter()
            .filter(|i| i.kind == GuideInsightKind::ChasingNoise)
            .collect();
        assert_eq!(tuning.len(), 1, "{found:?}");
        let text = &tuning[0].problem;
        assert!(text.contains("RA guide errors"), "{text}");
        assert!(text.contains("lag-1 correlation 0.02"), "{text}");
        assert!(
            text.contains("keep its corrections at full strength"),
            "{text}"
        );
        assert!(!text.contains("RA and Dec"), "{text}");
    }

    #[test]
    fn correlated_errors_or_tight_guiding_get_no_hint() {
        let slow_wander = snapshot(None, Some(noise(0.6, 0.5)));
        assert!(GuideInsightWatch::new()
            .judge(reading(&slow_wander, None))
            .is_empty());
        let mut tight = noise(0.0, 0.0);
        tight.ra.rms_px = 0.4;
        tight.dec.rms_px = 0.4;
        let tight = snapshot(None, Some(tight));
        assert!(GuideInsightWatch::new()
            .judge(reading(&tight, None))
            .is_empty());
    }

    #[test]
    fn each_pull_is_told_once() {
        let pull = |episode, ago: f64| GuidePull {
            episode,
            axis: GuideAxis::Dec,
            direction: PulseDirection::South,
            from_px: 12.0,
            to_px: 36.1,
            corrections: 4,
            at_secs: NEWEST_STEP_SECS - ago,
        };
        let mut trends = snapshot(None, None);
        trends.last_pull = Some(pull(1, 10.0));
        let mut watch = GuideInsightWatch::new();
        let found = watch.judge(reading(&trends, None));
        assert_eq!(found.len(), 1);
        assert!(
            found[0].problem.contains("from 12 px (17″) to 36 px (51″)"),
            "{found:?}"
        );
        assert!(
            found[0].problem.contains("Check cables and tripod"),
            "{found:?}"
        );
        assert!(watch.judge(reading(&trends, None)).is_empty());
        trends.last_pull = Some(pull(2, 5.0));
        assert_eq!(watch.judge(reading(&trends, None)).len(), 1, "a new pull");
        // PHD2 reconnected: its count starts again, but the pull is new.
        trends.last_pull = Some(pull(1, 1.0));
        assert_eq!(
            watch.judge(reading(&trends, None)).len(),
            1,
            "a pull after a reconnect"
        );
    }

    #[test]
    fn nothing_is_told_while_the_guider_is_not_guiding() {
        let mut trends = snapshot(Some(drift(0.8, 0.9)), None);
        trends.last_pull = Some(GuidePull {
            episode: 1,
            axis: GuideAxis::Dec,
            direction: PulseDirection::South,
            from_px: 12.0,
            to_px: 36.1,
            corrections: 4,
            at_secs: NEWEST_STEP_SECS,
        });
        let mut watch = GuideInsightWatch::new();
        let mut stopped = reading(&trends, None);
        stopped.guiding = false;
        assert!(watch.judge(stopped).is_empty());
        assert_eq!(
            watch.judge(reading(&trends, None)).len(),
            2,
            "told once guiding is back"
        );
    }

    #[test]
    fn a_pull_from_before_the_run_is_not_told() {
        let mut trends = snapshot(None, None);
        trends.last_pull = Some(GuidePull {
            episode: 1,
            axis: GuideAxis::Dec,
            direction: PulseDirection::South,
            from_px: 12.0,
            to_px: 36.1,
            corrections: 4,
            at_secs: NEWEST_STEP_SECS - 3600.0,
        });
        assert!(GuideInsightWatch::new()
            .judge(reading(&trends, None))
            .is_empty());
    }
}
