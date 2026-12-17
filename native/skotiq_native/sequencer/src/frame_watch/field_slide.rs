//! The main camera's field sliding while the guider holds its star: the
//! main and guide scopes moving relative to each other (differential
//! flexure, a loose guide scope or focuser).
//!
//! While guiding holds, the main field stays put to within the dithers and
//! the solver's noise. The watch adds up how far each guided frame's solved
//! center moved from the guided frame before it, and tells the operator once
//! per target when that adds up to a steady slide one way. A recenter moves
//! the mount on purpose, so frames on either side of one are not compared,
//! but the slide before it still counts: a recenter resets the position,
//! not the slide.

use super::classify::{FrameObservation, SolveOutcome};

/// The least the field must have slid, arcminutes.
pub const SLIDE_MIN_ARCMIN: f64 = 1.0;

/// ... over at least this much guided imaging, seconds.
pub const SLIDE_MIN_SECS: f64 = 5.0 * 60.0;

/// ... in at least this many steps from one frame to the next.
pub const SLIDE_MIN_STEPS: u32 = 2;

/// The net slide over the distance the center moved step by step: 1 for a
/// slide straight one way, near 0 for wander.
pub const SLIDE_MIN_STEADINESS: f64 = 0.7;

/// Frames further apart than this are not compared.
const MAX_FRAME_GAP_SECS: f64 = 30.0 * 60.0;

/// A steady slide of the main camera's field.
#[derive(Debug, Clone, PartialEq)]
pub struct FieldSlideReport {
    pub arcmin: f64,
    /// Guided imaging time the slide happened over.
    pub secs: f64,
    /// Which way the field moved on the sky ("north-east").
    pub toward: &'static str,
    pub frames: u32,
}

impl FieldSlideReport {
    pub fn arcmin_per_min(&self) -> f64 {
        self.arcmin / (self.secs / 60.0)
    }
}

#[derive(Debug, Clone, Copy)]
struct Fix {
    started_secs: f64,
    ra_deg: f64,
    dec_deg: f64,
}

#[derive(Debug, Default)]
pub struct FieldSlide {
    /// Target and pier side the sums belong to.
    key: Option<(Option<String>, Option<String>)>,
    last: Option<Fix>,
    recenters: Vec<f64>,
    east_arcmin: f64,
    north_arcmin: f64,
    path_arcmin: f64,
    secs: f64,
    steps: u32,
    told: bool,
}

impl FieldSlide {
    /// A recenter finished at `at_secs`, on the clock exposure starts are on.
    pub fn recentered(&mut self, at_secs: f64) {
        self.recenters.push(at_secs);
    }

    /// Take a frame; returns the slide the first time it is steady enough to
    /// tell.
    pub fn observe(&mut self, obs: &FrameObservation) -> Option<FieldSlideReport> {
        let key = (
            obs.target_id.clone().or_else(|| obs.target_name.clone()),
            obs.pier_side.clone(),
        );
        if self.key.as_ref() != Some(&key) {
            *self = Self {
                key: Some(key),
                recenters: std::mem::take(&mut self.recenters),
                ..Self::default()
            };
        }
        let held = obs.guide_rms.is_some() && !obs.guiding_lost && !obs.mount_not_tracking;
        let SolveOutcome::Solved {
            ra_deg, dec_deg, ..
        } = obs.solve
        else {
            return None;
        };
        if !held || !ra_deg.is_finite() || !dec_deg.is_finite() {
            self.last = None;
            return None;
        }
        let fix = Fix {
            started_secs: obs.exposure_started_secs,
            ra_deg,
            dec_deg,
        };
        let previous = self.last.replace(fix)?;
        let dt = fix.started_secs - previous.started_secs;
        let recentered_between = self
            .recenters
            .iter()
            .any(|at| *at > previous.started_secs && *at <= fix.started_secs);
        if dt <= 0.0 || dt > MAX_FRAME_GAP_SECS || recentered_between {
            return None;
        }
        let mut d_ra = fix.ra_deg - previous.ra_deg;
        if d_ra > 180.0 {
            d_ra -= 360.0;
        } else if d_ra < -180.0 {
            d_ra += 360.0;
        }
        let east = d_ra * fix.dec_deg.to_radians().cos() * 60.0;
        let north = (fix.dec_deg - previous.dec_deg) * 60.0;
        self.east_arcmin += east;
        self.north_arcmin += north;
        self.path_arcmin += east.hypot(north);
        self.secs += dt;
        self.steps += 1;

        let net = self.east_arcmin.hypot(self.north_arcmin);
        let steady = self.path_arcmin > 0.0 && net / self.path_arcmin >= SLIDE_MIN_STEADINESS;
        if self.told
            || net < SLIDE_MIN_ARCMIN
            || self.secs < SLIDE_MIN_SECS
            || self.steps < SLIDE_MIN_STEPS
            || !steady
        {
            return None;
        }
        self.told = true;
        Some(FieldSlideReport {
            arcmin: net,
            secs: self.secs,
            toward: compass(self.east_arcmin, self.north_arcmin),
            frames: self.steps + 1,
        })
    }
}

/// The compass word for a motion `east` and `north` on the sky.
fn compass(east: f64, north: f64) -> &'static str {
    const WORDS: [&str; 8] = [
        "north",
        "north-east",
        "east",
        "south-east",
        "south",
        "south-west",
        "west",
        "north-west",
    ];
    let bearing = east.atan2(north).to_degrees().rem_euclid(360.0);
    WORDS[((bearing / 45.0).round() as usize) % 8]
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A guided frame of M42 started at `local` (EST, "22:38") whose center
    /// is `arcmin` from the first frame's, toward the south-west.
    fn frame(local: &str, arcmin: f64) -> FrameObservation {
        let (h, m) = local.split_once(':').unwrap();
        let started = f64::from(h.parse::<u32>().unwrap() * 3600 + m.parse::<u32>().unwrap() * 60);
        let dec0: f64 = -5.39;
        let along = arcmin / 60.0 / std::f64::consts::SQRT_2;
        FrameObservation {
            save_path: format!("M42_{local}.fits"),
            target_name: Some("M42".into()),
            target_id: None,
            filter: Some("Ha".into()),
            exposure_secs: 30.0,
            exposure_started_secs: started,
            grader_reject: None,
            star_count: Some(110),
            hfr: Some(3.0),
            eccentricity: Some(0.5),
            altitude_deg: Some(40.0),
            azimuth_deg: Some(150.0),
            pier_side: Some("West".into()),
            solve: SolveOutcome::Solved {
                ra_deg: 83.82 - along / dec0.to_radians().cos(),
                dec_deg: dec0 - along,
                pixel_scale_arcsec: 0.77,
                rotation_deg: 0.0,
            },
            target_ra_deg: Some(83.82),
            target_dec_deg: Some(dec0),
            field_short_side_arcmin: Some(45.0),
            background_adu: Some(240.0),
            guide_rms: Some(crate::GuideRmsPx {
                ra: 3.0,
                dec: 2.8,
                total: 4.1,
            }),
            guiding_lost: false,
            mount_not_tracking: false,
        }
    }

    fn told(slide: &mut FieldSlide, frames: &[FrameObservation]) -> Vec<(f64, FieldSlideReport)> {
        frames
            .iter()
            .filter_map(|f| slide.observe(f).map(|r| (f.exposure_started_secs, r)))
            .collect()
    }

    /// Finding 42: against R_0003 the field was 0.2' off at 22:38, 0.7' at
    /// 22:45, 2.5' at 22:51, 4.0' at 22:54, 7.1' at 22:56 and 8.7' at 23:00,
    /// while PHD2 held its star.
    #[test]
    fn the_slide_of_finding_42_is_told_once_by_22_51() {
        let frames: Vec<_> = [
            ("22:38", 0.2),
            ("22:45", 0.7),
            ("22:51", 2.5),
            ("22:54", 4.0),
            ("22:56", 7.1),
            ("23:00", 8.7),
        ]
        .iter()
        .map(|(at, off)| frame(at, *off))
        .collect();
        let told = told(&mut FieldSlide::default(), &frames);
        assert_eq!(told.len(), 1, "{told:?}");
        let (at, report) = &told[0];
        assert_eq!(*at, frame("22:51", 0.0).exposure_started_secs);
        assert!((report.arcmin - 2.3).abs() < 0.01, "{report:?}");
        assert!((report.secs - 13.0 * 60.0).abs() < 1.0, "{report:?}");
        assert_eq!(report.toward, "south-west");
    }

    /// After the 23:02 recenter: 0.26' at 23:03:26, 0.44' at 23:05, 1.46' at
    /// 23:09, 2.23' at 23:13. A recenter between frames resets the position,
    /// not the slide.
    #[test]
    fn a_slide_across_recenters_still_adds_up() {
        let mut slide = FieldSlide::default();
        let before = [frame("22:38", 0.2), frame("22:45", 0.7)];
        assert!(told(&mut slide, &before).is_empty());
        slide.recentered(frame("23:02", 0.0).exposure_started_secs);
        // Back on target: the jump across the recenter is not counted.
        let after: Vec<_> = [("23:03", 0.26), ("23:05", 0.44), ("23:09", 1.46)]
            .iter()
            .map(|(at, off)| frame(at, *off))
            .collect();
        let told = told(&mut slide, &after);
        assert_eq!(told.len(), 1, "{told:?}");
        assert!((told[0].1.arcmin - 1.7).abs() < 0.01, "{told:?}");
    }

    #[test]
    fn unguided_frames_wander_and_recenters_are_not_a_slide() {
        // Unguided frames (guide RMS unknown) after a failed recenter.
        let mut slide = FieldSlide::default();
        let unguided: Vec<_> = [("22:38", 0.0), ("22:45", 1.0), ("22:51", 2.0)]
            .iter()
            .map(|(at, off)| {
                let mut f = frame(at, *off);
                f.guide_rms = None;
                f
            })
            .collect();
        assert!(told(&mut slide, &unguided).is_empty());

        // Dithers and solver noise: 0.3' back and forth for an hour.
        let mut slide = FieldSlide::default();
        let wander: Vec<_> = (0..60)
            .map(|i| {
                let at = format!("{}:{:02}", 22 + i / 60, i % 60);
                frame(&at, if i % 2 == 0 { 0.0 } else { 0.3 })
            })
            .collect();
        assert!(told(&mut slide, &wander).is_empty());

        // A recenter before every frame, each landing 1.3' from the last.
        let mut slide = FieldSlide::default();
        for i in 0..12u32 {
            let f = frame(&format!("22:{:02}", 10 + i * 4), 1.3 * f64::from(i));
            slide.recentered(f.exposure_started_secs - 1.0);
            assert!(slide.observe(&f).is_none());
        }
    }

    #[test]
    fn a_new_target_or_pier_side_starts_over() {
        let mut slide = FieldSlide::default();
        assert!(told(&mut slide, &[frame("22:38", 0.2), frame("22:45", 0.7)]).is_empty());
        let mut flipped = frame("22:51", 2.5);
        flipped.pier_side = Some("East".into());
        assert!(slide.observe(&flipped).is_none(), "the flip starts over");
    }
}
