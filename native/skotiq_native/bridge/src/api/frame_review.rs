//! The Image Grader's bulk review of a session's recorded frames: the
//! sequencer's rule, so the reason a frame is rejected with is written in one
//! place.

use skotiq_sequencer::quality::frame_review::{review_frame, ReviewLimits, ReviewedFrame};

/// The limits of one review; `None` checks nothing.
#[derive(Debug, Clone, Copy)]
pub struct ApiReviewLimits {
    pub max_hfr: Option<f64>,
    pub max_fwhm: Option<f64>,
    pub max_eccentricity: Option<f64>,
    pub min_stars: Option<i64>,
    /// In the unit of the frames' recorded `guiding_rms_total`.
    pub max_guiding_rms_total: Option<f64>,
}

/// What one frame recorded.
#[derive(Debug, Clone, Copy)]
pub struct ApiReviewedFrame {
    pub hfr: Option<f64>,
    pub fwhm: Option<f64>,
    pub eccentricity: Option<f64>,
    pub star_count: Option<i64>,
    pub guiding_rms_total: Option<f64>,
}

/// Why each of `frames` fails `limits`, in order; `None` for a frame that
/// passes.
#[flutter_rust_bridge::frb(sync)]
pub fn api_review_frames(
    limits: ApiReviewLimits,
    frames: Vec<ApiReviewedFrame>,
) -> Vec<Option<String>> {
    let limits = ReviewLimits {
        max_hfr: limits.max_hfr,
        max_fwhm: limits.max_fwhm,
        max_eccentricity: limits.max_eccentricity,
        min_stars: limits.min_stars,
        max_guiding_rms_total: limits.max_guiding_rms_total,
    };
    frames
        .iter()
        .map(|frame| {
            review_frame(
                &limits,
                &ReviewedFrame {
                    hfr: frame.hfr,
                    fwhm: frame.fwhm,
                    eccentricity: frame.eccentricity,
                    star_count: frame.star_count,
                    guiding_rms_total: frame.guiding_rms_total,
                },
            )
        })
        .collect()
}
