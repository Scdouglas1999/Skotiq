//! When a target crosses the meridian, when a flip is due and which side of
//! the pier a German equatorial is on. The sky geometry under them is
//! `skotiq_astro_math`, re-exported here for the sequencer.

use chrono::{DateTime, Utc};

pub use skotiq_astro_math::{
    alt_az_from_hour_angle, alt_az_to_ra_dec, calculate_alt_az, calculate_altitude, hour_angle,
    julian_day, local_sidereal_time, target_hour_angle, target_of_date, target_sky_state,
    wrap_hours, TargetSkyState, SIDEREAL_PER_SOLAR,
};
pub use skotiq_device::PierSide;

/// Calculate the UTC time at which a target crosses the meridian for an
/// observer at `longitude` (west-negative).
pub fn calculate_meridian_crossing(
    ra_hours: f64,
    longitude: f64,
    current_time: DateTime<Utc>,
) -> DateTime<Utc> {
    let lst = local_sidereal_time(julian_day(&current_time), longitude);

    let mut time_to_crossing = ra_hours - lst;

    if time_to_crossing < 0.0 {
        time_to_crossing += 24.0;
    }
    if time_to_crossing > 24.0 {
        time_to_crossing -= 24.0;
    }

    let solar_hours = time_to_crossing / SIDEREAL_PER_SOLAR;
    let seconds = (solar_hours * 3600.0).round() as i64;

    current_time + chrono::Duration::seconds(seconds)
}

/// Calculate the UTC time at which a meridian flip should be triggered, given
/// how many minutes past the meridian the flip waits for. Longitude is
/// west-negative.
pub fn calculate_flip_time(
    ra_hours: f64,
    longitude: f64,
    current_time: DateTime<Utc>,
    minutes_past_meridian: f64,
) -> DateTime<Utc> {
    let meridian_crossing = calculate_meridian_crossing(ra_hours, longitude, current_time);
    meridian_crossing + chrono::Duration::seconds((minutes_past_meridian * 60.0) as i64)
}

/// Check whether a mount needs to flip now, given the target, the observer's
/// longitude (west-negative) and how many minutes past the meridian the flip
/// waits for.
pub fn should_flip_now(
    ra_hours: f64,
    longitude: f64,
    current_time: DateTime<Utc>,
    minutes_past_meridian: f64,
) -> bool {
    let lst = local_sidereal_time(julian_day(&current_time), longitude);
    hour_angle(ra_hours, lst) >= minutes_past_meridian / 60.0
}

/// How far the target is from the meridian and on which side, in whole
/// minutes of hour angle: "33 min before the meridian", "20 min past the
/// meridian".
pub(crate) fn meridian_offset_phrase(hour_angle_hours: f64) -> String {
    let minutes = (hour_angle_hours * 60.0).abs().round();
    if hour_angle_hours < 0.0 {
        format!("{minutes:.0} min before the meridian")
    } else {
        format!("{minutes:.0} min past the meridian")
    }
}

/// Determine which side of the pier a German equatorial should be on for a
/// given hour angle, following the ASCOM `SideOfPier` convention: `pierEast`
/// is the mount body on the EAST side of the pier looking WEST, `pierWest` is
/// the body on the WEST side looking EAST. Hour angle 0 counts as past the
/// meridian, which is the side a flip lands on.
pub fn expected_pier_side(hour_angle_hours: f64) -> PierSide {
    if hour_angle_hours < 0.0 {
        PierSide::West
    } else {
        PierSide::East
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;

    /// ASCOM `pierEast` means the mount body is on the EAST side of the pier
    /// looking WEST, which is where a German equatorial sits once its target
    /// has crossed the meridian (hour angle > 0). The mapping was inverted, so
    /// the simulated mount reported the opposite side from the one a real GEM
    /// would be on for the same pointing.
    #[test]
    fn test_expected_pier_side() {
        // Target east of the meridian (HA < 0): the mount is on the WEST side
        // of the pier, looking east.
        assert_eq!(expected_pier_side(-1.0), PierSide::West);
        assert_eq!(expected_pier_side(-5.0), PierSide::West);

        // Target west of the meridian (HA > 0): the mount is on the EAST side
        // of the pier, looking west.
        assert_eq!(expected_pier_side(1.0), PierSide::East);
        assert_eq!(expected_pier_side(5.0), PierSide::East);

        // Exactly on the meridian counts as past it — the side a flip lands on.
        assert_eq!(expected_pier_side(0.0), PierSide::East);
    }

    #[test]
    fn the_offset_phrase_names_the_side_of_the_meridian() {
        assert_eq!(meridian_offset_phrase(-0.551), "33 min before the meridian");
        assert_eq!(meridian_offset_phrase(-1.5), "90 min before the meridian");
        assert_eq!(meridian_offset_phrase(0.25), "15 min past the meridian");
        assert_eq!(meridian_offset_phrase(0.0), "0 min past the meridian");
    }

    #[test]
    fn test_should_flip_now() {
        let test_time = Utc.with_ymd_and_hms(2025, 3, 15, 0, 0, 0).unwrap();

        // For a target at RA = 12h, longitude = -75.0 (Eastern US)
        let jd = julian_day(&test_time);
        let lst = local_sidereal_time(jd, -75.0);

        // Set RA slightly behind LST (just past meridian)
        let ra_hours = lst - 0.1; // 6 minutes past meridian (0.1 hours)

        // Should flip if threshold is less than 6 minutes
        assert!(should_flip_now(ra_hours, -75.0, test_time, 5.0));

        // Should not flip if threshold is more than 6 minutes
        assert!(!should_flip_now(ra_hours, -75.0, test_time, 10.0));
    }

    #[test]
    fn test_meridian_crossing_in_future() {
        let test_time = Utc.with_ymd_and_hms(2025, 3, 15, 12, 0, 0).unwrap();

        // For any RA and longitude, crossing time should be within next 24 hours
        let crossing = calculate_meridian_crossing(10.0, -75.0, test_time);
        let duration = crossing.signed_duration_since(test_time);

        // Should be positive (in future) and less than 24 hours
        assert!(duration.num_seconds() > 0);
        assert!(duration.num_seconds() < 86400);
    }

    #[test]
    fn test_flip_time_calculation() {
        let test_time = Utc.with_ymd_and_hms(2025, 3, 15, 12, 0, 0).unwrap();

        let crossing = calculate_meridian_crossing(10.0, -75.0, test_time);
        let flip_time = calculate_flip_time(10.0, -75.0, test_time, 5.0);

        // Flip time should be 5 minutes after crossing
        let diff = flip_time.signed_duration_since(crossing);
        assert_eq!(diff.num_seconds(), 300); // 5 minutes = 300 seconds
    }

    /// The stored meridian-crossing time is what the MeridianFlip trigger
    /// compares the clock against, so at that instant the target must actually
    /// be on the meridian. The existing tests only checked the answer was
    /// within the next day, which a crossing computed from the wrong sign, the
    /// wrong day length or no sidereal correction all satisfy.
    #[test]
    fn at_the_computed_crossing_the_target_is_on_the_meridian() {
        let longitude = -75.0;
        let start = Utc.with_ymd_and_hms(2026, 9, 14, 1, 30, 0).unwrap();
        let lst_now = local_sidereal_time(julian_day(&start), longitude);
        // Targets east of the meridian by 0.5 h, 6 h and 11.5 h, and one
        // 0.25 h past it (whose next crossing is almost a sidereal day away).
        for ahead in [0.5, 6.0, 11.5, -0.25] {
            let ra = (lst_now + ahead).rem_euclid(24.0);
            let crossing = calculate_meridian_crossing(ra, longitude, start);
            let ha = hour_angle(ra, local_sidereal_time(julian_day(&crossing), longitude));
            assert!(
                ha.abs() * 3600.0 < 2.0,
                "RA {ra:.3}h: hour angle at the computed crossing is {:.1}s",
                ha * 3600.0
            );
            let wait_hours = crossing.signed_duration_since(start).num_seconds() as f64 / 3600.0;
            let expected = ahead.rem_euclid(24.0) * 0.99726957;
            assert!(
                (wait_hours - expected).abs() < 0.001,
                "RA {ra:.3}h: crossing in {wait_hours:.4}h, expected {expected:.4}h"
            );
        }
    }
}
