//! Drift-pair math for all-sky polar alignment.
//!
//! Solves for the mount's polar-axis misalignment `(Δaz, Δalt)` from
//! the apparent drift of a tracked star between two solved frames.
//! See [`compute_polar_misalignment_from_drift`] for the derivation.

use chrono::{DateTime, Utc};
use skotiq_astro_math::{
    apparent_place, cross, dot, julian_day, local_sidereal_time, precess_j2000_to_date, ra_dec_of,
    unit_vector, SIDEREAL_DEGREES_PER_SECOND,
};

/// The sky's rotation about the pole of date, radians per second.
const SIDEREAL_RATE_RAD_PER_SEC: f64 = SIDEREAL_DEGREES_PER_SECOND * std::f64::consts::PI / 180.0;

/// Solved frame snapshot used by the drift calculation: the plate solve's
/// J2000 field center and when the frame was taken.
#[derive(Debug, Clone, Copy)]
pub struct SolvedFrame {
    pub ra_deg: f64,
    pub dec_deg: f64,
    pub when: DateTime<Utc>,
}

/// Polar misalignment vector decomposed into azimuth and altitude
/// components, expressed in arcseconds, in the convention three-point
/// alignment reports ([`crate::calculate_alignment_error_arcmin`]).
///
/// Sign conventions:
///   * `azimuth_error_arcsec` > 0: the mechanical polar axis sits
///     east of the true pole. The user should adjust the azimuth bolt
///     to move it westward.
///   * `altitude_error_arcsec` > 0: the mechanical polar axis sits
///     above the true pole (too high). The user should lower the
///     altitude bolt.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PolarMisalignment {
    pub azimuth_error_arcsec: f64,
    pub altitude_error_arcsec: f64,
}

/// Compute the polar-axis misalignment from a drift pair.
///
/// # Inputs
///
/// * `baseline` — solved coordinates and time of the anchor frame.
/// * `current` — solved coordinates and time of the most recent frame.
/// * `observer_lat_deg`, `observer_lon_deg` — geographic location.
/// * `is_north` — northern hemisphere flag (selects pole direction).
///
/// # Math
///
/// In the equatorial frame of date the ground turns about the pole `z` at the
/// sidereal rate `Ω`, carrying the mount's axis `p` with it, and the tracking
/// mount turns the telescope back about `p` at the same rate (`s` = +1 north,
/// -1 south, the pole being `s·z`). The telescope direction `v` then moves as
///
/// ```text
/// dv/dt = -s Ω δ × v,   δ = p - s·z
/// ```
///
/// so `v × dv/dt = -s Ω (δ - v (v·δ))`: the drift over the pair gives the
/// part of `δ` perpendicular to `v` (the part along `v` moves nothing). The
/// axis `s·z + δ` is then reported against the pole like a three-point fit.
///
/// `v` is where the telescope points: each solve is precessed to date and
/// lifted by refraction, since a solve says where the stars are and the
/// telescope points where they appear.
pub fn compute_polar_misalignment_from_drift(
    baseline: &SolvedFrame,
    current: &SolvedFrame,
    observer_lat_deg: f64,
    observer_lon_deg: f64,
    is_north: bool,
) -> PolarMisalignment {
    let dt_secs = (current.when - baseline.when).num_milliseconds() as f64 / 1000.0;
    if dt_secs <= 0.0 {
        // Same frame or clock skew — no information yet.
        return PolarMisalignment {
            azimuth_error_arcsec: 0.0,
            altitude_error_arcsec: 0.0,
        };
    }

    let v_baseline = telescope_pointing(baseline, observer_lat_deg, observer_lon_deg);
    let v_current = telescope_pointing(current, observer_lat_deg, observer_lon_deg);
    let rate = [0, 1, 2].map(|k| (v_current[k] - v_baseline[k]) / dt_secs);

    let s = if is_north { 1.0 } else { -1.0 };
    let delta = cross(v_baseline, rate).map(|w| -s * w / SIDEREAL_RATE_RAD_PER_SEC);
    let axis = [delta[0], delta[1], s + delta[2]];
    let norm = dot(axis, axis).sqrt();
    let (axis_ra, axis_dec) = ra_dec_of(axis.map(|c| c / norm));

    // The drift measures the axis at the middle of the pair.
    let middle = baseline.when + (current.when - baseline.when) / 2;
    let (az_arcmin, alt_arcmin, _) = crate::calculate_alignment_error_arcmin(
        axis_ra,
        axis_dec,
        is_north,
        observer_lat_deg,
        observer_lon_deg,
        middle,
    );
    PolarMisalignment {
        azimuth_error_arcsec: az_arcmin * 60.0,
        altitude_error_arcsec: alt_arcmin * 60.0,
    }
}

/// Where the telescope pointed for a solved frame, as a unit vector of date.
fn telescope_pointing(frame: &SolvedFrame, lat_deg: f64, lon_deg: f64) -> [f64; 3] {
    let jd = julian_day(&frame.when);
    let (ra, dec) = precess_j2000_to_date(frame.ra_deg, frame.dec_deg, jd);
    let (ra, dec) = apparent_place(ra, dec, local_sidereal_time(jd, lon_deg) * 15.0, lat_deg);
    unit_vector(ra, dec)
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{Duration as ChronoDuration, TimeZone};

    fn epoch() -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 1, 1, 0, 0, 0).unwrap()
    }

    fn lst_deg(when: DateTime<Utc>, lon: f64) -> f64 {
        local_sidereal_time(julian_day(&when), lon) * 15.0
    }

    /// Rodrigues' rotation of `v` about unit `axis` by `theta` (right hand).
    fn rotate(v: [f64; 3], axis: [f64; 3], theta: f64) -> [f64; 3] {
        let (sin_t, cos_t) = theta.sin_cos();
        let k = dot(axis, v);
        let c = cross(axis, v);
        [0, 1, 2].map(|i| v[i] * cos_t + c[i] * sin_t + axis[i] * k * (1.0 - cos_t))
    }

    /// A mount whose axis sits `pole_az_arcsec`/`pole_alt_arcsec` from the
    /// pole (three-point convention: raw azimuth difference, altitude
    /// difference), tracking for `dt_secs` from a telescope pointing (of date,
    /// apparent) at `ra_deg`/`dec_deg`: the pointing at the end, worked out
    /// from the rotations themselves. The ground turns about the pole of date;
    /// the mount turns the telescope back about its own axis.
    #[allow(clippy::too_many_arguments)]
    fn track(
        ra_deg: f64,
        dec_deg: f64,
        lat: f64,
        lon: f64,
        is_north: bool,
        when: DateTime<Utc>,
        dt_secs: f64,
        pole_az_arcsec: f64,
        pole_alt_arcsec: f64,
    ) -> (SolvedFrame, SolvedFrame) {
        let s = if is_north { 1.0 } else { -1.0 };
        let (axis_ra_h, axis_dec) = skotiq_astro_math::alt_az_to_ra_dec(
            s * lat + pole_alt_arcsec / 3600.0,
            if is_north { 0.0 } else { 180.0 } + pole_az_arcsec / 3600.0,
            lat,
            lon,
            when,
        );
        let axis = unit_vector(axis_ra_h * 15.0, axis_dec);
        let theta = SIDEREAL_RATE_RAD_PER_SEC * dt_secs;
        let v0 = unit_vector(ra_deg, dec_deg);
        let v1 = rotate(rotate(v0, axis, -s * theta), [0.0, 0.0, 1.0], theta);
        let (ra1, dec1) = ra_dec_of(v1);
        let start = SolvedFrame {
            ra_deg,
            dec_deg,
            when,
        };
        let end = SolvedFrame {
            ra_deg: ra1,
            dec_deg: dec1,
            when: when + ChronoDuration::milliseconds((dt_secs * 1000.0) as i64),
        };
        (start, end)
    }

    /// What a plate solver reports for a telescope pointing at `pointing`
    /// (apparent, of date): the true J2000 place of the star there, which
    /// sits lower by the refraction and in the J2000 frame.
    fn solved(pointing: &SolvedFrame, lat: f64, lon: f64) -> SolvedFrame {
        let jd = julian_day(&pointing.when);
        let lst = local_sidereal_time(jd, lon) * 15.0;
        let (mut ra, mut dec) = (pointing.ra_deg, pointing.dec_deg);
        for _ in 0..8 {
            let (ra_seen, dec_seen) = apparent_place(ra, dec, lst, lat);
            ra += skotiq_astro_math::wrap_hours((pointing.ra_deg - ra_seen) / 15.0) * 15.0;
            dec += pointing.dec_deg - dec_seen;
        }
        let (ra_seen, dec_seen) = apparent_place(ra, dec, lst, lat);
        assert!(
            skotiq_astro_math::angular_separation(
                ra_seen,
                dec_seen,
                pointing.ra_deg,
                pointing.dec_deg
            ) < 1e-9,
            "no true place found under {pointing:?}"
        );
        let (ra_deg, dec_deg) = skotiq_astro_math::precess_date_to_j2000(ra, dec, jd);
        SolvedFrame {
            ra_deg,
            dec_deg,
            when: pointing.when,
        }
    }

    /// The drift pair a rig would hand the wizard for that mount, and what it
    /// reads.
    #[allow(clippy::too_many_arguments)]
    fn reading(
        ra_deg: f64,
        dec_deg: f64,
        lat: f64,
        lon: f64,
        is_north: bool,
        dt_secs: f64,
        pole_az_arcsec: f64,
        pole_alt_arcsec: f64,
    ) -> PolarMisalignment {
        let (start, end) = track(
            ra_deg,
            dec_deg,
            lat,
            lon,
            is_north,
            epoch(),
            dt_secs,
            pole_az_arcsec,
            pole_alt_arcsec,
        );
        compute_polar_misalignment_from_drift(
            &solved(&start, lat, lon),
            &solved(&end, lat, lon),
            lat,
            lon,
            is_north,
        )
    }

    fn assert_reads(mis: PolarMisalignment, az: f64, alt: f64, tolerance: f64) {
        assert!(
            (mis.azimuth_error_arcsec - az).abs() < tolerance
                && (mis.altitude_error_arcsec - alt).abs() < tolerance,
            "pole off by ({az}, {alt})\" read as ({:.1}, {:.1})\"",
            mis.azimuth_error_arcsec,
            mis.altitude_error_arcsec
        );
    }

    /// A star 25° up in the east, tracked for a minute: its solves move by the
    /// change of refraction as it rises, and they are J2000 while the pole the
    /// mount turns about is of date. Neither is polar error.
    #[test]
    fn real_solves_of_an_aligned_mount_read_no_error() {
        let (lat, lon) = (45.0, -122.0);
        let ra = (lst_deg(epoch(), lon) + 60.0).rem_euclid(360.0);
        let (alt, _) = skotiq_astro_math::calculate_alt_az(ra / 15.0, 10.0, lat, lon, epoch());
        assert!((20.0..30.0).contains(&alt), "test star at {alt} deg");
        assert_reads(
            reading(ra, 10.0, lat, lon, true, 60.0, 0.0, 0.0),
            0.0,
            0.0,
            2.0,
        );
    }

    /// The drift-alignment rule, built by hand rather than from the rotations:
    /// with the axis east of the pole a star on the meridian near the equator
    /// moves north against the telescope's field center (its image drifts
    /// south), and with the axis high a star six hours east moves south. One
    /// arcsecond in a minute is a tilt of 1"/(Ω·60 s) = 228.5", which is
    /// 323" of azimuth at latitude 45°.
    #[test]
    fn the_drift_rule_sets_the_signs() {
        let (lat, lon) = (45.0, -122.0);
        let later = epoch() + ChronoDuration::seconds(60);
        let frame = |ra: f64, dec: f64, when| SolvedFrame {
            ra_deg: ra,
            dec_deg: dec,
            when,
        };
        let pair = |ra: f64, dec: f64, moved: f64| {
            compute_polar_misalignment_from_drift(
                &solved(&frame(ra, dec, epoch()), lat, lon),
                &solved(&frame(ra, dec + moved / 3600.0, later), lat, lon),
                lat,
                lon,
                true,
            )
        };
        let meridian = lst_deg(epoch(), lon);
        assert_reads(pair(meridian, 5.0, 1.0), 323.2, 0.0, 3.0);
        let east = (meridian + 90.0).rem_euclid(360.0);
        assert_reads(pair(east, 45.0, -1.0), 0.0, 228.5, 3.0);
    }

    /// An azimuth error tilts the axis east-west, perpendicular to a star on
    /// the meridian, which then sees all of it.
    #[test]
    fn azimuth_error_is_recovered_from_a_star_on_the_meridian() {
        let (lat, lon) = (45.0, -122.0);
        let ra = lst_deg(epoch(), lon);
        assert_reads(
            reading(ra, lat - 1.0, lat, lon, true, 60.0, 3600.0, 0.0),
            3600.0,
            0.0,
            6.0,
        );
        assert_reads(
            reading(ra, 20.0, lat, lon, true, 60.0, -600.0, 0.0),
            -600.0,
            0.0,
            5.0,
        );
    }

    /// An altitude error tilts the axis along the meridian, perpendicular to a
    /// star six hours east. A whole degree also moves the axis 22" along that
    /// star, which one drift cannot see.
    #[test]
    fn altitude_error_is_recovered_from_a_star_six_hours_east() {
        let (lat, lon) = (45.0, -122.0);
        let ra = (lst_deg(epoch(), lon) + 90.0).rem_euclid(360.0);
        assert_reads(
            reading(ra, 45.0, lat, lon, true, 60.0, 0.0, 3600.0),
            0.0,
            3600.0,
            20.0,
        );
        assert_reads(
            reading(ra, 45.0, lat, lon, true, 60.0, 0.0, -600.0),
            0.0,
            -600.0,
            5.0,
        );
    }

    /// Near the pole every tilt is perpendicular to the star, so both
    /// components come back, in either hemisphere.
    #[test]
    fn combined_misalignment_recovered_near_the_pole() {
        let ra = 123.0;
        assert_reads(
            reading(ra, 88.0, 45.0, -122.0, true, 60.0, 1800.0, -2400.0),
            1800.0,
            -2400.0,
            6.0,
        );
        assert_reads(
            reading(ra, -88.0, -33.0, 151.0, false, 60.0, 1500.0, 900.0),
            1500.0,
            900.0,
            6.0,
        );
    }

    /// Away from the meridian only the part of the tilt perpendicular to the
    /// star is seen: the reading is smaller than the truth but not nothing.
    #[test]
    fn off_meridian_target_has_bounded_recovery_error() {
        let mis = reading(200.0, 20.0, 45.0, -122.0, true, 60.0, 3600.0, 0.0);
        let total = mis.azimuth_error_arcsec.hypot(mis.altitude_error_arcsec);
        assert!(
            total <= 3600.0 * 1.01,
            "reads more than the truth: {total:.1}\""
        );
        assert!(
            total >= 1080.0,
            "reads under 30% of the truth: {total:.1}\""
        );
    }

    #[test]
    fn zero_elapsed_time_returns_zero_error_without_panic() {
        let frame = SolvedFrame {
            ra_deg: 100.0,
            dec_deg: 30.0,
            when: epoch(),
        };
        let mis = compute_polar_misalignment_from_drift(&frame, &frame, 45.0, -122.0, true);
        assert_eq!(mis.azimuth_error_arcsec, 0.0);
        assert_eq!(mis.altitude_error_arcsec, 0.0);
    }
}
