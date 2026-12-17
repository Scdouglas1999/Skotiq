use super::*;

/// A sky to draw on: a gradient, read noise and the drawn sources, in ADU.
struct Sky {
    width: usize,
    height: usize,
    light: Vec<f64>,
    seed: u64,
}

impl Sky {
    fn new(width: usize, height: usize) -> Self {
        let light = (0..width * height)
            .map(|i| {
                let (x, y) = ((i % width) as f64, (i / width) as f64);
                // Vignetting-like: brighter in the middle, a tilt across.
                let rx = x / width as f64 - 0.5;
                let ry = y / height as f64 - 0.5;
                1000.0 + 300.0 * (1.0 - (rx * rx + ry * ry)) + 0.05 * x
            })
            .collect();
        Self {
            width,
            height,
            light,
            seed: 0x5EED,
        }
    }

    fn random(&mut self) -> f64 {
        self.seed = self
            .seed
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        (self.seed >> 11) as f64 / (1u64 << 53) as f64
    }

    /// A defocused star: an annulus of outer diameter `diameter` with a
    /// central obstruction of `obstruction` (diameter ratio), at `level` ADU
    /// over the sky, drawn 4×4 subsampled so its edge falls between pixels.
    /// `knots` breaks it into that many arcs, as seeing and spider vanes do.
    fn donut(&mut self, cx: f64, cy: f64, diameter: f64, obstruction: f64, level: f64, knots: u32) {
        let outer = diameter / 2.0;
        let inner = outer * obstruction;
        let reach = outer.ceil() as i64 + 1;
        for y in (cy as i64 - reach)..=(cy as i64 + reach) {
            for x in (cx as i64 - reach)..=(cx as i64 + reach) {
                if x < 0 || y < 0 || x >= self.width as i64 || y >= self.height as i64 {
                    continue;
                }
                let mut covered = 0.0;
                for sy in 0..4 {
                    for sx in 0..4 {
                        let dx = x as f64 + (sx as f64 + 0.5) / 4.0 - 0.5 - cx;
                        let dy = y as f64 + (sy as f64 + 0.5) / 4.0 - 0.5 - cy;
                        let r = (dx * dx + dy * dy).sqrt();
                        if r <= outer && r >= inner {
                            let weight = if knots == 0 {
                                1.0
                            } else {
                                let theta = dy.atan2(dx);
                                (0.5 + 0.5 * (f64::from(knots) * theta).cos()).powi(4) * 2.9
                            };
                            covered += weight / 16.0;
                        }
                    }
                }
                self.light[y as usize * self.width + x as usize] += level * covered;
            }
        }
    }

    /// A dust shadow: a small ring darker than the sky.
    fn dust(&mut self, cx: f64, cy: f64, diameter: f64, depth: f64) {
        self.donut(cx, cy, diameter, 0.6, -depth, 0);
    }

    /// A focused star: a Gaussian of `sigma` pixels and `peak` ADU.
    fn star(&mut self, cx: f64, cy: f64, sigma: f64, peak: f64) {
        let reach = (4.0 * sigma).ceil() as i64;
        for y in (cy as i64 - reach)..=(cy as i64 + reach) {
            for x in (cx as i64 - reach)..=(cx as i64 + reach) {
                if x < 0 || y < 0 || x >= self.width as i64 || y >= self.height as i64 {
                    continue;
                }
                let dx = x as f64 - cx;
                let dy = y as f64 - cy;
                self.light[y as usize * self.width + x as usize] +=
                    peak * (-(dx * dx + dy * dy) / (2.0 * sigma * sigma)).exp();
            }
        }
    }

    /// The frame, with Gaussian read noise of `noise` ADU.
    fn frame(mut self, noise: f64) -> Vec<u16> {
        let light = std::mem::take(&mut self.light);
        light
            .into_iter()
            .map(|value| {
                // Box-Muller.
                let u1 = self.random().max(1e-12);
                let u2 = self.random();
                let gauss = (-2.0 * u1.ln()).sqrt() * (std::f64::consts::TAU * u2).cos();
                (value + noise * gauss).round().clamp(0.0, 65_535.0) as u16
            })
            .collect()
    }
}

fn search(frame: &[u16], width: usize, height: usize) -> DefocusRings {
    find_defocus_rings(frame, width, height, &RingSearchConfig::default())
}

fn assert_near(measured: f64, expected: f64, tolerance: f64, what: &str) {
    assert!(
        (measured - expected).abs() <= tolerance * expected,
        "{what}: measured {measured:.1} px, expected {expected:.1} px within {:.0}%",
        tolerance * 100.0
    );
}

/// The field of 2026-12-16 at position 50000: faint 250 px donuts, each
/// pixel under the noise, on a vignetted sky crossed by dust shadows.
#[test]
fn faint_donuts_among_dust_shadows_are_found_and_sized() {
    let (width, height) = (2400, 1800);
    let mut sky = Sky::new(width, height);
    let donuts = [
        (500.0, 500.0),
        (1500.0, 700.0),
        (900.0, 1300.0),
        (1900.0, 1350.0),
    ];
    for &(x, y) in &donuts {
        sky.donut(x, y, 250.0, 0.35, 12.0, 0);
    }
    for &(x, y) in &[
        (300.0, 1100.0),
        (1200.0, 300.0),
        (2000.0, 400.0),
        (700.0, 900.0),
    ] {
        sky.dust(x, y, 64.0, 30.0);
    }
    let frame = sky.frame(20.0);
    let found = search(&frame, width, height);

    assert_eq!(
        found.rings.len(),
        donuts.len(),
        "one ring per defocused star and none for a dust shadow: {:?}",
        found.rings
    );
    for ring in &found.rings {
        let nearest = donuts
            .iter()
            .map(|&(x, y)| ((ring.x - x).powi(2) + (ring.y - y).powi(2)).sqrt())
            .fold(f64::INFINITY, f64::min);
        // The sky's tilt pulls a faint ring's light-weighted center a little;
        // the size is what coarse focus uses.
        assert!(
            nearest < 15.0,
            "a ring {nearest:.0} px from any star: {ring:?}"
        );
        assert!(
            ring.center_fill < 0.5,
            "the secondary's shadow is seen: {ring:?}"
        );
    }
    assert_near(found.diameter_px.unwrap(), 250.0, 0.04, "frame ring size");
}

/// The ring size is what turns into a distance, so it must follow defocus
/// in proportion across the range coarse focus works in.
#[test]
fn the_ring_size_follows_the_true_diameter() {
    for diameter in [60.0, 120.0, 250.0, 400.0] {
        let (width, height) = (1600, 1200);
        let mut sky = Sky::new(width, height);
        sky.donut(560.0, 600.0, diameter, 0.35, 40.0, 0);
        sky.donut(1100.0, 560.0, diameter, 0.35, 40.0, 0);
        let found = search(&sky.frame(20.0), width, height);
        assert_near(
            found
                .diameter_px
                .unwrap_or_else(|| panic!("{diameter} px donuts not found")),
            diameter,
            0.05,
            &format!("{diameter} px donuts"),
        );
    }
}

/// A refractor's defocused star has no hole; it is still a ring to size.
#[test]
fn an_unobstructed_disc_is_sized_too() {
    let (width, height) = (1600, 1200);
    let mut sky = Sky::new(width, height);
    sky.donut(800.0, 600.0, 200.0, 0.0, 30.0, 0);
    let found = search(&sky.frame(20.0), width, height);
    assert_eq!(found.rings.len(), 1, "{:?}", found.rings);
    assert!(found.rings[0].center_fill > 0.6, "{:?}", found.rings[0]);
    assert_near(found.diameter_px.unwrap(), 200.0, 0.05, "disc");
}

/// Seeing and spider vanes break a donut into knots; the star detector
/// then finds a few specks. The search finds the donut whole, once.
#[test]
fn a_donut_broken_into_knots_is_one_ring() {
    let (width, height) = (1920, 1080);
    let mut sky = Sky::new(width, height);
    sky.donut(700.0, 540.0, 250.0, 0.35, 60.0, 5);
    sky.donut(1300.0, 500.0, 250.0, 0.35, 60.0, 5);
    let found = search(&sky.frame(20.0), width, height);
    assert_eq!(found.rings.len(), 2, "{:?}", found.rings);
    assert_near(found.diameter_px.unwrap(), 250.0, 0.06, "knotted donuts");
}

#[test]
fn a_starless_sky_with_dust_shadows_has_no_rings() {
    let (width, height) = (2400, 1800);
    let mut sky = Sky::new(width, height);
    for i in 0..12 {
        let x = 200.0 + 170.0 * i as f64;
        let y = 300.0 + 100.0 * (i % 5) as f64;
        sky.dust(x, y, 40.0 + 4.0 * i as f64, 40.0);
    }
    let found = search(&sky.frame(20.0), width, height);
    assert!(found.rings.is_empty(), "{:?}", found.rings);
    assert_eq!(found.diameter_px, None);
}

/// Focused stars are the star detector's: none is a ring.
#[test]
fn focused_stars_are_not_rings() {
    let (width, height) = (1600, 1200);
    let mut sky = Sky::new(width, height);
    for i in 0..40 {
        let x = 100.0 + 35.0 * i as f64;
        let y = 150.0 + 23.0 * ((i * 7) % 40) as f64;
        sky.star(x, y, 1.6, 2000.0);
    }
    let found = search(&sky.frame(20.0), width, height);
    assert!(found.rings.is_empty(), "{:?}", found.rings);
}

/// Out of focus every star is a ring of one size. Round patches of many
/// sizes, as clumps of stars near focus show, give the frame no ring size.
#[test]
fn round_patches_of_many_sizes_give_no_ring_size() {
    let (width, height) = (2400, 1800);
    let mut sky = Sky::new(width, height);
    sky.donut(500.0, 500.0, 45.0, 0.0, 60.0, 0);
    sky.donut(1200.0, 600.0, 140.0, 0.0, 60.0, 0);
    sky.donut(1500.0, 1200.0, 330.0, 0.0, 60.0, 0);
    let found = search(&sky.frame(20.0), width, height);
    assert_eq!(found.rings.len(), 3, "{:?}", found.rings);
    assert_eq!(found.diameter_px, None, "{:?}", found.rings);
}

#[test]
fn a_frame_too_small_to_search_has_no_rings() {
    let frame = vec![1000u16; 16 * 16];
    assert_eq!(search(&frame, 16, 16), DefocusRings::default());
    assert_eq!(search(&[], 0, 0), DefocusRings::default());
}
