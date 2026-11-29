//! Equatorial to horizontal (altitude/azimuth) and back. Azimuth runs from
//! north through east in `[0, 360)`; longitude is east-positive.

use chrono::{DateTime, Utc};

/// Altitude and azimuth (degrees) of a position at hour angle `ha_hours` and
/// Dec `dec_degrees`, seen from `latitude`.
pub fn alt_az_from_hour_angle(ha_hours: f64, dec_degrees: f64, latitude: f64) -> (f64, f64) {
    let ha_rad = (ha_hours * 15.0).to_radians();
    let dec_rad = dec_degrees.to_radians();
    let lat_rad = latitude.to_radians();

    let sin_alt = lat_rad.sin() * dec_rad.sin() + lat_rad.cos() * dec_rad.cos() * ha_rad.cos();
    let altitude = sin_alt.clamp(-1.0, 1.0).asin();

    let azimuth = (-ha_rad.sin() * dec_rad.cos())
        .atan2(dec_rad.sin() * lat_rad.cos() - dec_rad.cos() * lat_rad.sin() * ha_rad.cos());

    let azimuth_degrees = azimuth.to_degrees().rem_euclid(360.0);
    (altitude.to_degrees(), azimuth_degrees)
}

/// Inverse of [`alt_az_from_hour_angle`]: `(hour_angle_hours, dec_degrees)`
/// of the direction at `altitude_degrees`/`azimuth_degrees` seen from
/// `latitude`. The hour angle is in (-12, 12].
pub fn hour_angle_from_alt_az(
    altitude_degrees: f64,
    azimuth_degrees: f64,
    latitude: f64,
) -> (f64, f64) {
    let alt_rad = altitude_degrees.to_radians();
    let az_rad = azimuth_degrees.to_radians();
    let lat_rad = latitude.to_radians();

    let sin_dec = alt_rad.sin() * lat_rad.sin() + alt_rad.cos() * lat_rad.cos() * az_rad.cos();
    let dec = sin_dec.clamp(-1.0, 1.0).asin();

    let ha = (-az_rad.sin() * alt_rad.cos())
        .atan2(alt_rad.sin() * lat_rad.cos() - alt_rad.cos() * lat_rad.sin() * az_rad.cos());

    (ha.to_degrees() / 15.0, dec.to_degrees())
}

/// A target's altitude in degrees above the horizon at a given time.
pub fn calculate_altitude(
    ra_hours: f64,
    dec_degrees: f64,
    latitude: f64,
    longitude: f64,
    time: DateTime<Utc>,
) -> f64 {
    calculate_alt_az(ra_hours, dec_degrees, latitude, longitude, time).0
}

/// Equatorial coordinates of date to `(altitude, azimuth)` degrees for an
/// observer at a given time.
pub fn calculate_alt_az(
    ra_hours: f64,
    dec_degrees: f64,
    latitude: f64,
    longitude: f64,
    time: DateTime<Utc>,
) -> (f64, f64) {
    let lst = crate::local_sidereal_time(crate::julian_day(&time), longitude);
    alt_az_from_hour_angle(crate::hour_angle(ra_hours, lst), dec_degrees, latitude)
}

/// Inverse of [`calculate_alt_az`]: `(ra_hours, dec_degrees)` with RA in
/// `[0, 24)`.
pub fn alt_az_to_ra_dec(
    altitude_degrees: f64,
    azimuth_degrees: f64,
    latitude: f64,
    longitude: f64,
    time: DateTime<Utc>,
) -> (f64, f64) {
    let (ha_hours, dec) = hour_angle_from_alt_az(altitude_degrees, azimuth_degrees, latitude);
    let lst = crate::local_sidereal_time(crate::julian_day(&time), longitude);
    ((lst - ha_hours).rem_euclid(24.0), dec)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{julian_day, local_sidereal_time};
    use chrono::TimeZone;

    fn evening() -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 7, 28, 3, 17, 0).unwrap()
    }

    /// `calculate_altitude` feeds the AltitudeLimit trigger; it must agree with
    /// the full horizontal transform everywhere, not only land in 0..90.
    #[test]
    fn altitude_agrees_with_the_full_horizontal_transform() {
        let (latitude, longitude) = (40.0, -75.0);
        let time = evening();
        let lst = local_sidereal_time(julian_day(&time), longitude);
        for (ha, dec) in [(0.0, 10.0), (2.5, 30.0), (-4.0, -20.0), (7.0, 60.0)] {
            let ra = (lst - ha).rem_euclid(24.0);
            let alt = calculate_altitude(ra, dec, latitude, longitude, time);
            let (expected, _) = calculate_alt_az(ra, dec, latitude, longitude, time);
            assert!(
                (alt - expected).abs() < 1e-6,
                "HA {ha}h Dec {dec}: altitude {alt} vs {expected}"
            );
        }
        // Transit of a southern target: 90 - lat + dec.
        let transit = calculate_altitude(lst, 10.0, latitude, longitude, time);
        assert!((transit - 60.0).abs() < 0.01, "transit altitude {transit}");
    }

    /// The celestial pole sits at altitude = latitude, due north, for every
    /// observer at every instant.
    #[test]
    fn pole_sits_at_latitude_due_north() {
        for latitude in [10.0, 40.0, 65.0] {
            let (alt, az) = calculate_alt_az(6.0, 90.0, latitude, -75.0, evening());
            assert!(
                (alt - latitude).abs() < 0.01,
                "pole altitude {alt} should equal latitude {latitude}"
            );
            let north_error = (az - 360.0).abs().min(az.abs());
            assert!(north_error < 0.01, "pole azimuth {az} should be due north");
        }
    }

    /// A target whose declination equals the observer's latitude passes through
    /// the zenith at transit, when LST equals its RA.
    #[test]
    fn target_at_transit_reaches_the_zenith() {
        let (latitude, longitude) = (40.0, -75.0);
        let lst = local_sidereal_time(julian_day(&evening()), longitude);
        let (alt, _) = calculate_alt_az(lst, latitude, latitude, longitude, evening());
        assert!((alt - 90.0).abs() < 0.01, "got {alt}");
    }

    /// Transit altitude of a southern target from a northern site is
    /// `90 - lat + dec`, and it culminates due south. Six hours east of the
    /// meridian on the equator is due east, on the horizon.
    #[test]
    fn meridian_and_six_hours_east() {
        let (alt, az) = alt_az_from_hour_angle(0.0, 10.0, 40.0);
        assert!((alt - 60.0).abs() < 1e-9 && (az - 180.0).abs() < 1e-9);
        let (alt, az) = alt_az_from_hour_angle(-6.0, 0.0, 40.0);
        assert!(alt.abs() < 1e-9 && (az - 90.0).abs() < 1e-9);
        let (alt, _) = alt_az_from_hour_angle(5.0, 90.0, 40.0);
        assert!((alt - 40.0).abs() < 1e-9);
    }

    /// Dec −80° from latitude +40° never rises: its maximum possible altitude
    /// is 90 − 40 − 80 = −30°, at every hour angle.
    #[test]
    fn permanently_invisible_target_never_reads_above_the_horizon() {
        let base = Utc.with_ymd_and_hms(2026, 7, 28, 0, 0, 0).unwrap();
        for hour in 0..24 {
            let time = base + chrono::Duration::hours(hour);
            let (alt, _) = calculate_alt_az(5.5, -80.0, 40.0, -75.0, time);
            assert!(alt <= -29.99, "altitude {alt} at hour {hour}");
        }
    }

    /// The horizontal transform must be invertible, or an alt/az slew cannot be
    /// stored as the equatorial pointing it actually produced.
    #[test]
    fn alt_az_round_trips_through_ra_dec() {
        let (latitude, longitude) = (40.0, -75.0);
        for (ra, dec) in [(5.5, 30.0), (18.25, -12.0), (0.5, 65.0), (12.0, 0.0)] {
            let (alt, az) = calculate_alt_az(ra, dec, latitude, longitude, evening());
            let (ra_back, dec_back) = alt_az_to_ra_dec(alt, az, latitude, longitude, evening());
            assert!(
                (dec_back - dec).abs() < 1e-6,
                "Dec {dec} round-tripped to {dec_back}"
            );
            let ra_error = (ra_back - ra).abs().min(24.0 - (ra_back - ra).abs());
            assert!(ra_error < 1e-6, "RA {ra} round-tripped to {ra_back}");
        }
    }
}
