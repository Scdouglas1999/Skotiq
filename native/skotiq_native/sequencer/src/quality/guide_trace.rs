//! The guide error during one exposure, from the guide steps the guider
//! sent while the shutter was open.
//!
//! The guider's shown RMS covers its last hundred steps, minutes of
//! guiding, so one 30 s frame smeared by a gust barely moves it. On the M42
//! night of 2026-12-16 Ha_0012 (stars 2.2:1) had a guide RMS of 12.7 arcsec
//! over its own nine steps against 4 for the frames on either side, while the
//! shown RMS read the same for all three.

/// Fewer guide steps than this in an exposure say too little to judge it:
/// a 3 s frame sees one or two.
pub const MIN_GUIDE_STEPS: usize = 3;

/// One guide step: the star's offset from the lock position on each mount
/// axis, in guide-camera pixels, and when the host received it.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GuideTraceStep {
    pub at_unix_ms: i64,
    pub ra_px: f64,
    pub dec_px: f64,
}

/// How far the guide star wandered during an exposure, in arcseconds on the
/// sky. The mean position is removed: a steady offset from the lock
/// position does not smear a frame, movement does.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GuideExcursion {
    /// The guide steps the exposure saw.
    pub steps: u32,
    /// Root mean square distance from the exposure's mean position.
    pub rms_arcsec: f64,
    /// The largest distance from that mean.
    pub peak_arcsec: f64,
}

impl GuideExcursion {
    /// The excursion over `steps` at `pixel_scale` arcsec per guide pixel;
    /// `None` with fewer than [`MIN_GUIDE_STEPS`] or no scale.
    pub fn of(steps: &[GuideTraceStep], pixel_scale: Option<f64>) -> Option<Self> {
        let scale = pixel_scale.filter(|s| s.is_finite() && *s > 0.0)?;
        if steps.len() < MIN_GUIDE_STEPS {
            return None;
        }
        let n = steps.len() as f64;
        let mean_ra = steps.iter().map(|s| s.ra_px).sum::<f64>() / n;
        let mean_dec = steps.iter().map(|s| s.dec_px).sum::<f64>() / n;
        let distances = steps
            .iter()
            .map(|s| (s.ra_px - mean_ra).hypot(s.dec_px - mean_dec));
        let (sum_sq, peak) =
            distances.fold((0.0, 0.0_f64), |(sq, peak), d| (sq + d * d, peak.max(d)));
        Some(Self {
            steps: steps.len() as u32,
            rms_arcsec: (sum_sq / n).sqrt() * scale,
            peak_arcsec: peak * scale,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::quality::{
        grade_frame_with_baselines, FrameBaselines, FrameGrade, FrameMetrics, ImageQualityCheck,
        RejectReason,
    };

    /// PHD2's guide steps (seconds into the exposure, RA and Dec distance in
    /// guide pixels at 1.41 arcsec/px) during three 30 s Ha frames of M42 on
    /// 2026-12-16, from PHD2_GuideLog_2026-12-16_214141.txt. Ha_0012's stars
    /// were 2.2:1 (eccentricity 0.89), its neighbors' about 1.3:1.
    const HA_0011: &[(f64, f64, f64)] = &[
        (0.4, -2.611, 1.534),
        (3.0, 2.675, 2.258),
        (5.3, 2.281, 0.399),
        (7.9, 1.904, -2.321),
        (10.3, -4.56, 0.241),
        (13.2, -4.182, 3.182),
        (15.9, -3.436, 1.984),
        (18.6, 1.294, 3.571),
        (21.1, -0.569, 2.184),
        (23.4, -0.048, 0.684),
        (25.8, -0.74, 1.968),
        (28.4, 0.595, 2.553),
    ];
    const HA_0012: &[(f64, f64, f64)] = &[
        (2.2, 2.892, 0.637),
        (6.4, 19.658, 3.163),
        (9.8, -9.677, -3.885),
        (12.8, -5.745, 3.93),
        (15.8, 1.369, 3.097),
        (18.4, -3.356, 1.379),
        (21.8, -4.091, 2.153),
        (25.5, 11.509, 4.5),
        (28.5, 5.672, 1.141),
    ];
    const HA_0013: &[(f64, f64, f64)] = &[
        (2.2, -2.341, 1.936),
        (5.1, -1.56, 3.541),
        (7.9, 0.023, 4.047),
        (10.5, -4.69, 0.667),
        (13.4, 3.401, 2.914),
        (15.9, -1.875, 1.435),
        (18.3, 2.275, 0.685),
        (20.6, 0.344, 1.631),
        (23.3, 4.08, 1.02),
        (25.5, 0.193, 0.996),
    ];
    const GUIDE_SCALE: f64 = 1.41;

    fn steps(log: &[(f64, f64, f64)]) -> Vec<GuideTraceStep> {
        log.iter()
            .map(|&(secs, ra_px, dec_px)| GuideTraceStep {
                at_unix_ms: 1_797_478_533_000 + (secs * 1000.0) as i64,
                ra_px,
                dec_px,
            })
            .collect()
    }

    fn graded(log: &[(f64, f64, f64)], check: &ImageQualityCheck) -> FrameGrade {
        let metrics = FrameMetrics {
            hfr: Some(5.0),
            eccentricity: None,
            star_count: Some(150),
            trail: None,
            guide: GuideExcursion::of(&steps(log), Some(GUIDE_SCALE)),
        };
        grade_frame_with_baselines(check, &metrics, &FrameBaselines::default())
    }

    #[test]
    fn the_guide_error_during_ha_0012_stands_out_from_its_neighbors() {
        let of = |log| GuideExcursion::of(&steps(log), Some(GUIDE_SCALE)).unwrap();
        let (before, smeared, after) = (of(HA_0011), of(HA_0012), of(HA_0013));
        assert_eq!(smeared.steps, 9);
        assert!((smeared.rms_arcsec - 12.7).abs() < 0.1, "{smeared:?}");
        assert!((smeared.peak_arcsec - 24.9).abs() < 0.1, "{smeared:?}");
        for good in [before, after] {
            assert!(good.rms_arcsec < 4.2, "{good:?}");
            assert!(good.peak_arcsec < 7.0, "{good:?}");
        }

        let rms_check = ImageQualityCheck {
            guide_rms_limit_arcsec: Some(10.0),
            ..ImageQualityCheck::default()
        };
        assert!(graded(HA_0011, &rms_check).is_pass());
        assert!(graded(HA_0013, &rms_check).is_pass());
        let grade = graded(HA_0012, &rms_check);
        assert!(
            matches!(
                grade.reject_reason(),
                Some(RejectReason::GuideRmsAboveLimit { steps: 9, .. })
            ),
            "{grade:?}"
        );
        assert_eq!(
            grade.reject_reason().unwrap().to_string(),
            "guide error 12.7 arcsec RMS during the exposure (peak 24.9 arcsec over 9 guide \
             steps); limit 10.0 arcsec RMS"
        );
        // A large guide error does not always smear the stars (the M42 night
        // had round frames with one), so it does not hold autofocus the way a
        // trailed frame does.
        assert!(!grade.reject_reason().unwrap().stars_trailed());

        let peak_check = ImageQualityCheck {
            guide_peak_limit_arcsec: Some(20.0),
            ..ImageQualityCheck::default()
        };
        assert!(graded(HA_0011, &peak_check).is_pass());
        assert!(matches!(
            graded(HA_0012, &peak_check).reject_reason(),
            Some(RejectReason::GuidePeakAboveLimit { .. })
        ));
    }

    #[test]
    fn too_few_steps_or_no_scale_is_not_judged() {
        // A 3 s frame sees one or two guide steps.
        assert_eq!(
            GuideExcursion::of(&steps(&HA_0012[1..3]), Some(GUIDE_SCALE)),
            None
        );
        assert_eq!(GuideExcursion::of(&steps(HA_0012), None), None);
        assert_eq!(GuideExcursion::of(&steps(HA_0012), Some(0.0)), None);
        // Off by default: a check with no guide limit passes Ha_0012.
        let check = ImageQualityCheck {
            hfr_baseline_percent: Some(50.0),
            ..ImageQualityCheck::default()
        };
        assert!(graded(HA_0012, &check).is_pass());
        assert!(!ImageQualityCheck::default().is_active());
    }
}
