//! How a polar-alignment frame is plate solved.
//!
//! Every frame is taken within ~30° of the celestial pole with the mount
//! pointing where the mount says it points. That position hint lets ASTAP
//! search one cone of sky instead of all of it, several times faster. The
//! pointing model is unaligned during polar alignment (that is what the run
//! fixes), so the hint carries a generous search radius instead of the 5° a
//! centering solve uses, and a hinted attempt that fails falls back to a blind
//! solve.

use super::motion::POLE_REGION_OFFSET_DEG;
use crate::device_ops::{DeviceOps, SolveCone};

/// Search radius for a polar-alignment hinted solve, in degrees.
///
/// The measurement points sit [`POLE_REGION_OFFSET_DEG`] from the pole, so a
/// radius of the same size covers the entire pole region the run can be
/// pointing at even if the mount's idea of its own position is wrong by the
/// full width of that region.
pub const POLAR_SOLVE_SEARCH_RADIUS_DEG: f64 = POLE_REGION_OFFSET_DEG;

/// Largest `-r` ASTAP accepts: half the sky, measured from the hint, is every
/// direction there is.
pub const ASTAP_MAX_SEARCH_RADIUS_DEG: f64 = 180.0;

/// Per-frame solve budget when the caller does not specify one: covers the
/// hinted attempt, the blind one behind it, and the margin ASTAP needs to
/// report its own timeout on a full-resolution frame.
pub const DEFAULT_POLAR_SOLVE_TIMEOUT_SECS: f64 = 90.0;

/// Search radius for an adjustment frame solved from the previous one, in
/// degrees. A turn of an altitude or azimuth bolt moves the field by
/// arcminutes; three degrees still holds several full turns between frames.
pub const ADJUSTMENT_SOLVE_SEARCH_RADIUS_DEG: f64 = 3.0;

const _: () = assert!(ADJUSTMENT_SOLVE_SEARCH_RADIUS_DEG < POLAR_SOLVE_SEARCH_RADIUS_DEG);

/// Frames wider than this on their long side are downsampled for the solve.
/// ASTAP needs stars, not pixels.
const POLAR_DOWNSAMPLE_LONG_SIDE_PX: u32 = 3000;

/// The ASTAP `-z` factor meaning "read the frame as it is".
pub(crate) const NO_DOWNSAMPLE: u32 = 1;

/// Build a solve hint from a mount position report (RA in hours).
///
/// `None` for a report that cannot be a position (a NaN from a driver that
/// failed to read the axis, or a declination outside the sphere): a
/// confidently wrong hint sends ASTAP to search a cone the field is not in.
pub fn polar_solve_hint_from_mount(ra_hours: f64, dec_degrees: f64) -> Option<SolveCone> {
    if !ra_hours.is_finite() || !dec_degrees.is_finite() {
        return None;
    }
    if !(-90.0..=90.0).contains(&dec_degrees) {
        return None;
    }
    Some(SolveCone {
        ra_degrees: (ra_hours.rem_euclid(24.0)) * 15.0,
        dec_degrees,
        radius_deg: POLAR_SOLVE_SEARCH_RADIUS_DEG.clamp(0.0, ASTAP_MAX_SEARCH_RADIUS_DEG),
    })
}

/// The mount's position as a solve hint, or `None` (solve blind) when it
/// cannot say.
pub(crate) async fn read_polar_solve_hint(
    device_ops: &dyn DeviceOps,
    mount_id: &str,
) -> Option<SolveCone> {
    match device_ops.mount_get_coordinates(mount_id).await {
        Ok((ra_hours, dec_degrees)) => {
            let hint = polar_solve_hint_from_mount(ra_hours, dec_degrees);
            if hint.is_none() {
                tracing::warn!(
                    "Polar alignment: mount reported an unusable position \
                     (RA {:?} h, Dec {:?}°); solving blind",
                    ra_hours,
                    dec_degrees
                );
            }
            hint
        }
        Err(e) => {
            tracing::warn!(
                "Polar alignment: could not read the mount position for a solve hint ({}); \
                 solving blind",
                e
            );
            None
        }
    }
}

/// The ASTAP `-z` downsample factor for a polar-alignment frame.
///
/// Binning and downsampling compound, so a frame already binned in hardware
/// is solved as it is and only an unbinned oversized frame is downsampled.
pub fn polar_solve_downsample(width_px: u32, height_px: u32, binning: i32) -> u32 {
    if binning >= 2 {
        return NO_DOWNSAMPLE;
    }
    if width_px.max(height_px) > POLAR_DOWNSAMPLE_LONG_SIDE_PX {
        2
    } else {
        NO_DOWNSAMPLE
    }
}

/// Binning for the adjustment frames: the run's own, but never finer than 2x2.
pub fn adjustment_binning(run_binning: i32) -> i32 {
    run_binning.max(2)
}

/// Where to look for an adjustment frame: around the last solved frame when
/// there is one, else where the mount says it points (or blind).
pub fn adjustment_solve_hint(
    last_solved: Option<(f64, f64)>,
    mount_hint: Option<SolveCone>,
) -> Option<SolveCone> {
    match last_solved {
        Some((ra_degrees, dec_degrees)) => Some(SolveCone {
            ra_degrees,
            dec_degrees,
            radius_deg: ADJUSTMENT_SOLVE_SEARCH_RADIUS_DEG,
        }),
        None => mount_hint,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_mount_report_becomes_a_degrees_hint() {
        let hint = polar_solve_hint_from_mount(2.0, 58.27).expect("a finite report is a hint");
        assert!(
            (hint.ra_degrees - 30.0).abs() < 1e-9,
            "hours must become degrees"
        );
        assert!((hint.dec_degrees - 58.27).abs() < 1e-9);
    }

    /// A mount that has wrapped past 24 h (or reports a negative hour angle as
    /// RA) still names a real place in the sky.
    #[test]
    fn a_wrapped_right_ascension_folds_into_the_circle() {
        let hint = polar_solve_hint_from_mount(25.0, 0.0).expect("hint");
        assert!((hint.ra_degrees - 15.0).abs() < 1e-9);
        let hint = polar_solve_hint_from_mount(-1.0, 0.0).expect("hint");
        assert!((hint.ra_degrees - 345.0).abs() < 1e-9);
    }

    #[test]
    fn the_search_radius_covers_the_pole_region_and_is_clamped() {
        let hint = polar_solve_hint_from_mount(6.0, 60.0).expect("hint");
        assert!(
            hint.radius_deg >= POLE_REGION_OFFSET_DEG,
            "the points sit {}° from the pole; a smaller radius can miss them",
            POLE_REGION_OFFSET_DEG
        );
        assert!(hint.radius_deg <= ASTAP_MAX_SEARCH_RADIUS_DEG);
    }

    #[test]
    fn an_unusable_mount_report_produces_no_hint() {
        assert!(polar_solve_hint_from_mount(f64::NAN, 45.0).is_none());
        assert!(polar_solve_hint_from_mount(3.0, f64::NAN).is_none());
        assert!(polar_solve_hint_from_mount(3.0, 91.0).is_none());
        assert!(polar_solve_hint_from_mount(3.0, -91.0).is_none());
    }

    #[test]
    fn a_large_unbinned_frame_is_downsampled() {
        assert_eq!(polar_solve_downsample(4656, 3520, 1), 2);
    }

    #[test]
    fn an_already_binned_frame_is_never_downsampled_again() {
        assert_eq!(polar_solve_downsample(4656, 3520, 2), NO_DOWNSAMPLE);
        assert_eq!(polar_solve_downsample(2328, 1760, 2), NO_DOWNSAMPLE);
        assert_eq!(polar_solve_downsample(1164, 880, 4), NO_DOWNSAMPLE);
    }

    #[test]
    fn a_small_unbinned_frame_is_left_alone() {
        assert_eq!(polar_solve_downsample(3000, 2000, 1), NO_DOWNSAMPLE);
        assert_eq!(polar_solve_downsample(1936, 1096, 1), NO_DOWNSAMPLE);
    }

    #[test]
    fn adjustment_frames_are_binned_at_least_two_by_two() {
        assert_eq!(adjustment_binning(1), 2);
        assert_eq!(adjustment_binning(2), 2);
        assert_eq!(adjustment_binning(4), 4);
    }

    #[test]
    fn a_solved_adjustment_frame_narrows_the_next_search_to_its_field() {
        let mount = SolveCone {
            ra_degrees: 10.0,
            dec_degrees: 80.0,
            radius_deg: POLAR_SOLVE_SEARCH_RADIUS_DEG,
        };
        let next = adjustment_solve_hint(Some((37.5, 88.9)), Some(mount)).unwrap();
        assert_eq!((next.ra_degrees, next.dec_degrees), (37.5, 88.9));
        assert_eq!(next.radius_deg, ADJUSTMENT_SOLVE_SEARCH_RADIUS_DEG);
    }

    #[test]
    fn the_first_adjustment_frame_still_uses_the_mount_or_solves_blind() {
        let mount = SolveCone {
            ra_degrees: 10.0,
            dec_degrees: 80.0,
            radius_deg: POLAR_SOLVE_SEARCH_RADIUS_DEG,
        };
        assert_eq!(adjustment_solve_hint(None, Some(mount)), Some(mount));
        assert_eq!(adjustment_solve_hint(None, None), None);
    }
}
