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
}
