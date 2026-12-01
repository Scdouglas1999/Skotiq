//! The Image Grader's bulk review: a session's recorded frames held to limits
//! the operator sets (or the grader suggests from the session), each frame
//! that fails one or more of them with the reason the frame is rejected with.
//!
//! A limit left unset grades nothing. A metric the frame never had skips its
//! limit; a measured star count of zero rejects the frame outright, with the
//! capture grader's reason.

use serde::{Deserialize, Serialize};

use super::image_grading::RejectReason;

/// The limits of one review. `None` checks nothing.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewLimits {
    pub max_hfr: Option<f64>,
    pub max_fwhm: Option<f64>,
    pub max_eccentricity: Option<f64>,
    pub min_stars: Option<i64>,
    /// In the unit of the frames' recorded `guiding_rms_total`.
    pub max_guiding_rms_total: Option<f64>,
}

impl ReviewLimits {
    fn is_empty(&self) -> bool {
        self.max_hfr.is_none()
            && self.max_fwhm.is_none()
            && self.max_eccentricity.is_none()
            && self.min_stars.is_none()
            && self.max_guiding_rms_total.is_none()
    }
}

/// What a frame recorded: the row's HFR, star count and guiding RMS, and the
/// median FWHM and eccentricity of its stars.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewedFrame {
    pub hfr: Option<f64>,
    pub fwhm: Option<f64>,
    pub eccentricity: Option<f64>,
    pub star_count: Option<i64>,
    pub guiding_rms_total: Option<f64>,
}

/// Why `frame` fails `limits`, naming every limit it fails, or `None` when it
/// passes them all.
pub fn review_frame(limits: &ReviewLimits, frame: &ReviewedFrame) -> Option<String> {
    if limits.is_empty() {
        return None;
    }
    if frame.star_count == Some(0) {
        return Some(format!("Auto-grade: {}", RejectReason::NoStars));
    }
    let mut reasons = Vec::new();
    let above = |value: Option<f64>, limit: Option<f64>| match (value, limit) {
        (Some(value), Some(limit)) if value > limit => Some((value, limit)),
        _ => None,
    };
    if let Some((hfr, limit)) = above(frame.hfr, limits.max_hfr) {
        reasons.push(format!("HFR {} > {}", fixed2(hfr), fixed2(limit)));
    }
    if let Some((fwhm, limit)) = above(frame.fwhm, limits.max_fwhm) {
        reasons.push(format!("FWHM {} > {}", fixed2(fwhm), fixed2(limit)));
    }
    if let Some((eccentricity, limit)) = above(frame.eccentricity, limits.max_eccentricity) {
        reasons.push(format!(
            "Eccentricity {} > {}",
            fixed2(eccentricity),
            fixed2(limit)
        ));
    }
    if let (Some(count), Some(minimum)) = (frame.star_count, limits.min_stars) {
        if count < minimum {
            reasons.push(format!("Stars {count} < {minimum}"));
        }
    }
    if let Some((rms, limit)) = above(frame.guiding_rms_total, limits.max_guiding_rms_total) {
        reasons.push(format!("Guiding {} px > {} px", fixed2(rms), fixed2(limit)));
    }
    (!reasons.is_empty()).then(|| format!("Auto-grade: {}", reasons.join("; ")))
}

/// `value` with two decimals, a value exactly halfway rounded away from zero
/// (2.125 reads 2.13), as the grader's reasons have always been written.
fn fixed2(value: f64) -> String {
    let eighths = value * 8.0;
    let halfway = eighths.is_finite() && eighths.fract() == 0.0 && eighths % 2.0 != 0.0;
    if halfway {
        format!("{:.2}", value + value.signum() * 0.001)
    } else {
        format!("{value:.2}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A frame with no stars reads the same whether the capture grader or
    /// this review rejected it.
    #[test]
    fn no_stars_is_the_capture_grader_reason() {
        let limits = ReviewLimits {
            max_hfr: Some(2.0),
            ..ReviewLimits::default()
        };
        let frame = ReviewedFrame {
            star_count: Some(0),
            ..ReviewedFrame::default()
        };
        assert_eq!(
            review_frame(&limits, &frame),
            Some(format!("Auto-grade: {}", RejectReason::NoStars))
        );
    }

    #[test]
    fn halfway_values_round_away_from_zero() {
        assert_eq!(fixed2(2.125), "2.13");
        assert_eq!(fixed2(0.625), "0.63");
        assert_eq!(fixed2(-0.375), "-0.38");
        assert_eq!(fixed2(2.135), "2.13");
        assert_eq!(fixed2(2.25), "2.25");
        assert_eq!(fixed2(3.0), "3.00");
    }

    /// Limits and frames with the reason each frame is rejected with. The app
    /// shows and stores these words; regenerate with
    /// `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_sequencer --lib frame_review`.
    #[test]
    fn review_cases_fixture() {
        let cases: Vec<serde_json::Value> =
            skotiq_wire_fixtures::fixture_json("frame_review/cases.json");
        let reviewed: Vec<serde_json::Value> = cases
            .iter()
            .map(|case| {
                let limits: ReviewLimits =
                    serde_json::from_value(case["limits"].clone()).expect("limits");
                let frame: ReviewedFrame =
                    serde_json::from_value(case["frame"].clone()).expect("frame");
                serde_json::json!({
                    "limits": case["limits"],
                    "frame": case["frame"],
                    "reason": review_frame(&limits, &frame),
                })
            })
            .collect();
        skotiq_wire_fixtures::pin_json(
            "frame_review/cases.json",
            &serde_json::Value::Array(reviewed),
            "a review reason changed: regenerate the fixture",
        );
    }
}
