//! Atmospheric refraction: a star appears higher than it is.

/// Standard atmosphere, the one NINA and astropy use by default: 1013.25 hPa,
/// 15 °C.
const PRESSURE_HPA: f64 = 1013.25;
const TEMPERATURE_C: f64 = 15.0;

/// Refraction in degrees at true altitude `altitude_degrees` in the standard
/// atmosphere (Saemundsson, Meeus eq. 16.4, scaled for pressure and
/// temperature). Zero below -1°, where the formula no longer holds and no
/// frame can be solved anyway.
pub fn refraction_degrees(altitude_degrees: f64) -> f64 {
    if altitude_degrees < -1.0 {
        return 0.0;
    }
    let h = altitude_degrees;
    let arcmin = 1.02 / (h + 10.3 / (h + 5.11)).to_radians().tan();
    arcmin / 60.0 * (PRESSURE_HPA / 1010.0) * (283.0 / (273.0 + TEMPERATURE_C))
}

/// A direction of date (RA/Dec degrees) as the telescope sees it through the
/// atmosphere, lifted by [`refraction_degrees`], at a site of
/// `latitude_degrees` with local sidereal time `lst_degrees`. A plate solve
/// says where the stars are; the telescope points where they appear.
pub fn apparent_place(
    ra_degrees: f64,
    dec_degrees: f64,
    lst_degrees: f64,
    latitude_degrees: f64,
) -> (f64, f64) {
    let ha_hours = (lst_degrees - ra_degrees) / 15.0;
    let (alt, az) = crate::alt_az_from_hour_angle(ha_hours, dec_degrees, latitude_degrees);
    let alt = alt + refraction_degrees(alt);
    let (ha_hours, dec) = crate::hour_angle_from_alt_az(alt, az, latitude_degrees);
    ((lst_degrees - ha_hours * 15.0).rem_euclid(360.0), dec)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Meeus 16.4 gives about 29' at the horizon, 1' at 45° and nothing at
    /// the zenith; the pressure and temperature scaling is under 2%.
    #[test]
    fn refraction_follows_the_published_curve() {
        let at = |h: f64| refraction_degrees(h) * 60.0;
        assert!((at(0.0) - 29.0).abs() < 1.0, "horizon {}'", at(0.0));
        assert!((at(45.0) - 0.98).abs() < 0.05, "45 deg {}'", at(45.0));
        assert!(at(90.0).abs() < 0.01, "zenith {}'", at(90.0));
        assert_eq!(refraction_degrees(-2.0), 0.0);
    }

    /// A star at 30° on the meridian appears straight up by the refraction
    /// there: higher Dec for a northern site looking south, same RA.
    #[test]
    fn apparent_place_lifts_along_the_vertical() {
        let (ra, dec) = apparent_place(100.0, 0.0, 100.0, 60.0);
        assert!((ra - 100.0).abs() < 1e-9, "ra {ra}");
        assert!((dec - refraction_degrees(30.0)).abs() < 1e-9, "dec {dec}");
    }
}
