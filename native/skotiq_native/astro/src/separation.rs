//! Angular separation on the sky.

/// Great-circle angle between two sky positions, degrees: RA (or azimuth) and
/// Dec (or altitude) in degrees. The haversine form keeps small angles exact,
/// which a centering offset of arcseconds needs.
pub fn angular_separation(ra1_deg: f64, dec1_deg: f64, ra2_deg: f64, dec2_deg: f64) -> f64 {
    let (ra1, dec1) = (ra1_deg.to_radians(), dec1_deg.to_radians());
    let (ra2, dec2) = (ra2_deg.to_radians(), dec2_deg.to_radians());
    let h = ((dec2 - dec1) / 2.0).sin().powi(2)
        + dec1.cos() * dec2.cos() * ((ra2 - ra1) / 2.0).sin().powi(2);
    2.0 * h.sqrt().min(1.0).asin().to_degrees()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn self_is_zero_and_pole_to_equator_is_ninety() {
        assert!(angular_separation(15.0, 30.0, 15.0, 30.0) < 1e-6);
        let sep = angular_separation(0.0, 90.0, 0.0, 0.0);
        assert!((sep - 90.0).abs() < 1e-6, "got {sep}");
        let sep = angular_separation(10.0, 0.0, 190.0, 0.0);
        assert!((sep - 180.0).abs() < 1e-9, "antipode {sep}");
    }

    /// Two arcseconds of RA at Dec 60° are one arcsecond on the sky; the
    /// separation must resolve that, and go the short way across 0h.
    #[test]
    fn small_angles_and_the_ra_wrap() {
        let one_arcsec = 1.0 / 3600.0;
        let sep = angular_separation(359.9999, 60.0, 359.9999 + 2.0 * one_arcsec, 60.0) * 3600.0;
        assert!((sep - 1.0).abs() < 1e-6, "{sep}\"");
        let sep = angular_separation(359.9999, 0.0, 0.0001, 0.0) * 3600.0;
        assert!((sep - 0.72).abs() < 1e-6, "{sep}\"");
    }
}
