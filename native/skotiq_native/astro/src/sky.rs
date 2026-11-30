//! Where a catalog target stands for an observer at an instant. Targets come in
//! J2000 and sidereal time is of date, so every quantity here is taken against
//! the target's place of date.

use chrono::{DateTime, Utc};

/// A J2000 target's place in the sky of an observer at one instant.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TargetSkyState {
    /// Degrees above the horizon, without refraction.
    pub altitude_degrees: f64,
    /// Degrees from north through east.
    pub azimuth_degrees: f64,
    /// Signed hour angle in hours, in (-12, 12]: negative is east of the
    /// meridian.
    pub hour_angle_hours: f64,
}

/// Altitude, azimuth and hour angle of the J2000 target `ra_hours`/
/// `dec_degrees` for an observer at `latitude`/`longitude` at `when`.
pub fn target_sky_state(
    ra_hours: f64,
    dec_degrees: f64,
    latitude: f64,
    longitude: f64,
    when: DateTime<Utc>,
) -> TargetSkyState {
    let (ra_of_date, dec_of_date) = crate::target_of_date(ra_hours, dec_degrees, when);
    let hour_angle_hours = hour_angle_of_date(ra_of_date, longitude, when);
    let (altitude_degrees, azimuth_degrees) =
        crate::alt_az_from_hour_angle(hour_angle_hours, dec_of_date, latitude);
    TargetSkyState {
        altitude_degrees,
        azimuth_degrees,
        hour_angle_hours,
    }
}

/// Signed hour angle in hours, in (-12, 12], of the J2000 target
/// `ra_hours`/`dec_degrees` at `longitude` at `when`.
pub fn target_hour_angle(
    ra_hours: f64,
    dec_degrees: f64,
    longitude: f64,
    when: DateTime<Utc>,
) -> f64 {
    let (ra_of_date, _) = crate::target_of_date(ra_hours, dec_degrees, when);
    hour_angle_of_date(ra_of_date, longitude, when)
}

fn hour_angle_of_date(ra_of_date_hours: f64, longitude: f64, when: DateTime<Utc>) -> f64 {
    let lst = crate::local_sidereal_time(crate::julian_day(&when), longitude);
    crate::hour_angle(ra_of_date_hours, lst)
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;

    #[test]
    fn the_sky_state_is_the_place_of_date_seen_from_the_site() {
        let when = Utc.with_ymd_and_hms(2026, 10, 19, 3, 0, 0).unwrap();
        let (ra, dec, lat, lon) = (2.5, 42.3, 40.0, -105.0);
        let sky = target_sky_state(ra, dec, lat, lon, when);
        let (ra_d, dec_d) = crate::target_of_date(ra, dec, when);
        let (alt, az) = crate::calculate_alt_az(ra_d, dec_d, lat, lon, when);
        assert_eq!(sky.altitude_degrees, alt);
        assert_eq!(sky.azimuth_degrees, az);
        assert_eq!(sky.hour_angle_hours, target_hour_angle(ra, dec, lon, when));
        let j2000 = crate::hour_angle(
            ra,
            crate::local_sidereal_time(crate::julian_day(&when), lon),
        );
        let shift_min = (j2000 - sky.hour_angle_hours) * 60.0;
        assert!((1.0..2.0).contains(&shift_min), "{shift_min}");
    }
}
