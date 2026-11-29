//! Julian Day, mean sidereal time and hour angle.

use chrono::{DateTime, Datelike, Timelike, Utc};

/// Sidereal time elapsed per unit of solar (UTC) time: the rate a target's
/// hour angle grows and a stopped mount's right ascension falls behind.
pub const SIDEREAL_PER_SOLAR: f64 = 1.002_737_909_35;

/// The sky's rotation relative to the ground, degrees per second of time.
pub const SIDEREAL_DEGREES_PER_SECOND: f64 = 360.985_647_366_29 / 86_400.0;

/// Julian Day of a UTC instant (Meeus, Astronomical Algorithms, 7.1), to the
/// whole second.
///
/// The second is kept whole on purpose: values computed from two reads of the
/// clock in the same second (a mount read-back and the frame header written
/// from it) come out identical.
pub fn julian_day(dt: &DateTime<Utc>) -> f64 {
    let year = dt.year();
    let month = dt.month() as i32;
    let day = f64::from(dt.day());
    let hour =
        f64::from(dt.hour()) + f64::from(dt.minute()) / 60.0 + f64::from(dt.second()) / 3600.0;

    let (y, m) = if month <= 2 {
        (year - 1, month + 12)
    } else {
        (year, month)
    };

    let a = (f64::from(y) / 100.0).floor();
    let b = 2.0 - a + (a / 4.0).floor();

    (365.25 * (f64::from(y) + 4716.0)).floor()
        + (30.6001 * (f64::from(m) + 1.0)).floor()
        + day
        + hour / 24.0
        + b
        - 1524.5
}

/// Julian Day of a UTC instant to the millisecond, for a driver that turns
/// sidereal time straight into motor positions.
pub fn julian_day_precise(dt: &DateTime<Utc>) -> f64 {
    dt.timestamp_millis() as f64 / 86_400_000.0 + 2_440_587.5
}

/// Greenwich mean sidereal time at Julian Day `jd`, degrees, not reduced to
/// one turn (IAU 1982, Meeus 12.4).
pub fn greenwich_mean_sidereal_degrees(jd: f64) -> f64 {
    let t = (jd - 2451545.0) / 36525.0;
    280.46061837 + 360.98564736629 * (jd - 2451545.0) + 0.000387933 * t * t - t * t * t / 38710000.0
}

/// Local mean sidereal time in hours, in [0, 24), at Julian Day `jd` for an
/// observer at `longitude` degrees (east positive, west negative); IAU 1982,
/// Meeus 12.4.
pub fn local_sidereal_time(jd: f64, longitude: f64) -> f64 {
    let lst = (greenwich_mean_sidereal_degrees(jd) + longitude) % 360.0;

    if lst < 0.0 {
        (lst + 360.0) / 15.0
    } else {
        lst / 15.0
    }
}

/// A target's hour angle in hours from its RA and the local sidereal time,
/// normalized to (-12, 12]: negative is east of the meridian (approaching),
/// positive is west of it (past the meridian).
pub fn hour_angle(ra_hours: f64, lst_hours: f64) -> f64 {
    wrap_hours(lst_hours - ra_hours)
}

/// A difference of two right ascensions or sidereal times, in hours, as the
/// shorter way round the sky: in (-12, 12]. Half a day either way is +12.
pub fn wrap_hours(delta: f64) -> f64 {
    let wrapped = delta.rem_euclid(24.0);
    if wrapped > 12.0 {
        wrapped - 24.0
    } else {
        wrapped
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;

    /// One second of right ascension or sidereal time is 15 arcseconds, so
    /// an arcsecond of sky is this many hours.
    const ARCSECOND_IN_HOURS: f64 = 1.0 / 15.0 / 3600.0;

    fn hms(h: f64, m: f64, s: f64) -> f64 {
        h + m / 60.0 + s / 3600.0
    }

    /// Meeus, Astronomical Algorithms (2nd ed.), examples 7.a and 12.a/12.b.
    #[test]
    fn julian_day_and_sidereal_time_match_published_values() {
        let j2000 = Utc.with_ymd_and_hms(2000, 1, 1, 12, 0, 0).unwrap();
        assert_eq!(julian_day(&j2000), 2_451_545.0);

        let sputnik = Utc.with_ymd_and_hms(1957, 10, 4, 19, 26, 24).unwrap();
        assert!((julian_day(&sputnik) - 2_436_116.31).abs() < 1e-9);

        let midnight = Utc.with_ymd_and_hms(1987, 4, 10, 0, 0, 0).unwrap();
        assert_eq!(julian_day(&midnight), 2_446_895.5);
        let gmst = local_sidereal_time(julian_day(&midnight), 0.0);
        assert!(
            (gmst - hms(13.0, 10.0, 46.3668)).abs() < ARCSECOND_IN_HOURS,
            "GMST {gmst} h"
        );

        let evening = Utc.with_ymd_and_hms(1987, 4, 10, 19, 21, 0).unwrap();
        let gmst = local_sidereal_time(julian_day(&evening), 0.0);
        assert!(
            (gmst - hms(8.0, 34.0, 57.0896)).abs() < ARCSECOND_IN_HOURS,
            "GMST {gmst} h"
        );
        // An observer 77.0656 deg west is that many degrees of sidereal time
        // behind Greenwich.
        let lst = local_sidereal_time(julian_day(&evening), -77.0656);
        assert!(
            (wrap_hours(lst - (gmst - 77.0656 / 15.0))).abs() < ARCSECOND_IN_HOURS,
            "LST {lst} h"
        );
    }

    /// Two reads of the clock inside one second give one Julian Day.
    #[test]
    fn julian_day_is_whole_seconds() {
        let j2000 = Utc.with_ymd_and_hms(2000, 1, 1, 12, 0, 0).unwrap();
        let later = j2000 + chrono::Duration::milliseconds(617);
        assert_eq!(julian_day(&later), julian_day(&j2000));
        let next = j2000 + chrono::Duration::seconds(1);
        let days = julian_day(&next) - julian_day(&j2000);
        assert!(
            (days * 86_400.0 - 1.0).abs() < 1e-4,
            "{} s",
            days * 86_400.0
        );
    }

    /// The precise Julian Day keeps the milliseconds the whole-second one
    /// drops, and agrees with it on a whole second.
    #[test]
    fn precise_julian_day_keeps_milliseconds() {
        let j2000 = Utc.with_ymd_and_hms(2000, 1, 1, 12, 0, 0).unwrap();
        assert_eq!(julian_day_precise(&j2000), 2_451_545.0);
        let later = j2000 + chrono::Duration::milliseconds(617);
        let seconds = (julian_day_precise(&later) - julian_day_precise(&j2000)) * 86_400.0;
        assert!((seconds - 0.617).abs() < 1e-4, "{seconds} s");
        let sputnik = Utc.with_ymd_and_hms(1957, 10, 4, 19, 26, 24).unwrap();
        assert!((julian_day_precise(&sputnik) - julian_day(&sputnik)).abs() < 1e-9);
    }

    #[test]
    fn hour_angle_is_lst_minus_ra_the_short_way() {
        assert!((hour_angle(12.0, 12.0) - 0.0).abs() < 0.001);
        assert!((hour_angle(12.0, 13.0) - 1.0).abs() < 0.001);
        assert!((hour_angle(12.0, 11.0) + 1.0).abs() < 0.001);
        assert!((hour_angle(1.0, 23.0) + 2.0).abs() < 0.001);
        assert!((-12.0..=12.0).contains(&hour_angle(0.0, 15.0)));
        assert!((-12.0..=12.0).contains(&hour_angle(20.0, 5.0)));
    }

    #[test]
    fn wrap_hours_takes_the_shorter_way_round() {
        for (delta, wrapped) in [
            (0.0, 0.0),
            (1.5, 1.5),
            (-1.5, -1.5),
            (23.0, -1.0),
            (-23.0, 1.0),
            (12.0, 12.0),
            (-12.0, 12.0),
            (36.0, 12.0),
            (24.0, 0.0),
            (-24.0, 0.0),
            (48.25, 0.25),
            (12.5, -11.5),
            (-12.5, 11.5),
        ] {
            assert!(
                (wrap_hours(delta) - wrapped).abs() < 1e-12,
                "{delta} h wrapped to {}, expected {wrapped}",
                wrap_hours(delta)
            );
        }
        assert_eq!(hour_angle(1.0, 23.0), -2.0);
        assert_eq!(hour_angle(23.0, 1.0), 2.0);
    }

    /// Instants walking the month-rollback branch, leap day, the century and
    /// 400-year Gregorian corrections, midnight, and both sides of J2000.
    fn range_instants() -> Vec<DateTime<Utc>> {
        vec![
            Utc.with_ymd_and_hms(2000, 1, 1, 12, 0, 0).unwrap(),
            Utc.with_ymd_and_hms(1999, 12, 31, 23, 59, 59).unwrap(),
            Utc.with_ymd_and_hms(2026, 1, 1, 0, 0, 0).unwrap(),
            Utc.with_ymd_and_hms(2026, 2, 28, 23, 59, 59).unwrap(),
            Utc.with_ymd_and_hms(2024, 2, 29, 6, 30, 15).unwrap(),
            Utc.with_ymd_and_hms(1900, 3, 1, 0, 0, 0).unwrap(),
            Utc.with_ymd_and_hms(2000, 3, 1, 0, 0, 0).unwrap(),
            Utc.with_ymd_and_hms(2100, 7, 4, 18, 45, 12).unwrap(),
            Utc.with_ymd_and_hms(2026, 8, 13, 3, 21, 44).unwrap(),
            Utc.with_ymd_and_hms(1957, 10, 4, 19, 28, 34).unwrap(),
        ]
    }

    #[test]
    fn local_sidereal_time_stays_in_range() {
        let longitudes = [0.0, -122.4194, 151.2093, 179.9999, -179.9999, -400.0];
        for dt in range_instants() {
            let jd = julian_day(&dt);
            for lon in longitudes {
                let lst = local_sidereal_time(jd, lon);
                assert!(
                    (0.0..24.0).contains(&lst),
                    "LST {lst} out of range at {dt} lon={lon}"
                );
            }
        }
    }
}
