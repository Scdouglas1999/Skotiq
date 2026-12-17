//! Rolling baselines for the relative grading checks, one per target, filter
//! and exposure-length class.
//!
//! A frame is judged against the frames of its own target, filter and
//! exposure length that were accepted just before it, not against the first
//! frames of the night:
//! a target imaged from low altitude gives far fewer stars than the same
//! field near the meridian, so a baseline fixed from the first frames is
//! either too lenient later (a trailed frame keeps "90%" of a low-altitude
//! count) or too strict early. The baseline is the median of the last
//! [`BASELINE_WINDOW`] accepted frames, which one odd frame cannot move, and
//! the star counts are scaled to the airmass of the frame being judged.
//!
//! Rejected frames never enter a baseline, so a run of bad frames (cloud,
//! trees, a dead guider) is judged against the good sky before it.
//!
//! Exposure length is part of the star-count and HFR key because a 30 s
//! frame records several times the stars of a 3 s frame of the same field:
//! judged against 3 s frames, a 30 s frame that lost half its stars still
//! looks rich in them. Lengths within about a factor of two share a class
//! (see [`exposure_class`]), so adaptive exposure, which changes the length a
//! little from frame to frame, keeps one baseline. The star-shape baseline is
//! the target and filter's over every length ([`shape_baseline_key`]): the
//! shape barely depends on it, and a new length is then judged from its
//! first frame.
//!
//! The star-shape baseline has a floor as well. Every frame accepted within
//! the allowed percent of the median raises the median a little, so on a
//! night that slowly gets worse the limit follows the frames upward (R_0014
//! of 2026-12-16 was rejected at eccentricity 0.77, R_0023 accepted at 0.84).
//! The shape baseline is therefore never above the median of the roundest
//! [`SHAPE_FLOOR_ROUNDEST`] of the last [`SHAPE_FLOOR_HISTORY`] accepted
//! frames.
//! HFR and star counts keep following the sky: seeing, altitude and
//! extinction change them through a night, and those changes are not faults.

use std::collections::{HashMap, VecDeque};

/// Accepted frames a baseline is the median of.
pub const BASELINE_WINDOW: usize = 5;

/// Accepted frames a filter needs before its baseline exists.
pub const BASELINE_MIN_SAMPLES: usize = 3;

/// Accepted frames the star-shape floor is taken from: the median of the
/// roundest [`SHAPE_FLOOR_ROUNDEST`] of them. On the M42 night of 2026-12-16
/// this rejected R_0023 (eccentricity 0.84) at the default +40%, which the
/// rolling median of the last five had accepted. On the NGC 891 night of
/// 2026-10-24 it keeps the frames at 0.79 the night kept and rejects only
/// frames its absolute 0.8 limit rejected; the roundest five of fifteen
/// rejected those 0.79 frames.
pub const SHAPE_FLOOR_HISTORY: usize = 15;

/// How many of the roundest recent frames the star-shape floor is the median
/// of.
pub const SHAPE_FLOOR_ROUNDEST: usize = 10;

/// The exposure-length class of a frame: lengths within about a factor of two
/// of each other share one (`round(log2(seconds))`; 3 s and 4 s share one, 30 s
/// and 40 s another). `None` for a length that is not a positive number.
pub fn exposure_class(exposure_secs: f64) -> Option<i32> {
    (exposure_secs.is_finite() && exposure_secs > 0.0).then(|| exposure_secs.log2().round() as i32)
}

/// How fast the detected star count falls with airmass: `count(X)` is taken
/// as proportional to `exp(-k * X)`. Extinction and the brighter sky lower in
/// the sky both cut the count; on the owner's 10" Newtonian the LRGB counts
/// roughly doubled between airmass 1.55 and 1.03 (NGC 891), which
/// is k of about 1.3 with focus and seeing changes mixed in. 1.0 keeps the
/// correction on the conservative side of that.
pub const STAR_COUNT_EXTINCTION_PER_AIRMASS: f64 = 1.0;

/// Airmass at an altitude, the value a frame's `AIRMASS` card carries. `None`
/// on or below the horizon, where a star count is not scaled.
pub fn airmass(altitude_deg: f64) -> Option<f64> {
    if altitude_deg <= 0.0 {
        return None;
    }
    skotiq_imaging::calculate_airmass(altitude_deg).ok()
}

#[derive(Debug, Clone, Copy, PartialEq)]
struct Sample {
    star_count: Option<u32>,
    hfr: Option<f64>,
    eccentricity: Option<f64>,
    airmass: Option<f64>,
}

/// One light frame's star shape, for the per-side eccentricity baseline.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ShapeSample {
    pub eccentricity: f64,
    /// Long-axis direction (degrees, `[0, 180)`) and how well the frame's
    /// stars agree on it (0 to 1).
    pub elongation: Option<(f64, f64)>,
    /// The guider's RMS while the frame exposed, guide-camera pixels.
    pub guiding_rms: Option<f64>,
}

/// The rolling baseline of one target, filter and exposure class.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct FilterBaseline {
    samples: VecDeque<Sample>,
    /// Eccentricities of the last [`SHAPE_FLOOR_HISTORY`] accepted frames,
    /// for the floor under the shape baseline.
    recent_eccentricities: VecDeque<f64>,
    /// The exposure length of the frames this baseline was opened for, which
    /// names it in messages.
    exposure_secs: Option<f64>,
    /// Recent star shapes on each side of the pier. Every measured light
    /// frame enters, rejected or not: the eccentricity is what a reject is
    /// judged on, so leaving rejects out would hide the very change these
    /// samples are kept to see.
    east_shapes: VecDeque<ShapeSample>,
    west_shapes: VecDeque<ShapeSample>,
    /// The pier side whose eccentricity change has been reported.
    shape_change_reported_on: Option<crate::PierSide>,
}

impl FilterBaseline {
    /// An empty baseline for frames of `exposure_secs`.
    pub fn for_exposure(exposure_secs: Option<f64>) -> Self {
        Self {
            exposure_secs: exposure_secs.filter(|s| s.is_finite() && *s > 0.0),
            ..Self::default()
        }
    }

    /// Add an accepted frame. A zero star count or a non-positive HFR is not
    /// a measurement of the sky and is left out.
    pub fn record(&mut self, star_count: Option<u32>, hfr: Option<f64>, altitude_deg: Option<f64>) {
        self.record_frame(star_count, hfr, None, altitude_deg);
    }

    /// [`Self::record`] with the frame's eccentricity as well.
    pub fn record_frame(
        &mut self,
        star_count: Option<u32>,
        hfr: Option<f64>,
        eccentricity: Option<f64>,
        altitude_deg: Option<f64>,
    ) {
        let sample = Sample {
            star_count: star_count.filter(|&c| c > 0),
            hfr: hfr.filter(|h| h.is_finite() && *h > 0.0),
            eccentricity: eccentricity.filter(|e| e.is_finite() && *e >= 0.0),
            airmass: altitude_deg.and_then(airmass),
        };
        if sample.star_count.is_none() && sample.hfr.is_none() && sample.eccentricity.is_none() {
            return;
        }
        if let Some(e) = sample.eccentricity {
            self.recent_eccentricities.push_back(e);
            while self.recent_eccentricities.len() > SHAPE_FLOOR_HISTORY {
                self.recent_eccentricities.pop_front();
            }
        }
        self.samples.push_back(sample);
        while self.samples.len() > BASELINE_WINDOW {
            self.samples.pop_front();
        }
    }

    /// The star count expected of a frame at `altitude_deg`: the median of the
    /// recent accepted counts, each scaled from its own airmass to this one.
    /// Without an altitude (or a sample without one) the counts are used as
    /// measured.
    pub fn star_count_at(&self, altitude_deg: Option<f64>) -> Option<f64> {
        let target_airmass = altitude_deg.and_then(airmass);
        let scaled: Vec<f64> = self
            .samples
            .iter()
            .filter_map(|s| {
                let count = f64::from(s.star_count?);
                Some(match (target_airmass, s.airmass) {
                    (Some(x), Some(xi)) => {
                        count * (-STAR_COUNT_EXTINCTION_PER_AIRMASS * (x - xi)).exp()
                    }
                    _ => count,
                })
            })
            .collect();
        median_of(scaled)
    }

    /// The median HFR of the recent accepted frames.
    pub fn hfr(&self) -> Option<f64> {
        median_of(self.samples.iter().filter_map(|s| s.hfr).collect())
    }

    /// The eccentricity a frame's stars are judged against: the median of the
    /// recent accepted frames, but never above the floor from the roundest
    /// recent frames (see the module notes).
    pub fn eccentricity(&self) -> Option<f64> {
        let rolling = median_of(self.samples.iter().filter_map(|s| s.eccentricity).collect())?;
        let mut recent: Vec<f64> = self.recent_eccentricities.iter().copied().collect();
        recent.sort_by(f64::total_cmp);
        recent.truncate(SHAPE_FLOOR_ROUNDEST);
        Some(median_of(recent).map_or(rolling, |floor| rolling.min(floor)))
    }

    fn shapes(&self, side: crate::PierSide) -> Option<&VecDeque<ShapeSample>> {
        match side {
            crate::PierSide::East => Some(&self.east_shapes),
            crate::PierSide::West => Some(&self.west_shapes),
            crate::PierSide::Unknown => None,
        }
    }

    /// Add a measured light frame's shape on `side`. A side the mount cannot
    /// report keeps no baseline.
    pub fn record_shape(&mut self, side: crate::PierSide, sample: ShapeSample) {
        if !sample.eccentricity.is_finite() {
            return;
        }
        let shapes = match side {
            crate::PierSide::East => &mut self.east_shapes,
            crate::PierSide::West => &mut self.west_shapes,
            crate::PierSide::Unknown => return,
        };
        shapes.push_back(sample);
        while shapes.len() > BASELINE_WINDOW {
            shapes.pop_front();
        }
    }

    /// Median eccentricity of the recent frames on `side`.
    pub fn eccentricity_on(&self, side: crate::PierSide) -> Option<f64> {
        median_of(self.shapes(side)?.iter().map(|s| s.eccentricity).collect())
    }

    /// Median guiding RMS of the recent frames on `side`.
    pub fn guiding_rms_on(&self, side: crate::PierSide) -> Option<f64> {
        median_of(
            self.shapes(side)?
                .iter()
                .filter_map(|s| s.guiding_rms)
                .collect(),
        )
    }

    /// Mean long-axis direction of the recent frames on `side` and how well
    /// the frames agree on it (0 to 1), each frame weighted by how well its
    /// own stars agree.
    pub fn elongation_on(&self, side: crate::PierSide) -> Option<(f64, f64)> {
        let frames: Vec<(f64, f64)> = self
            .shapes(side)?
            .iter()
            .filter_map(|s| s.elongation)
            .collect();
        if frames.len() < BASELINE_MIN_SAMPLES {
            return None;
        }
        let (mut c, mut s, mut w) = (0.0, 0.0, 0.0);
        for (angle, consistency) in frames {
            let doubled = (2.0 * angle).to_radians();
            c += consistency * doubled.cos();
            s += consistency * doubled.sin();
            w += consistency;
        }
        if w <= 0.0 {
            return None;
        }
        Some((
            (0.5 * s.atan2(c).to_degrees()).rem_euclid(180.0),
            (c.hypot(s) / w).clamp(0.0, 1.0),
        ))
    }
}

/// A rise in median eccentricity on the new pier side, over the other side,
/// that counts as stars more elongated than before the flip.
pub const ECCENTRICITY_RISE: f64 = 0.08;

/// Guiding counts as worse on the new side when its RMS is this many times
/// the other side's.
const GUIDING_WORSE_RATIO: f64 = 1.15;

/// Frames agree on an elongation direction when their mean resultant is at
/// least this long.
const CONSISTENT_DIRECTION: f64 = 0.7;

/// After a pier-side change, compare each filter of `target` on `side` with
/// the other side and, the first time the stars of at least one filter are
/// clearly more elongated, say what the evidence points to. `None` until
/// every filter with frames on both sides has a baseline on both, or when
/// nothing rose, or when it was already reported for this side.
pub fn diagnose_shape_change(
    baselines: &mut HashMap<String, FilterBaseline>,
    target: Option<&str>,
    side: crate::PierSide,
) -> Option<String> {
    let other = match side {
        crate::PierSide::East => crate::PierSide::West,
        crate::PierSide::West => crate::PierSide::East,
        crate::PierSide::Unknown => return None,
    };
    let prefix = format!("{}{KEY_SEPARATOR}", target.unwrap_or(""));
    struct FilterChange {
        filter: String,
        before: f64,
        after: f64,
    }
    let mut compared: Vec<FilterChange> = Vec::new();
    let mut rms_before = Vec::new();
    let mut rms_after = Vec::new();
    let mut directions: Vec<(f64, f64)> = Vec::new();
    for (key, baseline) in baselines.iter() {
        let Some(rest) = key.strip_prefix(&prefix) else {
            continue;
        };
        let filter = rest.split(KEY_SEPARATOR).next().unwrap_or(rest);
        if baseline.shape_change_reported_on == Some(side) {
            return None;
        }
        let has_before = baseline.shapes(other).is_some_and(|s| !s.is_empty());
        let has_after = baseline.shapes(side).is_some_and(|s| !s.is_empty());
        if !(has_before && has_after) {
            continue;
        }
        // A filter part-way into its new-side frames: wait for it, so a
        // filter is never called unchanged before it has been measured.
        let (Some(before), Some(after)) = (
            baseline.eccentricity_on(other),
            baseline.eccentricity_on(side),
        ) else {
            return None;
        };
        rms_before.extend(baseline.guiding_rms_on(other));
        rms_after.extend(baseline.guiding_rms_on(side));
        if after - before >= ECCENTRICITY_RISE {
            directions.extend(baseline.elongation_on(side));
        }
        let filter = if filter.is_empty() {
            "no filter"
        } else {
            filter
        };
        compared.push(FilterChange {
            filter: match baseline.exposure_secs {
                Some(secs) => format!("{filter} {secs} s"),
                None => filter.to_string(),
            },
            before,
            after,
        });
    }
    compared.sort_by(|a, b| a.filter.cmp(&b.filter));
    let (risen, steady): (Vec<&FilterChange>, Vec<&FilterChange>) = compared
        .iter()
        .partition(|change| change.after - change.before >= ECCENTRICITY_RISE);
    if risen.is_empty() {
        return None;
    }
    for (key, baseline) in baselines.iter_mut() {
        if key.starts_with(&prefix) {
            baseline.shape_change_reported_on = Some(side);
        }
    }

    let side_name = |side: crate::PierSide| match side {
        crate::PierSide::East => "east",
        crate::PierSide::West => "west",
        crate::PierSide::Unknown => "unknown",
    };
    let list = |changes: &[&FilterChange]| {
        changes
            .iter()
            .map(|c| format!("{} {:.2} to {:.2}", c.filter, c.before, c.after))
            .collect::<Vec<_>>()
            .join(", ")
    };
    let mean = |values: &[f64]| {
        (!values.is_empty()).then(|| values.iter().sum::<f64>() / values.len() as f64)
    };
    let guiding = match (mean(&rms_before), mean(&rms_after)) {
        (Some(before), Some(after)) => Some((before, after)),
        _ => None,
    };
    let guiding_worse = guiding.is_some_and(|(before, after)| after > before * GUIDING_WORSE_RATIO);
    let direction = {
        let (mut c, mut s, mut w) = (0.0, 0.0, 0.0);
        for &(angle, consistency) in &directions {
            let doubled = (2.0 * angle).to_radians();
            c += consistency * doubled.cos();
            s += consistency * doubled.sin();
            w += consistency;
        }
        (w > 0.0
            && c.hypot(s) / w >= CONSISTENT_DIRECTION
            && directions
                .iter()
                .all(|&(_, consistency)| consistency >= CONSISTENT_DIRECTION))
        .then(|| (0.5 * s.atan2(c).to_degrees()).rem_euclid(180.0))
    };

    let mut message = format!(
        "Stars are more elongated on the {} side of the pier than on the {} side: eccentricity {}",
        side_name(side),
        side_name(other),
        list(&risen)
    );
    if !steady.is_empty() {
        message.push_str(&format!(", but not {}", list(&steady)));
    }
    message.push('.');
    if let Some((before, after)) = guiding {
        message.push_str(&format!(
            " Guiding RMS went from {before:.2} px to {after:.2} px{}.",
            if guiding_worse {
                ", worse than before"
            } else {
                ""
            }
        ));
    }
    if let Some(angle) = direction {
        message.push_str(&format!(
            " The stars are stretched the same way in every frame (about {angle:.0} degrees in the image)."
        ));
    }
    let cause = if guiding_worse {
        " Guiding is worse on this side, so balance or guiding on this side is the likely cause: \
         check the balance and the guiding."
    } else if !steady.is_empty() {
        " Guiding is no worse, and only some filters changed, so the cause is likely in the \
         imaging train (focus, tilt or flexure) rather than guiding: set per-filter focus \
         offsets, or refocus after the flip."
    } else {
        " Guiding is no worse, so the cause is likely in the imaging train (focus, tilt or \
         flexure) rather than guiding: refocus after the flip, and check the camera and focuser \
         for flexure."
    };
    message.push_str(cause);
    message.push_str(" Frames past the limit are only marked; the run carries on.");
    Some(message)
}

fn median_of(mut values: Vec<f64>) -> Option<f64> {
    if values.len() < BASELINE_MIN_SAMPLES {
        return None;
    }
    values.sort_by(f64::total_cmp);
    let mid = values.len() / 2;
    Some(if values.len() % 2 == 1 {
        values[mid]
    } else {
        (values[mid - 1] + values[mid]) / 2.0
    })
}

/// The baselines of a run, one per target, filter and exposure class.
pub type FilterBaselines = std::sync::Arc<tokio::sync::RwLock<HashMap<String, FilterBaseline>>>;

const KEY_SEPARATOR: char = '\u{1f}';

/// Key of a frame's baseline: its target, filter and [`exposure_class`].
pub fn filter_baseline_key(
    target: Option<&str>,
    filter: Option<&str>,
    exposure_secs: Option<f64>,
) -> String {
    let mut key = format!(
        "{}{KEY_SEPARATOR}{}",
        target.unwrap_or(""),
        filter.unwrap_or("")
    );
    if let Some(class) = exposure_secs.and_then(exposure_class) {
        key.push(KEY_SEPARATOR);
        key.push_str(&class.to_string());
    }
    key
}

/// The key of the star-shape baseline a frame of `key` is graded against:
/// its target and filter, whatever the exposure length. Guiding and seeing
/// elongate a 3 s frame about as much as a 30 s one (on the M42 night of
/// 2026-12-16 the accepted Ha frames had a median eccentricity of 0.66 at 3 s
/// and 0.67 at 30 s), while the star count and HFR grow with exposure and
/// stay keyed by its class.
pub fn shape_baseline_key(key: &str) -> &str {
    match key.match_indices(KEY_SEPARATOR).nth(1) {
        Some((at, _)) => &key[..at],
        None => key,
    }
}

/// The baselines a frame of `key` at `altitude_deg` is graded against.
pub async fn baselines_for(
    baselines: &FilterBaselines,
    key: &str,
    altitude_deg: Option<f64>,
) -> super::FrameBaselines {
    let guard = baselines.read().await;
    let class = guard.get(key);
    super::FrameBaselines {
        hfr: class.and_then(FilterBaseline::hfr),
        star_count: class.and_then(|b| b.star_count_at(altitude_deg)),
        eccentricity: guard
            .get(shape_baseline_key(key))
            .and_then(FilterBaseline::eccentricity),
    }
}

/// Add an accepted frame of `exposure_secs` to its baselines: its star count
/// and HFR to those of its exposure class, its shape to its target and
/// filter's.
pub async fn record_accepted(
    baselines: &FilterBaselines,
    key: String,
    metrics: &super::FrameMetrics,
    altitude_deg: Option<f64>,
    exposure_secs: Option<f64>,
) {
    let mut guard = baselines.write().await;
    let shape_key = shape_baseline_key(&key).to_string();
    let shared = shape_key == key;
    guard
        .entry(key)
        .or_insert_with(|| FilterBaseline::for_exposure(exposure_secs))
        .record_frame(
            metrics.star_count,
            metrics.hfr,
            metrics.eccentricity.filter(|_| shared),
            altitude_deg,
        );
    if !shared {
        guard
            .entry(shape_key)
            .or_default()
            .record_frame(None, None, metrics.eccentricity, None);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn airmass_is_one_at_the_zenith_and_grows_toward_the_horizon() {
        assert!((airmass(90.0).unwrap() - 1.0).abs() < 1e-3);
        assert!((airmass(30.0).unwrap() - 1.995).abs() < 0.01);
        assert_eq!(airmass(0.0), None);
        assert_eq!(airmass(-5.0), None);
    }

    #[test]
    fn no_baseline_until_three_accepted_frames() {
        let mut b = FilterBaseline::default();
        b.record(Some(2000), Some(2.0), None);
        b.record(Some(2100), Some(2.1), None);
        assert_eq!(b.star_count_at(None), None);
        assert_eq!(b.hfr(), None);
        b.record(Some(1900), Some(1.9), None);
        assert_eq!(b.star_count_at(None), Some(2000.0));
        assert_eq!(b.hfr(), Some(2.0));
    }

    #[test]
    fn the_baseline_follows_the_last_five_accepted_frames() {
        let mut b = FilterBaseline::default();
        // One early low-altitude frame and two more before the field rises.
        for count in [965, 1000, 1060] {
            b.record(Some(count), None, None);
        }
        assert_eq!(b.star_count_at(None), Some(1000.0));
        for count in [2000, 2050, 2100, 2080, 2030] {
            b.record(Some(count), None, None);
        }
        assert_eq!(b.star_count_at(None), Some(2050.0));
    }

    #[test]
    fn counts_are_scaled_to_the_airmass_of_the_frame_being_judged() {
        let mut b = FilterBaseline::default();
        for _ in 0..3 {
            b.record(Some(2000), None, Some(80.0));
        }
        let near_zenith = b.star_count_at(Some(80.0)).unwrap();
        let low = b.star_count_at(Some(30.0)).unwrap();
        assert!((near_zenith - 2000.0).abs() < 1e-9);
        assert!(low < 0.4 * near_zenith, "{low}");
    }

    #[test]
    fn zero_counts_and_missing_measurements_are_not_samples() {
        let mut b = FilterBaseline::default();
        b.record(Some(0), None, None);
        b.record(None, Some(f64::NAN), None);
        b.record(None, Some(-1.0), None);
        assert_eq!(b.samples.len(), 0);
    }

    /// Finding 20b of 2026-12-16: the Ha baseline that judged the 30 s frame
    /// M42_Ha_0012 held four 3 s frames (69 stars against 177 on the previous
    /// 30 s frame). Frames of another exposure length now have a baseline of
    /// their own; lengths a little apart share one.
    #[test]
    fn a_30_s_frame_is_not_judged_against_3_s_frames() {
        let short = filter_baseline_key(Some("M42"), Some("Ha"), Some(3.0));
        let long = filter_baseline_key(Some("M42"), Some("Ha"), Some(30.0));
        assert_ne!(short, long);
        assert_eq!(
            short,
            filter_baseline_key(Some("M42"), Some("Ha"), Some(4.0))
        );
        assert_eq!(
            long,
            filter_baseline_key(Some("M42"), Some("Ha"), Some(40.0))
        );
        assert_ne!(
            long,
            filter_baseline_key(Some("M42"), Some("Ha"), Some(60.0))
        );
        assert_eq!(exposure_class(0.0), None);
        assert_eq!(exposure_class(f64::NAN), None);
        assert_eq!(
            filter_baseline_key(Some("M42"), Some("Ha"), None),
            "M42\u{1f}Ha"
        );

        let mut baselines: HashMap<String, FilterBaseline> = HashMap::new();
        for (stars, ecc) in [(66, 0.64), (69, 0.80), (65, 0.75), (96, 0.68)] {
            baselines.entry(short.clone()).or_default().record_frame(
                Some(stars),
                Some(5.6),
                Some(ecc),
                None,
            );
        }
        baselines.entry(long.clone()).or_default().record_frame(
            Some(177),
            Some(5.2),
            Some(0.67),
            None,
        );
        assert_eq!(
            baselines.get(&long).unwrap().star_count_at(None),
            None,
            "one 30 s frame is not a baseline yet"
        );
        assert_eq!(
            baselines.get(&short).unwrap().star_count_at(None),
            Some(67.5)
        );
    }

    /// Finding 20 of 2026-12-16: M42 in Ha, ten 3 s frames then 30 s frames.
    /// Ha_0012 (stars 2.19:1) is the second 30 s frame. Its star count and HFR
    /// have no 30 s baseline yet, but its shape is judged against the Ha
    /// frames of every length (1.34:1) and it is rejected; Ha_0011, a good
    /// 30 s frame, is kept, and so is every 3 s frame but Ha_0004 (25 stars).
    #[tokio::test]
    async fn ha_0012_is_judged_against_the_shape_of_the_3_s_frames() {
        use crate::quality::{
            grade_frame_with_baselines, FrameMetrics, ImageQualityCheck, RejectReason,
        };
        let check = ImageQualityCheck {
            eccentricity_baseline_percent: Some(40.0),
            star_count_drop_percent: Some(50.0),
            hfr_baseline_percent: Some(50.0),
            ..Default::default()
        };
        // Name, seconds, stars, HFR, eccentricity, from the frames' records.
        let night = [
            ("Ha_0001", 3.0, 99, 4.64, 0.6161),
            ("Ha_0002", 3.0, 111, 3.99, 0.6597),
            ("Ha_0003", 3.0, 89, 5.14, 0.6755),
            ("Ha_0004", 3.0, 25, 6.56, 0.6207),
            ("Ha_0005", 3.0, 97, 4.46, 0.6228),
            ("Ha_0006", 3.0, 105, 4.16, 0.6057),
            ("Ha_0007", 3.0, 66, 6.25, 0.6415),
            ("Ha_0008", 3.0, 69, 5.63, 0.7958),
            ("Ha_0009", 3.0, 65, 5.85, 0.7470),
            ("Ha_0010", 3.0, 96, 4.45, 0.6756),
            ("Ha_0011", 30.0, 177, 5.22, 0.6672),
            ("Ha_0012", 30.0, 114, 5.95, 0.8929),
        ];
        let baselines = FilterBaselines::default();
        let mut verdicts = Vec::new();
        for (name, secs, stars, hfr, ecc) in night {
            let key = filter_baseline_key(Some("M42"), Some("Ha"), Some(secs));
            let metrics = FrameMetrics {
                hfr: Some(hfr),
                eccentricity: Some(ecc),
                star_count: Some(stars),
                ..Default::default()
            };
            let against = baselines_for(&baselines, &key, None).await;
            let grade = grade_frame_with_baselines(&check, &metrics, &against);
            if grade.is_pass() {
                record_accepted(&baselines, key, &metrics, None, Some(secs)).await;
            }
            verdicts.push((name, grade.reject_reason().copied()));
        }
        let rejected: Vec<_> = verdicts
            .iter()
            .filter(|(_, r)| r.is_some())
            .map(|(n, _)| *n)
            .collect();
        // Ha_0004's 25 stars against about 100 is the star-count check.
        assert_eq!(rejected, vec!["Ha_0004", "Ha_0012"]);
        let reason = verdicts.last().unwrap().1.unwrap();
        assert!(matches!(
            reason,
            RejectReason::EccentricityAboveBaseline { .. }
        ));
        // The finding's rounded 0.89 against 0.68 read 2.19:1 against 1.36:1
        // (image_grading's test); the replay's unrounded values read so.
        assert_eq!(
            reason.to_string(),
            "stars 2.22:1 long (eccentricity 0.89), 66% longer than this filter's baseline \
             1.34:1 (eccentricity 0.66); limit +40% (1.87:1)"
        );
        // The 30 s star count and HFR stay apart from the 3 s frames'.
        let long = filter_baseline_key(Some("M42"), Some("Ha"), Some(30.0));
        let guard = baselines.read().await;
        assert_eq!(guard.get(&long).unwrap().star_count_at(None), None);
        assert_eq!(shape_baseline_key(&long), "M42\u{1f}Ha");
        assert_eq!(shape_baseline_key("M42\u{1f}Ha"), "M42\u{1f}Ha");
    }

    /// Finding 47 of 2026-12-16: the R frames of the M42 run (15 s), in order,
    /// with the grader's verdicts at +25%. The rolling median rose from 0.61
    /// (R_0014 rejected at 0.77) to 0.69, and at the default +40% R_0023
    /// (0.84) was accepted. With the floor the baseline does not follow the
    /// accepted frames upward, and R_0023 is rejected.
    #[test]
    fn the_shape_baseline_does_not_drift_up_with_worse_frames() {
        use crate::quality::{
            grade_frame_with_baselines, FrameBaselines, FrameMetrics, ImageQualityCheck,
        };
        let check = ImageQualityCheck {
            eccentricity_baseline_percent: Some(40.0),
            ..Default::default()
        };
        let night = [
            ("R_0001", 0.621),
            ("R_0002", 0.884),
            ("R_0003", 0.699),
            ("R_0004", 0.760),
            ("R_0005", 0.668),
            ("R_0006", 0.758),
            ("R_0007", 0.440),
            ("R_0008", 0.624),
            ("R_0009", 0.850),
            ("R_0010", 0.798),
            ("R_0011", 0.848),
            ("R_0012", 0.605),
            ("R_0013", 0.543),
            ("R_0014", 0.773),
            ("R_0015", 0.670),
            ("R_0016", 0.877),
            ("R_0017", 0.490),
            ("R_0018", 0.564),
            ("R_0019", 0.695),
            ("R_0020", 0.703),
            ("R_0021", 0.670),
            ("R_0022", 0.694),
            ("R_0023", 0.845),
            ("R_0024", 0.547),
        ];
        let mut baseline = FilterBaseline::for_exposure(Some(15.0));
        let mut rejected = Vec::new();
        let mut used = Vec::new();
        for (name, ecc) in night {
            let metrics = FrameMetrics {
                eccentricity: Some(ecc),
                ..FrameMetrics::default()
            };
            let against = baseline.eccentricity();
            used.push((name, against));
            let grade = grade_frame_with_baselines(
                &check,
                &metrics,
                &FrameBaselines {
                    eccentricity: against,
                    ..FrameBaselines::default()
                },
            );
            if grade.is_pass() {
                baseline.record_frame(None, None, Some(ecc), None);
            } else {
                rejected.push(name);
            }
        }
        // The rolling median of the five accepted frames before R_0023 is
        // 0.69; the floor holds the baseline near where it was at R_0014.
        let at = |name: &str| used.iter().find(|(n, _)| *n == name).unwrap().1.unwrap();
        assert!((at("R_0014") - 0.605).abs() < 1e-9, "{}", at("R_0014"));
        assert!(at("R_0023") < 0.62, "the baseline rose to {}", at("R_0023"));
        assert!(rejected.contains(&"R_0023"), "{rejected:?}");
        assert!(rejected.contains(&"R_0016"), "{rejected:?}");
        for kept in [
            "R_0012", "R_0013", "R_0015", "R_0017", "R_0019", "R_0022", "R_0024",
        ] {
            assert!(!rejected.contains(&kept), "{kept}: {rejected:?}");
        }
    }

    #[test]
    fn the_shape_floor_is_the_roundest_recent_frames() {
        let mut b = FilterBaseline::default();
        for e in [0.50, 0.52, 0.54] {
            b.record_frame(None, None, Some(e), None);
        }
        assert_eq!(b.eccentricity(), Some(0.52));
        for e in [0.70, 0.72, 0.74, 0.76, 0.78] {
            b.record_frame(None, None, Some(e), None);
        }
        // Rolling median 0.74; the eight recent frames are all among the
        // roundest ten, and their median is 0.71.
        assert!((b.eccentricity().unwrap() - 0.71).abs() < 1e-9);
        for _ in 0..SHAPE_FLOOR_HISTORY {
            b.record_frame(None, None, Some(0.75), None);
        }
        assert_eq!(b.eccentricity(), Some(0.75), "a lasting change is followed");
    }

    fn shape(eccentricity: f64, angle: f64, rms: f64) -> ShapeSample {
        ShapeSample {
            eccentricity,
            elongation: Some((angle, 0.9)),
            guiding_rms: Some(rms),
        }
    }

    /// The night of 2026-10-24/25 on NGC 891: after the flip to the east side
    /// R, G and L stars stretched (rejects R 6, G 4, L 4, B 0) along one
    /// direction while guiding was no worse (west 0.86-1.06, east
    /// 0.79-0.86). The evidence points at the imaging train, not guiding.
    #[test]
    fn a_per_filter_rise_after_the_flip_with_steady_guiding_points_at_the_imaging_train() {
        use crate::PierSide::{East, West};
        let mut baselines: HashMap<String, FilterBaseline> = HashMap::new();
        let west = [("L", 0.60), ("R", 0.61), ("G", 0.60), ("B", 0.62)];
        let east = [("L", 0.72), ("R", 0.80), ("G", 0.79), ("B", 0.63)];
        for (filter, w) in west.iter() {
            let b = baselines
                .entry(filter_baseline_key(Some("NGC0891"), Some(filter), None))
                .or_default();
            for (i, rms) in [0.86, 1.06, 0.95].into_iter().enumerate() {
                b.record_shape(West, shape(*w + 0.01 * (i as f64 - 1.0), 170.0, rms));
            }
        }
        // Part-way through the east frames nothing is said yet.
        for (filter, e) in east {
            let b = baselines
                .get_mut(&filter_baseline_key(Some("NGC0891"), Some(filter), None))
                .unwrap();
            b.record_shape(East, shape(e, 32.0, 0.82));
        }
        assert_eq!(
            diagnose_shape_change(&mut baselines, Some("NGC0891"), East),
            None
        );
        for _ in 0..2 {
            for (filter, e) in east {
                let b = baselines
                    .get_mut(&filter_baseline_key(Some("NGC0891"), Some(filter), None))
                    .unwrap();
                b.record_shape(East, shape(e, 35.0, 0.80));
            }
        }

        let message = diagnose_shape_change(&mut baselines, Some("NGC0891"), East)
            .expect("the rise is reported");
        assert!(message.contains("R 0.61 to 0.80"), "{message}");
        assert!(message.contains("G 0.60 to 0.79"), "{message}");
        assert!(message.contains("but not B"), "{message}");
        assert!(message.contains("imaging train"), "{message}");
        assert!(message.contains("per-filter focus offsets"), "{message}");
        assert!(message.contains("refocus after the flip"), "{message}");
        assert!(message.contains("same way in every frame"), "{message}");
        assert!(!message.contains("worse than before"), "{message}");
        assert!(message.contains("only marked"), "{message}");
        assert_eq!(
            diagnose_shape_change(&mut baselines, Some("NGC0891"), East),
            None,
            "told once per side"
        );
    }

    #[test]
    fn a_rise_on_every_filter_with_worse_guiding_points_at_guiding() {
        use crate::PierSide::{East, West};
        let mut baselines: HashMap<String, FilterBaseline> = HashMap::new();
        for filter in ["R", "G"] {
            let b = baselines
                .entry(filter_baseline_key(Some("M31"), Some(filter), None))
                .or_default();
            for _ in 0..3 {
                b.record_shape(West, shape(0.55, 10.0, 0.6));
                b.record_shape(East, shape(0.75, 80.0, 1.2));
            }
        }
        let message = diagnose_shape_change(&mut baselines, Some("M31"), East).expect("reported");
        assert!(message.contains("worse than before"), "{message}");
        assert!(message.contains("balance or guiding"), "{message}");
    }

    #[test]
    fn no_change_across_the_flip_is_not_reported() {
        use crate::PierSide::{East, West};
        let mut baselines: HashMap<String, FilterBaseline> = HashMap::new();
        let b = baselines
            .entry(filter_baseline_key(Some("M31"), Some("L"), None))
            .or_default();
        for _ in 0..3 {
            b.record_shape(West, shape(0.6, 10.0, 0.6));
            b.record_shape(East, shape(0.63, 10.0, 0.6));
        }
        assert_eq!(
            diagnose_shape_change(&mut baselines, Some("M31"), East),
            None
        );
    }
}
