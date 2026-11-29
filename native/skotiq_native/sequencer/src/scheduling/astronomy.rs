//! Astronomy primitives mirrored from `astronomy_calculations.dart`.
//!
//! Only the calls the scheduler needs are ported: `objectAltAz`, `airmass`,
//! `calculateObjectVisibility`, with the Dart conventions (RA in degrees).
//! The Julian Day, sidereal time and angular separation under them are
//! `skotiq_astro_math`.
//!
//! [`airmass`] is the one deliberate exception: it delegates to
//! `skotiq_imaging::calculate_airmass` rather than carrying its own copy,
//! so the atmosphere the scheduler ranks targets under and the atmosphere
//! written into the `AIRMASS` card of the resulting frames are the same one.
//! See its doc comment for why the Dart parity survives that.

use crate::meridian::{julian_day, local_sidereal_time, wrap_hours};
use chrono::{DateTime, Datelike, Utc};

const DEG2RAD: f64 = std::f64::consts::PI / 180.0;
const RAD2DEG: f64 = 180.0 / std::f64::consts::PI;
const EPSILON: f64 = 1e-12;

/// `objectAltAz` — RA in DEGREES (consistent with Dart). Returns
/// `(altitude_deg, azimuth_deg)`.
pub fn object_alt_az(
    ra_deg: f64,
    dec_deg: f64,
    dt: &DateTime<Utc>,
    latitude_deg: f64,
    longitude_deg: f64,
) -> (f64, f64) {
    crate::meridian::calculate_alt_az(ra_deg / 15.0, dec_deg, latitude_deg, longitude_deg, *dt)
}

/// Airmass at a true altitude, for target scoring.
///
/// The formula is not here: it is `skotiq_imaging::calculate_airmass`, the
/// same function that fills the `AIRMASS` card of every frame this scheduler's
/// decisions produce. A scheduler ranking targets under a different atmosphere
/// than the one recorded in the files can rank a target above a rival that its
/// own headers then describe as the worse observation, and there is no way to
/// tell from either surface which number was meant.
///
/// What stays here is the scheduler's own convention, which is a policy and
/// not a formula: `f64::INFINITY` for `altitude_deg <= 0`, which
/// [`super::scoring::score_airmass`] maps to a zero score. Note `<= 0`, not
/// `< 0` — a target exactly on the horizon is unobservable and must not be
/// scheduled, even though its airmass is finite (~31.7) and the FITS writer
/// records it for a frame somehow taken there.
pub fn airmass(altitude_deg: f64) -> f64 {
    if altitude_deg <= 0.0 {
        return f64::INFINITY;
    }
    skotiq_imaging::calculate_airmass(altitude_deg).unwrap_or(f64::INFINITY)
}

/// Rise/transit/set times + transit altitude for a target.
///
/// Mirrors `AstronomyCalculations.calculateObjectVisibility`. Returns
/// `None` for fields that don't apply (circumpolar → no rise/set; never-rises
/// → no transit either).
#[derive(Debug, Clone)]
pub struct ObjectVisibility {
    pub rise_time: Option<DateTime<Utc>>,
    pub transit_time: Option<DateTime<Utc>>,
    pub set_time: Option<DateTime<Utc>>,
    pub transit_altitude: f64,
    pub is_circumpolar: bool,
    pub never_rises: bool,
}

pub fn calculate_object_visibility(
    ra_deg: f64,
    dec_deg: f64,
    date: &DateTime<Utc>,
    latitude_deg: f64,
    longitude_deg: f64,
    min_altitude: f64,
) -> ObjectVisibility {
    let local_noon = chrono::NaiveDate::from_ymd_opt(date.year(), date.month(), date.day())
        .and_then(|d| d.and_hms_opt(12, 0, 0))
        .map(|naive| DateTime::<Utc>::from_naive_utc_and_offset(naive, Utc))
        .unwrap_or(*date);

    let cos_dec = (dec_deg * DEG2RAD).cos();
    let sin_dec = (dec_deg * DEG2RAD).sin();
    let cos_lat = (latitude_deg * DEG2RAD).cos();
    let sin_lat = (latitude_deg * DEG2RAD).sin();
    let denominator = cos_dec * cos_lat;

    let transit_altitude = (90.0 - (latitude_deg - dec_deg).abs()).clamp(-90.0, 90.0);

    if denominator.abs() < EPSILON {
        let above_min = transit_altitude >= min_altitude;
        return ObjectVisibility {
            rise_time: None,
            transit_time: None,
            set_time: None,
            transit_altitude,
            is_circumpolar: above_min,
            never_rises: !above_min,
        };
    }

    let cos_h0 = ((min_altitude * DEG2RAD).sin() - sin_dec * sin_lat) / denominator;

    let mut is_circumpolar = false;
    let mut never_rises = false;
    if cos_h0 < -1.0 {
        is_circumpolar = true;
    } else if cos_h0 > 1.0 {
        never_rises = true;
    }

    let lst0 = local_sidereal_time(julian_day(&local_noon), longitude_deg);
    let hours_till_transit = wrap_hours((ra_deg / 15.0) - lst0);

    let transit_time =
        local_noon + chrono::Duration::seconds((hours_till_transit * 3600.0).round() as i64);

    let (rise_time, set_time) = if !is_circumpolar && !never_rises {
        let h0 = cos_h0.acos() * RAD2DEG / 15.0; // in hours
        let half = chrono::Duration::seconds((h0 * 3600.0).round() as i64);
        (Some(transit_time - half), Some(transit_time + half))
    } else {
        (None, None)
    };

    ObjectVisibility {
        rise_time,
        transit_time: Some(transit_time),
        set_time,
        transit_altitude,
        is_circumpolar,
        never_rises,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn airmass_zenith_is_one() {
        // Within 0.5% at zenith (formula is empirical, not a pure secant).
        let am = airmass(90.0);
        assert!((am - 1.0).abs() < 0.005, "got {am}");
    }

    #[test]
    fn airmass_below_horizon_is_infinity() {
        assert!(airmass(-1.0).is_infinite());
        assert!(airmass(0.0).is_infinite());
    }

    /// The scheduler and the FITS writer must be describing one atmosphere. A
    /// private Pickering copy here agrees with the writer's `calculate_airmass`
    /// above 10° and diverges below it — by 7 airmass at the horizon, where the
    /// writer switches to Young 1994 — so the scheduler ranks a target on one
    /// airmass while every frame it produces records another.
    ///
    /// Equality is asserted exactly, not to a tolerance: the point is that there
    /// is one function, not two that currently happen to be close.
    #[test]
    fn airmass_is_the_same_function_the_fits_writer_uses() {
        let mut h = 0.25_f64;
        while h <= 90.0 {
            let written = skotiq_imaging::calculate_airmass(h)
                .expect("above the horizon, so the writer computes a card");
            let scheduled = airmass(h);
            assert_eq!(
                scheduled, written,
                "at {h}° the scheduler scores airmass {scheduled} while the frame it \
                 produces would record {written}"
            );
            h += 0.25;
        }
    }
}
