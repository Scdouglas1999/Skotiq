//! Image Grading: per-frame Pass/Reject decision based on HFR,
//! eccentricity, and star count.
//!
//! `frame_quality_assessment_service.dart` is advisory only — it tags frames
//! as Good / Needs Review / Poor but never moves them off-disk, so bad frames
//! stay mixed with good ones until the user culls them by hand.
//! `ImageQualityCheck` is the real-time gate: captures exceeding the
//! configured thresholds are routed to a `Reject/` subfolder, excluded from
//! the per-filter integration-budget accounting, and surfaced in the run
//! dashboard's quality panel.
//!
//! ## Design notes
//!
//! * **Per-node toggle**: `ExposureConfig.quality_check` overrides the
//!   global settings, so an operator can disable grading on a specific
//!   smart-exposure burst while keeping it active globally.
//! * **Baseline computation**: `hfr_baseline_percent` compares the current
//!   frame's HFR against the median of the recent accepted frames of its
//!   target and filter. This catches a frame that went soft or trailed
//!   against its neighbors where an absolute threshold set for the whole
//!   night does not (3.15 px next to 2.0 px frames is bad; 3.15 px on a
//!   night of poor seeing is not).
//! * **Consecutive-reject notice**: 3 in a row tells the operator once for
//!   that streak, because no amount of averaging will fix a systematic
//!   failure (focus walked off, cloud bank moved through, dome failed to
//!   slave). It never pauses, stops or parks the run (owner decision
//!   2026-10-06); the frames are still graded and the rejects kept.
//! * **A metric never taken grades Pass.** When a measurement is `None`
//!   (detection did not run, `measure_light_frame` found no HFR) the frame
//!   passes rather than rejecting: a missing measurement is not a known-bad
//!   frame, and narrowband on a dim nebula legitimately defeats the detector.
//! * **…but a measured zero is evidence.** `star_count: Some(0)` is not
//!   absence: the detector ran on a light frame and found nothing. Every
//!   other metric is then `None` by construction, so every configured gate
//!   would be skipped and a clouded-out or badly trailed frame would pass on
//!   the strength of having been unmeasurable. See `grade_frame`.
//! * **Relative by default.** The app ships the absolute limits (HFR px,
//!   eccentricity, star-count floor) off and the relative ones on: HFR,
//!   eccentricity and star count each against the recent accepted frames of
//!   the same target and filter (owner rule 2026-11-16: never grade off
//!   absolutes by default). A soft-seeing night then keeps its frames, and a
//!   frame that went soft, elongated or lost its stars against its neighbors
//!   is still rejected.
//! * **Star count against the frame's own baseline.** The count a sky gives
//!   depends on the field, filter, exposure and altitude, so a fixed floor
//!   either never fires or rejects a sparse field. The baseline is the median
//!   of the recent accepted frames of the same target and filter, scaled to
//!   the frame's airmass (see [`super::filter_baseline`]); a frame that keeps
//!   too small a fraction of it lost its stars to an obstruction, cloud,
//!   trailing or a missed slew.

use serde::{Deserialize, Serialize};

/// Default number of accepted frames blended into the baseline before the
/// `hfr_baseline_percent` check becomes active.
pub const DEFAULT_HFR_BASELINE_WINDOW: usize = 5;

/// Accepted frames of one target and filter whose median star count becomes
/// that pair's baseline. Kept short because filters are often interleaved one
/// frame at a time, so each pair fills slowly.
pub const STAR_COUNT_BASELINE_WINDOW: usize = 3;

/// The star-count drop the app grades with whenever a star-count floor is
/// set: a frame keeping less than half of its baseline count is rejected.
pub const DEFAULT_STAR_COUNT_DROP_PERCENT: f64 = 50.0;

/// The absolute eccentricity limit offered when an operator turns the
/// absolute check on. The app ships it off; [`DEFAULT_ECCENTRICITY_BASELINE_PERCENT`]
/// is the shape check that runs by default.
///
/// Chosen from the owner's frames (10" f/4 Newtonian,
/// `test-fixtures/rig-2026-09-14`), measured by the grader itself. In focus:
/// 0.51, 0.54 and 0.68 on the full frames, 0.66 and 0.77 on the 1024 px
/// crops. Trailed by a dead guider: 0.82, 0.83 and 0.97 on the crops, 0.83,
/// 0.85 and 0.97 on the full frames. 0.7 would reject an in-focus frame;
/// 0.8 (a 1.67:1 axis ratio) passes every in-focus frame and still rejects
/// every trailed one.
pub const DEFAULT_ECCENTRICITY_THRESHOLD: f64 = 0.8;

/// How much longer than its baseline's a frame's stars may be before it is
/// rejected, in percent of the axis ratio (see [`elongation`]): the default of
/// the Dart setting `imageGradingEccentricityBaselinePercent`.
///
/// From the same frames: in focus 0.51 to 0.68 (1.16:1 to 1.36:1), trailed
/// 0.82 to 0.97 (1.75:1 to 4.1:1). Against an in-focus baseline of about 0.55
/// (1.20:1), +40% is a 1.68:1 limit (eccentricity 0.80): it keeps the roundest
/// and the softest in-focus frames and rejects every trailed one.
pub const DEFAULT_ECCENTRICITY_BASELINE_PERCENT: f64 = 40.0;

/// A star's long axis over its short axis, from its eccentricity
/// `sqrt(1 - (b/a)^2)`.
///
/// The relative shape check compares this and not the eccentricity itself:
/// eccentricity is bounded by 1 (and the detector stops at
/// `skotiq_imaging::DETECTION_MAX_ECCENTRICITY`), so a percent above a baseline
/// of 0.68 or more can never be reached, while the axis ratio grows without
/// bound as a smear lengthens.
pub fn elongation(eccentricity: f64) -> f64 {
    let e = eccentricity.clamp(0.0, 0.999_999);
    1.0 / (1.0 - e * e).sqrt()
}

/// Per-burst image-grading thresholds.
///
/// All fields are `Option` so an operator can enable just the checks they
/// want — absolute HFR alone, or only the baseline-relative check, or both.
/// `max_consecutive_rejects` is required (`u32`); zero (or `u32::MAX`)
/// turns the streak notice off while keeping the per-frame check.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ImageQualityCheck {
    /// Reject if HFR exceeds this absolute pixel value.
    pub hfr_threshold: Option<f64>,
    /// Reject if HFR exceeds `baseline * (1 + percent / 100)`. Baseline
    /// is the median HFR of the recent accepted frames of the same target and
    /// filter (see [`super::filter_baseline`]), or of the run's first
    /// `DEFAULT_HFR_BASELINE_WINDOW` accepted frames of that filter until the
    /// target has one.
    pub hfr_baseline_percent: Option<f64>,
    /// Reject if the eccentricity (axis-ratio derived measure of star
    /// roundness) exceeds this value. 0.6 is a 1.25:1 smear (tight guiding
    /// gone soft); 0.8 is a 1.7:1 smear (a gust or a dropped correction).
    /// The star detector measures up to
    /// `skotiq_imaging::DETECTION_MAX_ECCENTRICITY` (0.95, a ~3:1 smear)
    /// before treating a source as a satellite trail rather than a star, so
    /// any threshold below that is genuinely reachable.
    pub eccentricity_threshold: Option<f64>,
    /// Reject if the stars' axis ratio ([`elongation`]) exceeds the
    /// baseline's by more than this percent, the baseline being the recent
    /// accepted frames of the same target and filter, of any exposure length
    /// (see [`super::filter_baseline`]). Skipped until there is a baseline.
    #[serde(default)]
    pub eccentricity_baseline_percent: Option<f64>,
    /// Reject if star count drops below this floor. Trips when clouds
    /// roll in or the dome slit drifts off-target.
    pub star_count_min: Option<u32>,
    /// Reject if the star count falls more than this percent below the
    /// baseline of the same target and filter (50 = fewer than half the
    /// baseline's stars). See [`super::filter_baseline::FilterBaseline`].
    #[serde(default)]
    pub star_count_drop_percent: Option<f64>,
    /// Reject if the guide error during the exposure, the RMS distance of the
    /// guide star from its mean position over the guide steps the guider sent
    /// while the shutter was open, exceeds this many arcseconds. Skipped with
    /// fewer than [`super::MIN_GUIDE_STEPS`] steps (a frame of a few seconds)
    /// or without a guider.
    #[serde(default)]
    pub guide_rms_limit_arcsec: Option<f64>,
    /// Reject if the guide star moved more than this many arcseconds from its
    /// mean position at any guide step during the exposure. Same steps as
    /// `guide_rms_limit_arcsec`.
    #[serde(default)]
    pub guide_peak_limit_arcsec: Option<f64>,
    /// Notify the operator once when this many frames in a row have been
    /// rejected. The run carries on. Counter resets to 0 on each accepted
    /// frame, so a later streak is notified again.
    pub max_consecutive_rejects: u32,
}

impl Default for ImageQualityCheck {
    fn default() -> Self {
        Self {
            hfr_threshold: None,
            hfr_baseline_percent: None,
            eccentricity_threshold: None,
            eccentricity_baseline_percent: None,
            star_count_min: None,
            star_count_drop_percent: None,
            guide_rms_limit_arcsec: None,
            guide_peak_limit_arcsec: None,
            max_consecutive_rejects: 3,
        }
    }
}

impl ImageQualityCheck {
    /// Returns true iff at least one quality threshold is configured.
    /// An all-`None` check is functionally a no-op and `grade_frame`
    /// returns `Pass` immediately without doing any work.
    pub fn is_active(&self) -> bool {
        self.hfr_threshold.is_some()
            || self.hfr_baseline_percent.is_some()
            || self.eccentricity_threshold.is_some()
            || self.eccentricity_baseline_percent.is_some()
            || self.star_count_min.is_some()
            || self.star_count_drop_percent.is_some()
            || self.guide_rms_limit_arcsec.is_some()
            || self.guide_peak_limit_arcsec.is_some()
    }
}

/// Outcome of grading a single frame.
#[derive(Debug, Clone, PartialEq)]
pub enum FrameGrade {
    /// Frame passes all configured checks.
    Pass,
    /// Frame fails at least one check. The numeric fields are carried through
    /// so the dashboard panel can show the measured values beside the reason.
    Reject {
        reason: RejectReason,
        hfr: Option<f64>,
        eccentricity: Option<f64>,
        star_count: Option<u32>,
    },
}

impl FrameGrade {
    pub fn is_pass(&self) -> bool {
        matches!(self, FrameGrade::Pass)
    }

    pub fn is_reject(&self) -> bool {
        matches!(self, FrameGrade::Reject { .. })
    }

    pub fn reject_reason(&self) -> Option<&RejectReason> {
        match self {
            FrameGrade::Pass => None,
            FrameGrade::Reject { reason, .. } => Some(reason),
        }
    }
}

/// The check that rejected a frame, with the values it compared. Code that
/// acts on a reject matches this; the operator's sentence is its `Display`.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(tag = "check", rename_all = "snake_case")]
pub enum RejectReason {
    /// The detector ran on a light frame and found no stars.
    NoStars,
    /// The image's autocorrelation shows the stars as trails.
    Trailed {
        length_px: f64,
        width_px: f64,
        axis_ratio: f64,
    },
    /// HFR above the absolute limit.
    HfrAboveLimit { hfr: f64, limit: f64 },
    /// HFR above the baseline by more than the allowed percent.
    HfrAboveBaseline {
        hfr: f64,
        baseline: f64,
        percent: f64,
        limit: f64,
    },
    /// Stars elongated past the eccentricity limit.
    Eccentricity { eccentricity: f64, limit: f64 },
    /// Stars elongated past the baseline by more than the allowed percent.
    /// `eccentricity` and `baseline` are eccentricities; the percent and the
    /// limit apply to their axis ratios ([`elongation`]).
    EccentricityAboveBaseline {
        eccentricity: f64,
        baseline: f64,
        percent: f64,
        /// The longest axis ratio the frame could have had.
        limit_ratio: f64,
    },
    /// Fewer stars than the configured floor.
    StarCountBelowMinimum { count: u32, minimum: u32 },
    /// Too small a fraction of the target and filter's baseline star count.
    StarCountBelowBaseline {
        count: u32,
        baseline: f64,
        drop_percent: f64,
    },
    /// The guide error during the exposure, RMS over its guide steps, was
    /// above the limit. Arcseconds.
    GuideRmsAboveLimit {
        rms_arcsec: f64,
        peak_arcsec: f64,
        steps: u32,
        limit_arcsec: f64,
    },
    /// The guide star moved farther than the limit from its mean position
    /// during the exposure. Arcseconds.
    GuidePeakAboveLimit {
        rms_arcsec: f64,
        peak_arcsec: f64,
        steps: u32,
        limit_arcsec: f64,
    },
    /// The mount moved on its own or lost its position while the frame was
    /// exposing.
    MountMoved,
    /// The mount stopped tracking while the frame was exposing.
    TrackingStopped,
    /// The mount was not tracking when the exposure ended.
    NotTrackingAtEnd,
}

impl RejectReason {
    /// The frame kept too few stars: a floor, its baseline, or none at all.
    pub fn lost_stars(&self) -> bool {
        matches!(
            self,
            RejectReason::NoStars
                | RejectReason::StarCountBelowMinimum { .. }
                | RejectReason::StarCountBelowBaseline { .. }
        )
    }

    /// A star-count check rejected a frame that did have stars.
    pub fn star_count_low(&self) -> bool {
        matches!(
            self,
            RejectReason::StarCountBelowMinimum { .. }
                | RejectReason::StarCountBelowBaseline { .. }
        )
    }

    /// The frame's stars are not points: elongated or trailed.
    pub fn stars_trailed(&self) -> bool {
        matches!(
            self,
            RejectReason::Trailed { .. }
                | RejectReason::Eccentricity { .. }
                | RejectReason::EccentricityAboveBaseline { .. }
        )
    }
}

impl std::fmt::Display for RejectReason {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match *self {
            RejectReason::GuideRmsAboveLimit {
                rms_arcsec,
                peak_arcsec,
                steps,
                limit_arcsec,
            } => write!(
                f,
                "guide error {rms_arcsec:.1} arcsec RMS during the exposure (peak \
                 {peak_arcsec:.1} arcsec over {steps} guide steps); limit {limit_arcsec:.1} arcsec RMS"
            ),
            RejectReason::GuidePeakAboveLimit {
                rms_arcsec,
                peak_arcsec,
                steps,
                limit_arcsec,
            } => write!(
                f,
                "the guide star moved {peak_arcsec:.1} arcsec during the exposure \
                 ({rms_arcsec:.1} arcsec RMS over {steps} guide steps); limit {limit_arcsec:.1} arcsec"
            ),
            RejectReason::NoStars => f.write_str(
                "no stars detected — frame quality is unmeasurable (clouds, trailing, \
                 off-target slew, or an obstructed aperture)",
            ),
            RejectReason::Trailed {
                length_px,
                width_px,
                axis_ratio,
            } => write!(
                f,
                "stars trailed: {length_px:.0} px long and {width_px:.0} px wide \
                 ({axis_ratio:.1}:1, limit {:.0}:1)",
                skotiq_imaging::TRAIL_MIN_AXIS_RATIO
            ),
            RejectReason::HfrAboveLimit { hfr, limit } => {
                write!(
                    f,
                    "HFR {hfr:.2} px exceeds absolute threshold {limit:.2} px"
                )
            }
            RejectReason::HfrAboveBaseline {
                hfr,
                baseline,
                percent,
                limit,
            } => write!(
                f,
                "HFR {hfr:.2} px exceeds baseline {baseline:.2} px + {percent:.0}% \
                 (limit {limit:.2} px)"
            ),
            RejectReason::Eccentricity {
                eccentricity,
                limit,
            } => write!(
                f,
                "eccentricity {eccentricity:.2} exceeds threshold {limit:.2}"
            ),
            RejectReason::EccentricityAboveBaseline {
                eccentricity,
                baseline,
                percent,
                limit_ratio,
            } => {
                let ratio = elongation(eccentricity);
                let baseline_ratio = elongation(baseline);
                write!(
                    f,
                    "stars {ratio:.2}:1 long (eccentricity {eccentricity:.2}), {:.0}% longer than \
                     this filter's baseline {baseline_ratio:.2}:1 (eccentricity {baseline:.2}); \
                     limit +{percent:.0}% ({limit_ratio:.2}:1)",
                    100.0 * (ratio / baseline_ratio - 1.0)
                )
            }
            RejectReason::StarCountBelowMinimum { count, minimum } => write!(
                f,
                "star count {count} below minimum {minimum} (possible obstruction or cloud, \
                 or an off-target frame)"
            ),
            RejectReason::StarCountBelowBaseline {
                count,
                baseline,
                drop_percent,
            } => write!(
                f,
                "star count {count} is {:.0}% of this filter's baseline {baseline:.0} \
                 (limit {:.0}%; possible obstruction or cloud, trailing, or an off-target frame)",
                100.0 * f64::from(count) / baseline,
                100.0 - drop_percent
            ),
            RejectReason::MountMoved => {
                f.write_str("the mount moved on its own or lost its position during this exposure")
            }
            RejectReason::TrackingStopped => {
                f.write_str("the mount stopped tracking during this exposure")
            }
            RejectReason::NotTrackingAtEnd => {
                f.write_str("the mount was not tracking at the end of this exposure")
            }
        }
    }
}

/// Measured frame quality metrics. Filled by the post-exposure
/// star-detection pipeline before grading is invoked.
#[derive(Debug, Clone, Copy, Default)]
pub struct FrameMetrics {
    /// Median half-flux radius across detected stars, pixels. `None`
    /// when star detection failed entirely (no stars to measure).
    pub hfr: Option<f64>,
    /// Median eccentricity (0.0 = perfectly round). `None` when not
    /// computed.
    pub eccentricity: Option<f64>,
    /// Number of detected stars. `None` when detection didn't run.
    pub star_count: Option<u32>,
    /// Star trailing measured from the image's autocorrelation, which sees
    /// streaks the star detector discards. `None` when not measured.
    pub trail: Option<skotiq_imaging::FrameTrail>,
    /// The guide error during the exposure. `None` without a guider, or with
    /// too few guide steps to judge.
    pub guide: Option<super::GuideExcursion>,
}

/// The baselines of a frame's target and filter: the medians of its recent
/// accepted frames. Each is `None` until that pair has one, and the check
/// against it is then skipped.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct FrameBaselines {
    pub hfr: Option<f64>,
    /// Scaled to the airmass of the frame being judged.
    pub star_count: Option<f64>,
    pub eccentricity: Option<f64>,
}

/// Grade a frame against the configured thresholds.
///
/// Returns `Pass` when no check is active, when metrics were never measured
/// (honest-ignorance rule), or when every active check passes. Returns
/// `Reject` naming the first failing check, and for a
/// light frame whose star count was *measured* as zero.
///
/// `hfr_baseline` is the HFR the frame is compared with; `None` skips the
/// baseline check.
pub fn grade_frame(
    check: &ImageQualityCheck,
    metrics: &FrameMetrics,
    hfr_baseline: Option<f64>,
) -> FrameGrade {
    grade_frame_with_baselines(
        check,
        metrics,
        &FrameBaselines {
            hfr: hfr_baseline,
            ..FrameBaselines::default()
        },
    )
}

/// [`grade_frame`] with every baseline of the frame's target and filter.
/// This is the one grader of a run's frames: its verdict is what the run
/// keeps, where the file goes, and what every screen shows.
pub fn grade_frame_with_baselines(
    check: &ImageQualityCheck,
    metrics: &FrameMetrics,
    baselines: &FrameBaselines,
) -> FrameGrade {
    if !check.is_active() {
        return FrameGrade::Pass;
    }

    // Zero measured stars. This runs first because when the detector found
    // nothing, every other metric is `None` and every gate below would be
    // skipped — the frame would then pass *because* it was unmeasurable,
    // which is the failure mode this gate exists to prevent. A clouded-out
    // frame, a frame trailed past the detector's streak ceiling, a closed
    // dust cap and a slew that landed off-target all land here.
    //
    // `Some(0)` and `None` are emphatically different: `None` means the
    // detector never ran (the caller skips it for darks/flats/bias) and
    // stays honest ignorance, while `Some(0)` is a measurement.
    // The exposure instruction only grades light frames, so a calibration burst
    // can never reach this branch.
    if metrics.star_count == Some(0) {
        return FrameGrade::Reject {
            reason: RejectReason::NoStars,
            hfr: metrics.hfr,
            eccentricity: metrics.eccentricity,
            star_count: Some(0),
        };
    }

    // Trailing, when shape grading is on. A trailed frame defeats the star
    // measurements below: the detector drops streaks longer than about 3:1,
    // so the eccentricity and HFR are taken over compact fragments and faint
    // stars and read like a good frame's.
    let shape_graded =
        check.eccentricity_threshold.is_some() || check.eccentricity_baseline_percent.is_some();
    if let (true, Some(trail)) = (shape_graded, metrics.trail) {
        if trail.is_trailed() {
            return FrameGrade::Reject {
                reason: RejectReason::Trailed {
                    length_px: trail.length_px,
                    width_px: trail.width_px,
                    axis_ratio: trail.axis_ratio(),
                },
                hfr: metrics.hfr,
                eccentricity: metrics.eccentricity,
                star_count: metrics.star_count,
            };
        }
    }

    // The guide error while the shutter was open. It is measured apart from
    // the stars, so it also catches a frame whose stars are too few or too
    // nebulous to measure a shape.
    if let Some(guide) = metrics.guide {
        let reason = match (check.guide_rms_limit_arcsec, check.guide_peak_limit_arcsec) {
            (Some(limit), _) if limit > 0.0 && guide.rms_arcsec > limit => {
                Some(RejectReason::GuideRmsAboveLimit {
                    rms_arcsec: guide.rms_arcsec,
                    peak_arcsec: guide.peak_arcsec,
                    steps: guide.steps,
                    limit_arcsec: limit,
                })
            }
            (_, Some(limit)) if limit > 0.0 && guide.peak_arcsec > limit => {
                Some(RejectReason::GuidePeakAboveLimit {
                    rms_arcsec: guide.rms_arcsec,
                    peak_arcsec: guide.peak_arcsec,
                    steps: guide.steps,
                    limit_arcsec: limit,
                })
            }
            _ => None,
        };
        if let Some(reason) = reason {
            return FrameGrade::Reject {
                reason,
                hfr: metrics.hfr,
                eccentricity: metrics.eccentricity,
                star_count: metrics.star_count,
            };
        }
    }

    // Absolute HFR. Only fires when HFR is actually measured — a None
    // hfr means star detection didn't return any stars, which is a
    // legitimate "we don't know" rather than a known-bad signal.
    if let (Some(threshold), Some(hfr)) = (check.hfr_threshold, metrics.hfr) {
        if hfr > threshold {
            return FrameGrade::Reject {
                reason: RejectReason::HfrAboveLimit {
                    hfr,
                    limit: threshold,
                },
                hfr: Some(hfr),
                eccentricity: metrics.eccentricity,
                star_count: metrics.star_count,
            };
        }
    }

    // Baseline-relative HFR. Only fires when both the current HFR and
    // the baseline are known. baseline_percent is in % (50 = 1.5x).
    if let (Some(pct), Some(hfr), Some(baseline)) =
        (check.hfr_baseline_percent, metrics.hfr, baselines.hfr)
    {
        if baseline > 0.0 {
            let limit = baseline * (1.0 + pct / 100.0);
            if hfr > limit {
                return FrameGrade::Reject {
                    reason: RejectReason::HfrAboveBaseline {
                        hfr,
                        baseline,
                        percent: pct,
                        limit,
                    },
                    hfr: Some(hfr),
                    eccentricity: metrics.eccentricity,
                    star_count: metrics.star_count,
                };
            }
        }
    }

    if let (Some(threshold), Some(ecc)) = (check.eccentricity_threshold, metrics.eccentricity) {
        if ecc > threshold {
            return FrameGrade::Reject {
                reason: RejectReason::Eccentricity {
                    eccentricity: ecc,
                    limit: threshold,
                },
                hfr: metrics.hfr,
                eccentricity: Some(ecc),
                star_count: metrics.star_count,
            };
        }
    }

    // Star shape against the baseline, compared as axis ratios.
    if let (Some(pct), Some(ecc), Some(baseline)) = (
        check.eccentricity_baseline_percent,
        metrics.eccentricity,
        baselines.eccentricity,
    ) {
        let limit_ratio = elongation(baseline) * (1.0 + pct / 100.0);
        if elongation(ecc) > limit_ratio {
            return FrameGrade::Reject {
                reason: RejectReason::EccentricityAboveBaseline {
                    eccentricity: ecc,
                    baseline,
                    percent: pct,
                    limit_ratio,
                },
                hfr: metrics.hfr,
                eccentricity: Some(ecc),
                star_count: metrics.star_count,
            };
        }
    }

    // Star count floor.
    if let (Some(min), Some(count)) = (check.star_count_min, metrics.star_count) {
        if count < min {
            return FrameGrade::Reject {
                reason: RejectReason::StarCountBelowMinimum {
                    count,
                    minimum: min,
                },
                hfr: metrics.hfr,
                eccentricity: metrics.eccentricity,
                star_count: Some(count),
            };
        }
    }

    // Star count against this target and filter's baseline.
    if let (Some(pct), Some(count), Some(baseline)) = (
        check.star_count_drop_percent,
        metrics.star_count,
        baselines.star_count,
    ) {
        let limit = baseline * (1.0 - pct / 100.0);
        if baseline > 0.0 && f64::from(count) < limit {
            return FrameGrade::Reject {
                reason: RejectReason::StarCountBelowBaseline {
                    count,
                    baseline,
                    drop_percent: pct,
                },
                hfr: metrics.hfr,
                eccentricity: metrics.eccentricity,
                star_count: Some(count),
            };
        }
    }

    FrameGrade::Pass
}

/// Star-count and HFR baselines of a run, one per target and filter. See
/// [`super::filter_baseline`].
pub type StarCountBaselines = super::filter_baseline::FilterBaselines;

/// The HFR a frame is graded against until its own target and filter have a
/// baseline: the median of the first [`DEFAULT_HFR_BASELINE_WINDOW`] accepted
/// frames, fixed from then on, so it keeps saying how the frames compare
/// with the start of the session.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct FirstFramesHfr {
    samples: Vec<f64>,
    fixed: Option<f64>,
}

impl FirstFramesHfr {
    /// Add an accepted frame's HFR. A missing or non-positive HFR is not a
    /// measurement and is left out.
    pub fn record(&mut self, hfr: Option<f64>) {
        if self.fixed.is_some() {
            return;
        }
        let Some(hfr) = hfr.filter(|h| h.is_finite() && *h > 0.0) else {
            return;
        };
        self.samples.push(hfr);
        if self.samples.len() >= DEFAULT_HFR_BASELINE_WINDOW {
            self.samples.sort_by(f64::total_cmp);
            let mid = self.samples.len() / 2;
            self.fixed = Some(if self.samples.len() % 2 == 1 {
                self.samples[mid]
            } else {
                (self.samples[mid - 1] + self.samples[mid]) / 2.0
            });
            self.samples.clear();
        }
    }

    /// The median, once the first frames are in.
    pub fn hfr(&self) -> Option<f64> {
        self.fixed
    }
}

/// A run's [`FirstFramesHfr`], one per filter and exposure class: stars
/// through Ha are larger than through L, and a long exposure averages more
/// seeing and guiding into each star than a short one, so a frame is compared
/// only with first frames of its own filter and length (see
/// [`super::filter_baseline::exposure_class`]).
#[derive(Debug, Clone, Default)]
pub struct FirstFramesHfrByFilter(std::collections::HashMap<String, FirstFramesHfr>);

impl FirstFramesHfrByFilter {
    /// Frames taken with no filter named share one reference per length.
    fn key(filter: Option<&str>, exposure_secs: Option<f64>) -> String {
        super::filter_baseline::filter_baseline_key(None, filter, exposure_secs)
    }

    pub fn hfr(&self, filter: Option<&str>, exposure_secs: Option<f64>) -> Option<f64> {
        self.0.get(&Self::key(filter, exposure_secs))?.hfr()
    }

    pub fn record(&mut self, filter: Option<&str>, exposure_secs: Option<f64>, hfr: Option<f64>) {
        self.0
            .entry(Self::key(filter, exposure_secs))
            .or_default()
            .record(hfr);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stars(star_count: Option<f64>) -> FrameBaselines {
        FrameBaselines {
            star_count,
            ..FrameBaselines::default()
        }
    }

    #[test]
    fn inactive_check_always_passes() {
        let check = ImageQualityCheck::default();
        assert!(!check.is_active());
        let metrics = FrameMetrics {
            hfr: Some(5.0),
            eccentricity: Some(0.9),
            star_count: Some(2),
            trail: None,
            guide: None,
        };
        let grade = grade_frame(&check, &metrics, None);
        assert_eq!(grade, FrameGrade::Pass);
    }

    #[test]
    fn absolute_hfr_rejects_above_threshold() {
        let check = ImageQualityCheck {
            hfr_threshold: Some(4.0),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: Some(5.2),
            ..Default::default()
        };
        match grade_frame(&check, &metrics, None) {
            FrameGrade::Reject { reason, hfr, .. } => {
                assert_eq!(
                    reason,
                    RejectReason::HfrAboveLimit {
                        hfr: 5.2,
                        limit: 4.0
                    }
                );
                assert_eq!(
                    reason.to_string(),
                    "HFR 5.20 px exceeds absolute threshold 4.00 px"
                );
                assert_eq!(hfr, Some(5.2));
            }
            other => panic!("expected Reject, got {:?}", other),
        }
    }

    #[test]
    fn absolute_hfr_passes_at_or_below_threshold() {
        let check = ImageQualityCheck {
            hfr_threshold: Some(4.0),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: Some(3.99),
            ..Default::default()
        };
        assert_eq!(grade_frame(&check, &metrics, None), FrameGrade::Pass);
        let metrics_exact = FrameMetrics {
            hfr: Some(4.0),
            ..Default::default()
        };
        assert_eq!(
            grade_frame(&check, &metrics_exact, None),
            FrameGrade::Pass,
            "exact threshold should pass (strict > comparison)"
        );
    }

    #[test]
    fn baseline_check_fires_with_percent_above_limit() {
        let check = ImageQualityCheck {
            hfr_baseline_percent: Some(50.0),
            ..Default::default()
        };
        // Baseline 2.0 + 50% => limit 3.0
        let metrics_pass = FrameMetrics {
            hfr: Some(2.8),
            ..Default::default()
        };
        let metrics_fail = FrameMetrics {
            hfr: Some(3.1),
            ..Default::default()
        };
        assert_eq!(
            grade_frame(&check, &metrics_pass, Some(2.0)),
            FrameGrade::Pass
        );
        assert!(grade_frame(&check, &metrics_fail, Some(2.0)).is_reject());
    }

    #[test]
    fn baseline_check_skipped_when_baseline_not_yet_established() {
        let check = ImageQualityCheck {
            hfr_baseline_percent: Some(50.0),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: Some(99.0),
            ..Default::default()
        };
        // No baseline => skip baseline-relative check.
        assert_eq!(grade_frame(&check, &metrics, None), FrameGrade::Pass);
    }

    #[test]
    fn elongated_frame_above_threshold_is_rejected() {
        // The capture pipeline measures per-frame eccentricity from star shape
        // moments, so a trailed frame above the configured threshold is culled.
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(0.7),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: Some(2.4),
            eccentricity: Some(0.85),
            star_count: Some(150),
            trail: None,
            guide: None,
        };
        match grade_frame(&check, &metrics, None) {
            FrameGrade::Reject {
                reason,
                eccentricity,
                ..
            } => {
                assert!(
                    matches!(reason, RejectReason::Eccentricity { .. }),
                    "{reason:?}"
                );
                assert_eq!(eccentricity, Some(0.85));
            }
            other => panic!("expected Reject for trailed frame, got {:?}", other),
        }
    }

    #[test]
    fn round_frame_passes_eccentricity_gate() {
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(0.7),
            ..Default::default()
        };
        // A well-guided round frame (low ecc) must pass.
        let metrics = FrameMetrics {
            hfr: Some(2.1),
            eccentricity: Some(0.18),
            star_count: Some(220),
            trail: None,
            guide: None,
        };
        assert_eq!(grade_frame(&check, &metrics, None), FrameGrade::Pass);
        // Exact threshold passes (strict > comparison).
        let metrics_exact = FrameMetrics {
            eccentricity: Some(0.7),
            ..Default::default()
        };
        assert_eq!(
            grade_frame(&check, &metrics_exact, None),
            FrameGrade::Pass,
            "exact threshold should pass (strict > comparison)"
        );
    }

    #[test]
    fn unmeasured_eccentricity_does_not_reject() {
        // Honest-absence path: when too few reliable stars were available to
        // form a stable median, the detector reports None. The gate must NOT
        // reject on no evidence — None is "unknown", not "bad". (The
        // measured-zero-stars gate covers the genuinely-empty-frame case.)
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(0.5),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: Some(2.5),
            eccentricity: None,
            star_count: Some(120),
            trail: None,
            guide: None,
        };
        assert_eq!(
            grade_frame(&check, &metrics, None),
            FrameGrade::Pass,
            "an unmeasured eccentricity must not produce a no-evidence reject"
        );
    }

    #[test]
    fn measured_zero_stars_is_rejected_even_with_only_an_eccentricity_gate() {
        // The shape this closes: the operator configured the eccentricity
        // gate and nothing else, the frame came back with no stars, so HFR
        // and eccentricity were both None and every gate was skipped. The
        // frame that most needed culling was the one that passed.
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(0.8),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: None,
            eccentricity: None,
            star_count: Some(0),
            trail: None,
            guide: None,
        };
        match grade_frame(&check, &metrics, None) {
            FrameGrade::Reject {
                reason, star_count, ..
            } => {
                assert_eq!(reason, RejectReason::NoStars);
                assert_eq!(star_count, Some(0));
            }
            other => panic!(
                "expected Reject for a starless light frame, got {:?}",
                other
            ),
        }
    }

    #[test]
    fn unmeasured_star_count_is_still_honest_absence() {
        // The counterpart invariant: `None` must keep passing. This is the
        // path calibration frames and detector failures take, and turning it
        // into a reject would dump whole dark/flat bursts into Reject/.
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(0.8),
            star_count_min: Some(20),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: None,
            eccentricity: None,
            star_count: None,
            trail: None,
            guide: None,
        };
        assert_eq!(grade_frame(&check, &metrics, None), FrameGrade::Pass);
    }

    #[test]
    fn star_count_minimum() {
        let check = ImageQualityCheck {
            star_count_min: Some(50),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            star_count: Some(20),
            ..Default::default()
        };
        match grade_frame(&check, &metrics, None) {
            FrameGrade::Reject { reason, .. } => {
                assert_eq!(
                    reason,
                    RejectReason::StarCountBelowMinimum {
                        count: 20,
                        minimum: 50
                    }
                );
            }
            other => panic!("expected Reject, got {:?}", other),
        }
    }

    #[test]
    fn missing_metrics_are_treated_as_unknown_not_bad() {
        // No HFR measured, but threshold configured: the check is skipped
        // (we don't know, so we don't reject).
        let check = ImageQualityCheck {
            hfr_threshold: Some(2.0),
            star_count_min: Some(100),
            ..Default::default()
        };
        let metrics = FrameMetrics::default();
        assert_eq!(grade_frame(&check, &metrics, None), FrameGrade::Pass);
    }

    #[test]
    fn first_check_failing_short_circuits() {
        // HFR fails before star_count_min would; reason should be HFR.
        let check = ImageQualityCheck {
            hfr_threshold: Some(2.0),
            star_count_min: Some(100),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            hfr: Some(5.0),
            star_count: Some(10),
            ..Default::default()
        };
        let grade = grade_frame(&check, &metrics, None);
        match grade {
            FrameGrade::Reject { reason, .. } => {
                assert!(
                    matches!(reason, RejectReason::HfrAboveLimit { .. }),
                    "{reason:?}"
                );
            }
            other => panic!("expected Reject, got {:?}", other),
        }
    }

    #[test]
    fn baseline_finalizes_at_window_size() {
        let mut first = FirstFramesHfr::default();

        for hfr in [2.0, 2.1, 1.9, 2.2] {
            first.record(Some(hfr));
        }
        assert!(
            first.hfr().is_none(),
            "baseline shouldn't lock until {} samples",
            DEFAULT_HFR_BASELINE_WINDOW
        );

        first.record(Some(2.0));
        let b = first
            .hfr()
            .expect("baseline should be set after window fills");
        assert!(
            (b - 2.0).abs() < f64::EPSILON,
            "median of [1.9,2.0,2.0,2.1,2.2] = 2.0; got {}",
            b
        );
    }

    #[test]
    fn baseline_does_not_drift_after_locked() {
        let mut first = FirstFramesHfr::default();
        for _ in 0..5 {
            first.record(Some(2.0));
        }
        for _ in 0..10 {
            first.record(Some(5.0));
        }
        assert_eq!(
            first.hfr(),
            Some(2.0),
            "baseline must stay fixed once locked"
        );
    }

    // Pixels-to-verdict wiring.
    //
    // Everything above hand-builds `FrameMetrics`, which cannot catch the
    // real defect: the metrics the capture loop actually assembles came
    // from a detector that discarded every trailed star before it could be
    // measured, so `grade_frame` was handed `None` and passed the frame.
    // These tests drive the chain the bridge's `measure_light_frame` runs —
    // `detect_stars(StarDetectionConfig::default())` → `measure_frame_shape_from`
    // → `FrameMetrics` → `grade_frame` — starting from pixels.

    /// A field of identically-smeared elliptical Gaussians on a flat
    /// background: what wind shake or a dropped guide correction does to
    /// every star in the frame at once.
    fn render_star_field(sigma_major: f64, sigma_minor: f64) -> skotiq_imaging::ImageData {
        const WIDTH: u32 = 280;
        const HEIGHT: u32 = 160;
        const BACKGROUND: f64 = 1000.0;
        const PEAK: f64 = 30000.0;
        let centers: Vec<(f64, f64)> = (0..8)
            .map(|i| (40.0 + (i % 4) as f64 * 60.0, 40.0 + (i / 4) as f64 * 60.0))
            .collect();
        let two_sx_sq = 2.0 * sigma_major * sigma_major;
        let two_sy_sq = 2.0 * sigma_minor * sigma_minor;
        let mut data = vec![BACKGROUND as u16; (WIDTH * HEIGHT) as usize];
        for y in 0..HEIGHT {
            for x in 0..WIDTH {
                let mut v = BACKGROUND;
                for &(cx, cy) in &centers {
                    let dx = x as f64 - cx;
                    let dy = y as f64 - cy;
                    v += PEAK * (-(dx * dx) / two_sx_sq - (dy * dy) / two_sy_sq).exp();
                }
                data[(y * WIDTH + x) as usize] = v.clamp(0.0, 65535.0) as u16;
            }
        }
        skotiq_imaging::ImageData::from_u16(WIDTH, HEIGHT, 1, &data)
    }

    /// Reproduce the capture loop's metric assembly for a light frame.
    fn measure_light_frame(image: &skotiq_imaging::ImageData) -> FrameMetrics {
        let config = skotiq_imaging::StarDetectionConfig::default();
        let stars = skotiq_imaging::detect_stars(image, &config);
        let shape = skotiq_imaging::measure_frame_shape_from(
            image,
            &stars,
            f64::from(config.saturation_limit),
        );
        FrameMetrics {
            hfr: shape.map(|shape| shape.hfr),
            eccentricity: shape.map(|shape| shape.eccentricity),
            star_count: Some(stars.len() as u32),
            trail: None,
            guide: None,
        }
    }

    #[test]
    fn trailed_frame_measured_from_pixels_is_rejected() {
        // 2.5:1 smear (analytic e = 0.917) — the "catastrophic tracking
        // failure" the settings screen promises the 0.8 threshold catches.
        let image = render_star_field(6.0, 2.4);
        let metrics = measure_light_frame(&image);
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(0.8),
            ..Default::default()
        };
        match grade_frame(&check, &metrics, None) {
            FrameGrade::Reject { reason, .. } => {
                assert!(
                    matches!(reason, RejectReason::Eccentricity { .. }),
                    "{reason:?}"
                );
            }
            other => panic!(
                "a trailed frame must be rejected; got {:?} from metrics {:?}",
                other, metrics
            ),
        }
    }

    #[test]
    fn round_frame_measured_from_pixels_is_accepted() {
        // The control: the same chain on a well-guided frame must not
        // reject, or the gate above would just be a frame shredder.
        let image = render_star_field(2.6, 2.5);
        let metrics = measure_light_frame(&image);
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(0.8),
            ..Default::default()
        };
        assert_eq!(
            grade_frame(&check, &metrics, None),
            FrameGrade::Pass,
            "round frame metrics {:?} must pass",
            metrics
        );
    }

    #[test]
    fn baseline_filters_nan_and_non_positive() {
        let mut first = FirstFramesHfr::default();
        for hfr in [Some(f64::NAN), Some(-1.0), Some(0.0), None] {
            first.record(hfr);
        }
        assert_eq!(
            first,
            FirstFramesHfr::default(),
            "bad samples should not be retained"
        );
    }

    /// The baseline is the MEDIAN of the first frames, whatever order they
    /// arrive in. The test above uses samples whose second- and third-smallest
    /// values are equal, so taking the wrong element of the sorted window (or
    /// averaging two of them) still gave 2.0 and passed.
    #[test]
    fn baseline_is_the_median_of_distinct_samples_in_arrival_order() {
        let mut first = FirstFramesHfr::default();
        for hfr in [3.0, 1.0, 5.0, 2.0, 4.0] {
            first.record(Some(hfr));
        }
        assert_eq!(first.hfr(), Some(3.0));
    }

    #[test]
    fn a_frame_that_lost_most_of_its_baseline_stars_is_rejected() {
        let check = ImageQualityCheck {
            star_count_min: Some(10),
            star_count_drop_percent: Some(DEFAULT_STAR_COUNT_DROP_PERCENT),
            ..Default::default()
        };
        let frame = |count| FrameMetrics {
            hfr: Some(2.5),
            eccentricity: Some(0.5),
            star_count: Some(count),
            trail: None,
            guide: None,
        };
        // A trailed sub of the NGC 891 run against its filter's ~2,100.
        match grade_frame_with_baselines(&check, &frame(351), &stars(Some(2100.0))) {
            FrameGrade::Reject {
                reason, star_count, ..
            } => {
                assert!(
                    matches!(
                        reason,
                        RejectReason::StarCountBelowBaseline { count: 351, .. }
                    ),
                    "{reason:?}"
                );
                let sentence = reason.to_string();
                assert!(sentence.starts_with("star count 351"), "{sentence}");
                assert!(sentence.contains("17%"), "{sentence}");
                assert_eq!(star_count, Some(351));
            }
            other => panic!("expected Reject, got {other:?}"),
        }
        assert!(grade_frame_with_baselines(&check, &frame(1050), &stars(Some(2100.0))).is_pass());
        assert!(grade_frame_with_baselines(&check, &frame(1049), &stars(Some(2100.0))).is_reject());
    }

    #[test]
    fn the_star_count_drop_waits_for_a_baseline() {
        let check = ImageQualityCheck {
            star_count_drop_percent: Some(50.0),
            ..Default::default()
        };
        let metrics = FrameMetrics {
            star_count: Some(3),
            ..Default::default()
        };
        assert!(grade_frame_with_baselines(&check, &metrics, &FrameBaselines::default()).is_pass());
        assert!(grade_frame(&check, &metrics, None).is_pass());
    }

    /// A per-node check saved before the star-count drop existed still loads,
    /// with the drop check off.
    #[test]
    fn a_check_without_the_drop_field_deserializes_with_it_off() {
        let check: ImageQualityCheck = serde_json::from_str(
            r#"{"hfr_threshold":3.5,"hfr_baseline_percent":null,"eccentricity_threshold":0.8,"star_count_min":10,"max_consecutive_rejects":3}"#,
        )
        .expect("old JSON loads");
        assert_eq!(check.star_count_drop_percent, None);
    }

    /// A frame exactly at a limit is accepted: the limits are maxima and
    /// minima the operator set, not values to stay strictly inside.
    #[test]
    fn a_frame_exactly_at_each_limit_passes_and_one_step_past_it_is_rejected() {
        let check = ImageQualityCheck {
            hfr_threshold: Some(4.0),
            hfr_baseline_percent: Some(50.0),
            eccentricity_threshold: Some(0.5),
            star_count_min: Some(20),
            ..Default::default()
        };
        let at_limits = FrameMetrics {
            hfr: Some(3.0),
            eccentricity: Some(0.5),
            star_count: Some(20),
            trail: None,
            guide: None,
        };
        // Baseline 2.0 + 50% = a 3.0 px limit.
        assert!(grade_frame(&check, &at_limits, Some(2.0)).is_pass());

        let past = |metrics: FrameMetrics| grade_frame(&check, &metrics, Some(2.0));
        assert!(past(FrameMetrics {
            hfr: Some(3.01),
            ..at_limits
        })
        .is_reject());
        assert!(past(FrameMetrics {
            eccentricity: Some(0.51),
            ..at_limits
        })
        .is_reject());
        assert!(past(FrameMetrics {
            star_count: Some(19),
            ..at_limits
        })
        .is_reject());
    }

    /// The NGC 891 subs a stalled mount trailed 20-25 px measured round to the
    /// star-based checks (eccentricity 0.54-0.72, thousands of "stars") and
    /// passed; the trail measurement rejects them while shape grading is on.
    #[test]
    fn a_trailed_frame_that_reads_round_is_rejected() {
        let check = ImageQualityCheck {
            eccentricity_threshold: Some(DEFAULT_ECCENTRICITY_THRESHOLD),
            ..Default::default()
        };
        let trailed = FrameMetrics {
            hfr: Some(2.4),
            eccentricity: Some(0.58),
            star_count: Some(1850),
            trail: Some(skotiq_imaging::FrameTrail {
                length_px: 24.5,
                width_px: 2.1,
                angle_deg: 21.5,
            }),
            guide: None,
        };
        let grade = grade_frame(&check, &trailed, None);
        let reason = grade.reject_reason().expect("trailed frame rejected");
        assert!(matches!(reason, RejectReason::Trailed { .. }), "{reason:?}");
        assert!(reason.to_string().starts_with("stars trailed"), "{reason}");

        let round = FrameMetrics {
            trail: Some(skotiq_imaging::FrameTrail {
                length_px: 3.4,
                width_px: 2.6,
                angle_deg: 120.0,
            }),
            ..trailed
        };
        assert!(grade_frame(&check, &round, None).is_pass());
    }

    /// The trail check belongs to shape grading: with no eccentricity limit
    /// set, a trail alone does not reject.
    #[test]
    fn the_trail_check_is_off_without_shape_grading() {
        let check = ImageQualityCheck {
            hfr_threshold: Some(3.5),
            ..Default::default()
        };
        let trailed = FrameMetrics {
            hfr: Some(2.4),
            eccentricity: Some(0.58),
            star_count: Some(1850),
            trail: Some(skotiq_imaging::FrameTrail {
                length_px: 24.5,
                width_px: 2.1,
                angle_deg: 21.5,
            }),
            guide: None,
        };
        assert!(grade_frame(&check, &trailed, None).is_pass());
    }

    /// The shape check that runs by default is relative: a frame is judged
    /// against the eccentricity of its own filter's recent accepted frames.
    #[test]
    fn eccentricity_against_the_filters_baseline() {
        let check = ImageQualityCheck {
            eccentricity_baseline_percent: Some(DEFAULT_ECCENTRICITY_BASELINE_PERCENT),
            ..Default::default()
        };
        let frame = |eccentricity| FrameMetrics {
            hfr: Some(2.5),
            eccentricity: Some(eccentricity),
            star_count: Some(900),
            trail: None,
            guide: None,
        };
        let baseline = FrameBaselines {
            eccentricity: Some(0.55),
            ..FrameBaselines::default()
        };
        // In-focus frames of 2026-09-14 pass, trailed ones are rejected.
        for in_focus in [0.51, 0.54, 0.68, 0.77] {
            assert!(
                grade_frame_with_baselines(&check, &frame(in_focus), &baseline).is_pass(),
                "{in_focus}"
            );
        }
        for trailed in [0.82, 0.85, 0.97] {
            let grade = grade_frame_with_baselines(&check, &frame(trailed), &baseline);
            let reason = grade.reject_reason().expect("trailed frame rejected");
            assert!(
                matches!(reason, RejectReason::EccentricityAboveBaseline { .. }),
                "{reason:?}"
            );
            assert!(reason.stars_trailed());
            assert!(
                reason
                    .to_string()
                    .contains("longer than this filter's baseline 1.20:1 (eccentricity 0.55)"),
                "{reason}"
            );
        }
        // No baseline yet: nothing to judge against.
        assert!(
            grade_frame_with_baselines(&check, &frame(0.97), &FrameBaselines::default()).is_pass()
        );
    }

    /// The night of 2026-12-16 (finding 20a): M42_Ha_0012, a smeared 30 s
    /// frame, measured eccentricity 0.89 against a baseline of 0.68 with the
    /// limit at +40%. As eccentricities the limit was 0.95, the detector's own
    /// ceiling, so no frame could exceed it. As axis ratios the frame's stars
    /// are 2.19:1 against 1.36:1, 61% longer, and it is rejected.
    #[test]
    fn a_smeared_frame_is_rejected_against_a_baseline_of_0_68() {
        let check = ImageQualityCheck {
            eccentricity_baseline_percent: Some(40.0),
            ..Default::default()
        };
        let baseline = FrameBaselines {
            eccentricity: Some(0.68),
            ..FrameBaselines::default()
        };
        let frame = |eccentricity| FrameMetrics {
            hfr: Some(5.95),
            eccentricity: Some(eccentricity),
            star_count: Some(114),
            trail: None,
            guide: None,
        };
        assert!((elongation(0.68) - 1.364).abs() < 1e-3);
        assert!((elongation(0.89) - 2.193).abs() < 1e-3);

        let grade = grade_frame_with_baselines(&check, &frame(0.89), &baseline);
        let reason = grade
            .reject_reason()
            .expect("the smeared frame is rejected");
        let RejectReason::EccentricityAboveBaseline { limit_ratio, .. } = *reason else {
            panic!("{reason:?}");
        };
        assert!((limit_ratio - 1.909).abs() < 1e-3, "{limit_ratio}");
        assert_eq!(
            reason.to_string(),
            "stars 2.19:1 long (eccentricity 0.89), 61% longer than this filter's baseline \
             1.36:1 (eccentricity 0.68); limit +40% (1.91:1)"
        );

        // The limit is reachable at any baseline the detector can report.
        let high = FrameBaselines {
            eccentricity: Some(0.85),
            ..FrameBaselines::default()
        };
        assert!(grade_frame_with_baselines(&check, &frame(0.94), &high).is_reject());
        // The frames before it on the night still pass.
        for kept in [0.62, 0.66, 0.68, 0.75] {
            assert!(
                grade_frame_with_baselines(&check, &frame(kept), &baseline).is_pass(),
                "{kept}"
            );
        }
    }

    /// Relative shape grading carries the trail check, which sees trails the
    /// star detector discards.
    #[test]
    fn relative_shape_grading_runs_the_trail_check() {
        let check = ImageQualityCheck {
            eccentricity_baseline_percent: Some(DEFAULT_ECCENTRICITY_BASELINE_PERCENT),
            ..Default::default()
        };
        let trailed = FrameMetrics {
            hfr: Some(2.4),
            eccentricity: Some(0.58),
            star_count: Some(1850),
            trail: Some(skotiq_imaging::FrameTrail {
                length_px: 24.5,
                width_px: 2.1,
                angle_deg: 21.5,
            }),
            guide: None,
        };
        let grade = grade_frame_with_baselines(&check, &trailed, &FrameBaselines::default());
        assert!(
            matches!(grade.reject_reason(), Some(RejectReason::Trailed { .. })),
            "{grade:?}"
        );
    }
}
