//! Precession between J2000.0 and the mean equator and equinox of date.
//!
//! Every catalog, plate solve and internal coordinate in Skotiq is J2000. The
//! sky turns about the pole of date, and GOTO mounts mostly take coordinates
//! of date (ASCOM `equTopocentric`, INDI `EQUATORIAL_EOD_COORD`, LX200-protocol
//! mounts). The two frames drift apart by about 50.3" a year, some 22' in 2026.
//!
//! Precession only (IAU 1976, Meeus, *Astronomical Algorithms* 2nd ed., eq. 21.3
//! and 21.4, the rigorous rotation, stable at the pole): nutation (up to 17")
//! and annual aberration (up to 20.5") are inside every mount's pointing noise,
//! and plate-solve centering owns the last arcminute.

use chrono::{DateTime, Utc};

/// The three precession angles ζ, z and θ from J2000.0 to Julian Day `jd`,
/// radians.
fn angles(jd: f64) -> (f64, f64, f64) {
    let t = (jd - 2451545.0) / 36525.0;
    let arcsec = std::f64::consts::PI / (180.0 * 3600.0);
    let zeta = (2306.2181 + (0.30188 + 0.017998 * t) * t) * t * arcsec;
    let z = (2306.2181 + (1.09468 + 0.018203 * t) * t) * t * arcsec;
    let theta = (2004.3109 - (0.42665 + 0.041833 * t) * t) * t * arcsec;
    (zeta, z, theta)
}

/// J2000 (radians) to mean-of-date (radians, RA not wrapped).
fn j2000_to_date(ra0: f64, dec0: f64, jd: f64) -> (f64, f64) {
    let (zeta, z, theta) = angles(jd);
    let a = dec0.cos() * (ra0 + zeta).sin();
    let b = theta.cos() * dec0.cos() * (ra0 + zeta).cos() - theta.sin() * dec0.sin();
    let c = theta.sin() * dec0.cos() * (ra0 + zeta).cos() + theta.cos() * dec0.sin();
    (z + a.atan2(b), c.clamp(-1.0, 1.0).asin())
}

/// Mean-of-date (radians) to J2000 (radians, RA not wrapped): the same three
/// rotations in reverse order with their signs flipped.
fn date_to_j2000(ra: f64, dec: f64, jd: f64) -> (f64, f64) {
    let (zeta, z, theta) = angles(jd);
    let a = dec.cos() * (ra - z).sin();
    let b = theta.cos() * dec.cos() * (ra - z).cos() + theta.sin() * dec.sin();
    let c = -theta.sin() * dec.cos() * (ra - z).cos() + theta.cos() * dec.sin();
    (a.atan2(b) - zeta, c.clamp(-1.0, 1.0).asin())
}

/// J2000 RA/Dec in degrees to mean-of-date at Julian Day `jd`; RA in `[0, 360)`.
pub fn precess_j2000_to_date(ra_degrees: f64, dec_degrees: f64, jd: f64) -> (f64, f64) {
    let (ra, dec) = j2000_to_date(ra_degrees.to_radians(), dec_degrees.to_radians(), jd);
    (ra.to_degrees().rem_euclid(360.0), dec.to_degrees())
}

/// Mean-of-date RA/Dec in degrees at Julian Day `jd` to J2000; RA in `[0, 360)`.
pub fn precess_date_to_j2000(ra_degrees: f64, dec_degrees: f64, jd: f64) -> (f64, f64) {
    let (ra, dec) = date_to_j2000(ra_degrees.to_radians(), dec_degrees.to_radians(), jd);
    (ra.to_degrees().rem_euclid(360.0), dec.to_degrees())
}

/// [`precess_j2000_to_date`] with RA in hours, as a mount takes it; RA in `[0, 24)`.
pub fn precess_j2000_to_date_hours(ra_hours: f64, dec_degrees: f64, jd: f64) -> (f64, f64) {
    let (ra, dec) = j2000_to_date(
        ra_hours * 15.0_f64.to_radians(),
        dec_degrees.to_radians(),
        jd,
    );
    ((ra.to_degrees() / 15.0).rem_euclid(24.0), dec.to_degrees())
}

/// [`precess_date_to_j2000`] with RA in hours, as a mount reports it; RA in `[0, 24)`.
pub fn precess_date_to_j2000_hours(ra_hours: f64, dec_degrees: f64, jd: f64) -> (f64, f64) {
    let (ra, dec) = date_to_j2000(
        ra_hours * 15.0_f64.to_radians(),
        dec_degrees.to_radians(),
        jd,
    );
    ((ra.to_degrees() / 15.0).rem_euclid(24.0), dec.to_degrees())
}

/// A J2000 target (RA hours, Dec degrees) of date at `when`.
///
/// Hour angle is LST − RA, and LST is a time of date, so the RA it is taken
/// against must be of date too: in 2026 the two frames are about 1.3 min of RA
/// apart, and a meridian flip fired inside that window slews the mount
/// without changing pier side. Every hour angle or altitude taken from a
/// target's J2000 coordinates goes through here first.
pub fn target_of_date(ra_hours: f64, dec_degrees: f64, when: DateTime<Utc>) -> (f64, f64) {
    let (ra_degrees, dec) =
        precess_j2000_to_date(ra_hours * 15.0, dec_degrees, crate::julian_day(&when));
    (ra_degrees / 15.0, dec)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Meeus example 21.b: θ Persei. After proper motion to the target
    /// epoch the J2000 place is α = 2h44m12.975s, δ = +49°13′39.90″;
    /// precessing to JD 2462088.69 (2028 Nov 13.19 TD) must give
    /// α = 2h46m11.331s, δ = +49°20′54.54″.
    #[test]
    fn meeus_example_21b() {
        let ra0 = 2.0 + 44.0 / 60.0 + 12.975 / 3600.0;
        let dec0 = 49.0 + 13.0 / 60.0 + 39.90 / 3600.0;
        let ra_expected = 2.0 + 46.0 / 60.0 + 11.331 / 3600.0;
        let dec_expected = 49.0 + 20.0 / 60.0 + 54.54 / 3600.0;

        let (ra, dec) = precess_j2000_to_date_hours(ra0, dec0, 2462088.69);
        // 0.1 s of RA is about 1.5"; 0.5" in Dec.
        assert!((ra - ra_expected).abs() * 3600.0 < 0.1, "RA {ra}");
        assert!((dec - dec_expected).abs() * 3600.0 < 0.5, "Dec {dec}");

        let (ra, dec) = precess_j2000_to_date(ra0 * 15.0, dec0, 2462088.69);
        assert!((ra / 15.0 - ra_expected).abs() * 3600.0 < 0.1, "RA {ra}");
        assert!((dec - dec_expected).abs() * 3600.0 < 0.5, "Dec {dec}");
    }

    #[test]
    fn identity_at_j2000() {
        let (ra, dec) = precess_j2000_to_date_hours(5.5, -20.25, 2451545.0);
        assert!((ra - 5.5).abs() < 1e-9);
        assert!((dec + 20.25).abs() < 1e-9);
        let (ra, dec) = precess_date_to_j2000(82.5, -20.25, 2451545.0);
        assert!((ra - 82.5).abs() < 1e-9);
        assert!((dec + 20.25).abs() < 1e-9);
    }

    /// The reverse precession undoes the forward one to far under an
    /// arcsecond, across the sky and next to both poles.
    #[test]
    fn reverse_precession_round_trips() {
        let jd = 2461309.5; // 2026-09-26
        for &(ra, dec) in &[
            (0.0, 0.0),
            (5.5, -20.25),
            (22.7892, 58.1324),
            (23.999, 0.0),
            (12.0, 89.9),
            (18.0, -89.5),
        ] {
            let (ra_now, dec_now) = precess_j2000_to_date_hours(ra, dec, jd);
            let (ra_back, dec_back) = precess_date_to_j2000_hours(ra_now, dec_now, jd);
            let dra = crate::wrap_hours(ra_back - ra);
            let err_arcsec = (dra * 15.0 * dec.to_radians().cos()).hypot(dec_back - dec) * 3600.0;
            assert!(
                err_arcsec < 0.01,
                "({ra}, {dec}) came back {err_arcsec}\" off"
            );

            let (ra_now, dec_now) = precess_j2000_to_date(ra * 15.0, dec, jd);
            let (ra_back, dec_back) = precess_date_to_j2000(ra_now, dec_now, jd);
            let sep = crate::angular_separation(ra * 15.0, dec, ra_back, dec_back) * 3600.0;
            assert!(sep < 0.01, "({ra}, {dec}) came back {sep}\" off");
        }
    }

    /// The owner's OnStep measurement on 2026-09-14: NGC7380 at J2000
    /// 22.7892h/58.1324deg was commanded as 22.8070h/58.2738deg of date.
    #[test]
    fn onstep_ngc7380_reference() {
        let jd = 2461298.5; // 2026-09-15
        let (ra, dec) = precess_j2000_to_date_hours(22.7892, 58.1324, jd);
        assert!((ra - 22.8070).abs() < 0.0005, "ra={ra}");
        assert!((dec - 58.2738).abs() < 0.001, "dec={dec}");
    }

    #[test]
    fn ra_wraps_at_24h() {
        let (ra, _) = precess_j2000_to_date_hours(23.999, 0.0, 2461041.5);
        assert!((0.0..24.0).contains(&ra), "ra={ra}");
        let (ra, _) = precess_j2000_to_date(359.99, 0.0, 2461041.5);
        assert!((0.0..360.0).contains(&ra), "ra={ra}");
    }
}
