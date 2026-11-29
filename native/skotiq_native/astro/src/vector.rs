//! Sky directions as unit vectors: x toward RA 0h on the equator, y toward
//! RA 6h, z toward the north pole.

/// The unit vector of RA/Dec in degrees.
pub fn unit_vector(ra_degrees: f64, dec_degrees: f64) -> [f64; 3] {
    let (ra, dec) = (ra_degrees.to_radians(), dec_degrees.to_radians());
    [dec.cos() * ra.cos(), dec.cos() * ra.sin(), dec.sin()]
}

/// RA/Dec in degrees of a unit vector, RA in `[0, 360)`.
pub fn ra_dec_of(v: [f64; 3]) -> (f64, f64) {
    let dec = v[2].clamp(-1.0, 1.0).asin();
    let mut ra = v[1].atan2(v[0]);
    if ra < 0.0 {
        ra += 2.0 * std::f64::consts::PI;
    }
    (ra.to_degrees(), dec.to_degrees())
}

pub fn dot(a: [f64; 3], b: [f64; 3]) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

pub fn cross(a: [f64; 3], b: [f64; 3]) -> [f64; 3] {
    [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unit_vector_recovers_known_directions() {
        let x = unit_vector(0.0, 0.0);
        assert!((x[0] - 1.0).abs() < 1e-12 && x[1].abs() < 1e-12 && x[2].abs() < 1e-12);
        let y = unit_vector(90.0, 0.0);
        assert!(y[0].abs() < 1e-12 && (y[1] - 1.0).abs() < 1e-12);
        let z = unit_vector(123.0, 90.0);
        assert!((z[2] - 1.0).abs() < 1e-12);
        assert_eq!(cross(x, y).map(|c| c.round()), [0.0, 0.0, 1.0]);
        assert!(dot(x, y).abs() < 1e-12);
    }

    #[test]
    fn ra_dec_round_trips_through_the_vector() {
        for (ra, dec) in [(0.0, 0.0), (45.0, 30.0), (200.0, -60.0), (359.5, 89.0)] {
            let (r, d) = ra_dec_of(unit_vector(ra, dec));
            assert!(
                (r - ra).abs() < 1e-9 && (d - dec).abs() < 1e-9,
                "{ra},{dec} -> {r},{d}"
            );
        }
    }
}
