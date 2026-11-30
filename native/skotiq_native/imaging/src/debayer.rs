//! Demosaicing of a color sensor's mosaic, for 16-bit camera samples and for
//! the zero-based 32-bit float samples of a calibrated frame.

use rayon::prelude::*;
use skotiq_frame::{BayerColor, BayerPattern, ColorFilterArray, XTransPattern};
use std::ops::{Add, Sub};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum DebayerAlgorithm {
    /// Simple bilinear interpolation (fast)
    #[default]
    Bilinear,
    /// VNG - Variable Number of Gradients (better quality)
    VNG,
    /// Super pixel - 2x2 binning (fastest, half resolution)
    SuperPixel,
}

/// A sample a mosaic holds, with the type its sums are taken in: 16-bit
/// samples are whole ADU summed as integers (a quotient truncates toward zero,
/// a stored value is clamped to 0..=65535); float samples are summed in `f64`
/// and keep the fraction and the sign (calibrated sky below the dark is
/// negative).
pub trait CfaSample: Copy + Default + Send + Sync + 'static {
    type Sum: Copy
        + Default
        + PartialOrd
        + Add<Output = Self::Sum>
        + Sub<Output = Self::Sum>
        + Send
        + Sync;
    fn widen(self) -> Self::Sum;
    fn narrow(sum: Self::Sum) -> Self;
    fn count(n: u32) -> Self::Sum;
    fn quotient(numerator: Self::Sum, denominator: Self::Sum) -> Self::Sum;
    /// The mean of `count` samples summing to `sum`, rounded as the type keeps it.
    fn rounded_mean(sum: Self::Sum, count: Self::Sum) -> Self::Sum;
    fn magnitude(value: Self::Sum) -> Self::Sum;
}

impl CfaSample for u16 {
    type Sum = i64;
    fn widen(self) -> i64 {
        i64::from(self)
    }
    fn narrow(sum: i64) -> Self {
        sum.clamp(0, 65535) as u16
    }
    fn count(n: u32) -> i64 {
        i64::from(n)
    }
    fn quotient(numerator: i64, denominator: i64) -> i64 {
        numerator / denominator
    }
    fn rounded_mean(sum: i64, count: i64) -> i64 {
        (sum + count / 2) / count
    }
    fn magnitude(value: i64) -> i64 {
        value.abs()
    }
}

impl CfaSample for f32 {
    type Sum = f64;
    fn widen(self) -> f64 {
        f64::from(self)
    }
    fn narrow(sum: f64) -> Self {
        sum as f32
    }
    fn count(n: u32) -> f64 {
        f64::from(n)
    }
    fn quotient(numerator: f64, denominator: f64) -> f64 {
        numerator / denominator
    }
    fn rounded_mean(sum: f64, count: f64) -> f64 {
        sum / count
    }
    fn magnitude(value: f64) -> f64 {
        value.abs()
    }
}

#[derive(Debug, Clone)]
pub struct RgbImage<S = u16> {
    pub width: u32,
    pub height: u32,
    pub red: Vec<S>,
    pub green: Vec<S>,
    pub blue: Vec<S>,
}

impl<S: CfaSample> RgbImage<S> {
    fn zeroed(width: u32, height: u32) -> Self {
        let len = width as usize * height as usize;
        Self {
            width,
            height,
            red: vec![S::default(); len],
            green: vec![S::default(); len],
            blue: vec![S::default(); len],
        }
    }

    /// The planes interleaved as R, G, B per pixel.
    pub fn interleaved(&self) -> Vec<S> {
        let len = self.width as usize * self.height as usize;
        let mut output = Vec::with_capacity(len * 3);
        for i in 0..len {
            output.push(self.red[i]);
            output.push(self.green[i]);
            output.push(self.blue[i]);
        }
        output
    }

    /// Fill every pixel's three samples, row by row in parallel.
    fn fill_rows(&mut self, pixel: impl Fn(usize, usize) -> (S, S, S) + Sync) {
        let w = self.width as usize;
        if w == 0 {
            return;
        }
        self.red
            .par_chunks_mut(w)
            .zip(self.green.par_chunks_mut(w))
            .zip(self.blue.par_chunks_mut(w))
            .enumerate()
            .for_each(|(y, ((red_row, green_row), blue_row))| {
                for x in 0..w {
                    (red_row[x], green_row[x], blue_row[x]) = pixel(x, y);
                }
            });
    }
}

impl RgbImage<u16> {
    /// Convert to interleaved RGB16 (for stretching before display)
    pub fn to_rgb16(&self) -> Vec<u16> {
        self.interleaved()
    }
}

/// Demosaic a mosaic to RGB. X-Trans has one method (same-color
/// neighbor averaging); `algorithm` chooses among the Bayer methods.
/// [`DebayerAlgorithm::SuperPixel`] halves the resolution: the result's
/// [`RgbImage::width`] / [`RgbImage::height`] give its geometry.
pub fn demosaic<S: CfaSample>(
    cfa: &ColorFilterArray,
    pixels: &[S],
    width: u32,
    height: u32,
    algorithm: DebayerAlgorithm,
) -> RgbImage<S> {
    match cfa {
        ColorFilterArray::Bayer(pattern) => {
            debayer_bayer(pixels, width, height, *pattern, algorithm)
        }
        ColorFilterArray::XTrans(pattern) => demosaic_xtrans(pixels, width, height, pattern),
    }
}

fn debayer_bayer<S: CfaSample>(
    raw_data: &[S],
    width: u32,
    height: u32,
    pattern: BayerPattern,
    algorithm: DebayerAlgorithm,
) -> RgbImage<S> {
    match algorithm {
        DebayerAlgorithm::Bilinear => debayer_bilinear(raw_data, width, height, pattern),
        DebayerAlgorithm::VNG => debayer_vng(raw_data, width, height, pattern),
        DebayerAlgorithm::SuperPixel => debayer_superpixel(raw_data, width, height, pattern),
    }
}

fn debayer_bilinear<S: CfaSample>(
    pixels: &[S],
    width: u32,
    height: u32,
    pattern: BayerPattern,
) -> RgbImage<S> {
    let (w, h) = (width as usize, height as usize);
    let mut rgb = RgbImage::zeroed(width, height);
    rgb.fill_rows(|x, y| {
        let own = pixels[y * w + x];
        match pattern.color_at(x, y) {
            BayerColor::Red => (
                own,
                interpolate_cross(pixels, w, h, x, y),
                interpolate_diagonal(pixels, w, h, x, y),
            ),
            BayerColor::Blue => (
                interpolate_diagonal(pixels, w, h, x, y),
                interpolate_cross(pixels, w, h, x, y),
                own,
            ),
            BayerColor::Green => {
                if axis_neighbor_color(pattern, x, y, true) == BayerColor::Red {
                    (
                        interpolate_horizontal(pixels, w, h, x, y),
                        own,
                        interpolate_vertical(pixels, w, h, x, y),
                    )
                } else {
                    (
                        interpolate_vertical(pixels, w, h, x, y),
                        own,
                        interpolate_horizontal(pixels, w, h, x, y),
                    )
                }
            }
        }
    });
    rgb
}

fn axis_neighbor_color(pattern: BayerPattern, x: usize, y: usize, horizontal: bool) -> BayerColor {
    if horizontal {
        if x > 0 {
            return pattern.color_at(x - 1, y);
        }
        pattern.color_at(x + 1, y)
    } else if y > 0 {
        pattern.color_at(x, y - 1)
    } else {
        pattern.color_at(x, y + 1)
    }
}

/// The mean of the neighbors at `offsets` that lie inside the frame; 0 when
/// none does.
fn neighbor_mean<S: CfaSample>(
    pixels: &[S],
    w: usize,
    h: usize,
    x: usize,
    y: usize,
    offsets: &[(isize, isize)],
) -> S {
    let (mut sum, mut count) = (S::Sum::default(), 0);
    for &(dx, dy) in offsets {
        let (nx, ny) = (x as isize + dx, y as isize + dy);
        if nx >= 0 && ny >= 0 && (nx as usize) < w && (ny as usize) < h {
            sum = sum + pixels[ny as usize * w + nx as usize].widen();
            count += 1;
        }
    }
    if count == 0 {
        return S::default();
    }
    S::narrow(S::quotient(sum, S::count(count)))
}

/// Interpolate from 4 adjacent pixels (cross pattern)
fn interpolate_cross<S: CfaSample>(pixels: &[S], w: usize, h: usize, x: usize, y: usize) -> S {
    neighbor_mean(pixels, w, h, x, y, &[(-1, 0), (1, 0), (0, -1), (0, 1)])
}

/// Interpolate from 4 diagonal pixels
fn interpolate_diagonal<S: CfaSample>(pixels: &[S], w: usize, h: usize, x: usize, y: usize) -> S {
    neighbor_mean(pixels, w, h, x, y, &[(-1, -1), (1, -1), (-1, 1), (1, 1)])
}

fn interpolate_horizontal<S: CfaSample>(pixels: &[S], w: usize, h: usize, x: usize, y: usize) -> S {
    neighbor_mean(pixels, w, h, x, y, &[(-1, 0), (1, 0)])
}

fn interpolate_vertical<S: CfaSample>(pixels: &[S], w: usize, h: usize, x: usize, y: usize) -> S {
    neighbor_mean(pixels, w, h, x, y, &[(0, -1), (0, 1)])
}

/// VNG (Variable Number of Gradients) debayering
/// Higher quality but slower than bilinear
fn debayer_vng<S: CfaSample>(
    pixels: &[S],
    width: u32,
    height: u32,
    pattern: BayerPattern,
) -> RgbImage<S> {
    let (w, h) = (width as usize, height as usize);
    let mut rgb = RgbImage::zeroed(width, height);
    rgb.fill_rows(|x, y| {
        if y < 2 || y + 2 >= h || x < 2 || x + 2 >= w {
            return border_pixel(pixels, w, h, x, y, pattern);
        }
        let gradients = calculate_gradients(pixels, w, x, y);
        let min_g = gradients
            .iter()
            .copied()
            .fold(gradients[0], |m, g| if g < m { g } else { m });
        // Chang/Cok VNG criterion: directions whose gradient is at or below
        // 1.5 x the smallest are smooth and interpolated along.
        let threshold = S::quotient(min_g + min_g + min_g, S::count(2));
        vng_interpolate(
            pixels,
            w,
            h,
            x,
            y,
            &gradients,
            threshold,
            pattern.color_at(x, y),
            pattern,
        )
    });
    rgb
}

fn border_pixel<S: CfaSample>(
    pixels: &[S],
    w: usize,
    h: usize,
    x: usize,
    y: usize,
    pattern: BayerPattern,
) -> (S, S, S) {
    let own = pixels[y * w + x];
    match pattern.color_at(x, y) {
        BayerColor::Red => (
            own,
            interpolate_cross(pixels, w, h, x, y),
            interpolate_diagonal(pixels, w, h, x, y),
        ),
        BayerColor::Green => {
            // A green site has two phases: in a red row its horizontal
            // neighbours are red and its vertical neighbours blue; in a blue
            // row this is reversed.
            let horiz_neighbor = if x + 1 < w {
                pattern.color_at(x + 1, y)
            } else {
                pattern.color_at(x - 1, y)
            };
            if horiz_neighbor == BayerColor::Red {
                (
                    interpolate_horizontal(pixels, w, h, x, y),
                    own,
                    interpolate_vertical(pixels, w, h, x, y),
                )
            } else {
                (
                    interpolate_vertical(pixels, w, h, x, y),
                    own,
                    interpolate_horizontal(pixels, w, h, x, y),
                )
            }
        }
        BayerColor::Blue => (
            interpolate_diagonal(pixels, w, h, x, y),
            interpolate_cross(pixels, w, h, x, y),
            own,
        ),
    }
}

/// Gradients in the order N, NE, E, SE, S, SW, W, NW.
fn calculate_gradients<S: CfaSample>(pixels: &[S], w: usize, x: usize, y: usize) -> [S::Sum; 8] {
    let p = |dx: isize, dy: isize| -> S::Sum {
        pixels[(y as isize + dy) as usize * w + (x as isize + dx) as usize].widen()
    };
    let g = |a: (isize, isize), b: (isize, isize), c: (isize, isize), d: (isize, isize)| {
        S::magnitude(p(a.0, a.1) - p(b.0, b.1)) + S::magnitude(p(c.0, c.1) - p(d.0, d.1))
    };
    [
        g((0, -2), (0, 0), (0, -1), (0, 1)),
        g((2, -2), (0, 0), (1, -1), (-1, 1)),
        g((2, 0), (0, 0), (1, 0), (-1, 0)),
        g((2, 2), (0, 0), (1, 1), (-1, -1)),
        g((0, 2), (0, 0), (0, 1), (0, -1)),
        g((-2, 2), (0, 0), (-1, 1), (1, -1)),
        g((-2, 0), (0, 0), (-1, 0), (1, 0)),
        g((-2, -2), (0, 0), (-1, -1), (1, 1)),
    ]
}

/// VNG interpolation using gradient-selected directions
///
/// For each of the 8 directions (N, NE, E, SE, S, SW, W, NW), we compute
/// candidate R, G, B values by sampling same-color neighbors along that
/// direction. We then select only the directions whose gradient is at or
/// below a threshold (1.5x the minimum gradient), and average the candidate
/// colors from those low-gradient directions. This produces smoother
/// interpolation along edges while preserving detail.
#[allow(clippy::too_many_arguments)]
fn vng_interpolate<S: CfaSample>(
    pixels: &[S],
    w: usize,
    h: usize,
    x: usize,
    y: usize,
    gradients: &[S::Sum; 8],
    threshold: S::Sum,
    color: BayerColor,
    pattern: BayerPattern,
) -> (S, S, S) {
    let val = pixels[y * w + x].widen();
    let px = |dx: isize, dy: isize| -> S::Sum {
        pixels[(y as isize + dy) as usize * w + (x as isize + dx) as usize].widen()
    };
    let half = |d: S::Sum| S::quotient(d, S::count(2));
    let cross = || interpolate_cross(pixels, w, h, x, y).widen();
    let diagonal = || interpolate_diagonal(pixels, w, h, x, y).widen();
    let horizontal = || interpolate_horizontal(pixels, w, h, x, y).widen();
    let vertical = || interpolate_vertical(pixels, w, h, x, y).widen();

    const DIRECTIONS: [(isize, isize); 8] = [
        (0, -1),
        (1, -1),
        (1, 0),
        (1, 1),
        (0, 1),
        (-1, 1),
        (-1, 0),
        (-1, -1),
    ];

    // Each selected direction estimates the missing colors at the center from
    // its samples at distance 1 and 2, adjusted by the center's own color.
    let zero = S::Sum::default();
    let (mut sum_r, mut sum_g, mut sum_b, mut count) = (zero, zero, zero, 0);
    for (i, &(dx, dy)) in DIRECTIONS.iter().enumerate() {
        if gradients[i] > threshold {
            continue;
        }
        let p1 = px(dx, dy);
        let p2 = px(dx * 2, dy * 2);
        let c1 = pattern.color_at((x as isize + dx) as usize, (y as isize + dy) as usize);
        let c2 = pattern.color_at(
            (x as isize + dx * 2) as usize,
            (y as isize + dy * 2) as usize,
        );
        let along = |want: BayerColor, fallback: &dyn Fn() -> S::Sum| {
            if c1 == want {
                p1 + half(val - p2)
            } else if c2 == want {
                p2 + half(val - p1)
            } else {
                fallback()
            }
        };
        let (est_r, est_g, est_b) = match color {
            BayerColor::Red => {
                let est_g = if c1 == BayerColor::Green && c2 != BayerColor::Red {
                    p1
                } else {
                    along(BayerColor::Green, &cross)
                };
                (val, est_g, along(BayerColor::Blue, &diagonal))
            }
            BayerColor::Blue => {
                let est_g = if c1 == BayerColor::Green && c2 != BayerColor::Blue {
                    p1
                } else {
                    along(BayerColor::Green, &cross)
                };
                (along(BayerColor::Red, &diagonal), est_g, val)
            }
            BayerColor::Green => {
                // Red lies along the row in a red row and along the column in
                // a blue row; blue the other way.
                let (red_axis, blue_axis): (&dyn Fn() -> S::Sum, &dyn Fn() -> S::Sum) =
                    if axis_neighbor_color(pattern, x, y, true) == BayerColor::Red {
                        (&horizontal, &vertical)
                    } else {
                        (&vertical, &horizontal)
                    };
                let est_r = if c1 == BayerColor::Red && c2 != BayerColor::Green {
                    p1
                } else {
                    along(BayerColor::Red, red_axis)
                };
                let est_b = if c1 == BayerColor::Blue && c2 != BayerColor::Green {
                    p1
                } else {
                    along(BayerColor::Blue, blue_axis)
                };
                (est_r, val, est_b)
            }
        };
        sum_r = sum_r + est_r;
        sum_g = sum_g + est_g;
        sum_b = sum_b + est_b;
        count += 1;
    }

    // The threshold is at least the smallest gradient, so some direction
    // always passes; all eight are used if none did.
    if count == 0 {
        for &(dx, dy) in &DIRECTIONS {
            let p1 = px(dx, dy);
            sum_r = sum_r + p1;
            sum_g = sum_g + p1;
            sum_b = sum_b + p1;
            count += 1;
        }
    }

    let count = S::count(count);
    (
        S::narrow(S::quotient(sum_r, count)),
        S::narrow(S::quotient(sum_g, count)),
        S::narrow(S::quotient(sum_b, count)),
    )
}

/// Super-pixel debayering (2x2 binning)
/// Produces half-resolution image but fastest method
fn debayer_superpixel<S: CfaSample>(
    pixels: &[S],
    width: u32,
    height: u32,
    pattern: BayerPattern,
) -> RgbImage<S> {
    let w = width as usize;
    let mut rgb = RgbImage::zeroed(width / 2, height / 2);
    rgb.fill_rows(|x, y| {
        let at = |dx: usize, dy: usize| pixels[(y * 2 + dy) * w + x * 2 + dx];
        let mean = |a: S, b: S| S::narrow(S::quotient(a.widen() + b.widen(), S::count(2)));
        let (p00, p10, p01, p11) = (at(0, 0), at(1, 0), at(0, 1), at(1, 1));
        match pattern {
            BayerPattern::Rggb => (p00, mean(p10, p01), p11),
            BayerPattern::Bggr => (p11, mean(p10, p01), p00),
            BayerPattern::Grbg => (p10, mean(p00, p11), p01),
            BayerPattern::Gbrg => (p01, mean(p00, p11), p10),
        }
    });
    rgb
}

/// X-Trans demosaic: each missing color is the mean of the same-color samples
/// in the 3×3 neighborhood, or the 5×5 one where the 3×3 has none (X-Trans
/// leaves some 3×3 windows without red or blue). A linear method, so the output
/// stays linear in the sensor signal.
fn demosaic_xtrans<S: CfaSample>(
    pixels: &[S],
    width: u32,
    height: u32,
    pattern: &XTransPattern,
) -> RgbImage<S> {
    let (w, h) = (width as usize, height as usize);
    let mut rgb = RgbImage::zeroed(width, height);
    if w == 0 || h == 0 {
        return rgb;
    }
    let neighbor_mean = |x: usize, y: usize, color: BayerColor, radius: usize| -> Option<S> {
        let (mut sum, mut count) = (S::Sum::default(), 0);
        for yy in y.saturating_sub(radius)..=(y + radius).min(h - 1) {
            for xx in x.saturating_sub(radius)..=(x + radius).min(w - 1) {
                if pattern.color_at(xx, yy) == color {
                    sum = sum + pixels[yy * w + xx].widen();
                    count += 1;
                }
            }
        }
        (count > 0).then(|| S::narrow(S::rounded_mean(sum, S::count(count))))
    };
    let sample = |x: usize, y: usize, color: BayerColor| -> S {
        if pattern.color_at(x, y) == color {
            pixels[y * w + x]
        } else {
            neighbor_mean(x, y, color, 1)
                .or_else(|| neighbor_mean(x, y, color, 2))
                .unwrap_or_default()
        }
    };
    rgb.fill_rows(|x, y| {
        (
            sample(x, y, BayerColor::Red),
            sample(x, y, BayerColor::Green),
            sample(x, y, BayerColor::Blue),
        )
    });
    rgb
}

#[cfg(test)]
mod color_filter_array_tests {
    use super::*;

    /// The X-T3 cell as LibRaw and rawpy report it for a public X-T3 RAF.
    const XT3: &str = "GGRGGBGGBGGRBRGRBGGGBGGRGGRGGBRBGBRG";

    #[test]
    fn letters_round_trip_for_bayer_and_xtrans() {
        for letters in ["RGGB", "BGGR", "GRBG", "GBRG", XT3] {
            let cfa = ColorFilterArray::parse(letters).expect(letters);
            assert_eq!(cfa.letters(), letters);
        }
        assert!(matches!(
            ColorFilterArray::parse(XT3),
            Some(ColorFilterArray::XTrans(_))
        ));
    }

    #[test]
    fn strings_that_are_no_filter_are_refused() {
        assert_eq!(ColorFilterArray::parse("RGB"), None);
        assert_eq!(ColorFilterArray::parse("CMYG"), None);
        assert_eq!(ColorFilterArray::parse(&"G".repeat(36)), None);
    }

    #[test]
    fn a_shift_moves_the_origin_inside_the_cell() {
        let bayer = ColorFilterArray::parse("RGGB").unwrap();
        assert_eq!(bayer.shifted(1, 0).letters(), "GRBG");
        assert_eq!(bayer.shifted(-1, 1).letters(), "BGGR");

        let xtrans = ColorFilterArray::parse(XT3).unwrap();
        assert_eq!(xtrans.shifted(6, -12), xtrans);
        let moved = xtrans.shifted(2, 1);
        for y in 0..6 {
            for x in 0..6 {
                assert_eq!(moved.color_at(x, y), xtrans.color_at(x + 2, y + 1));
            }
        }
    }

    #[test]
    fn xtrans_demosaic_keeps_a_flat_field_flat_and_colors_separate() {
        let cfa = ColorFilterArray::parse(XT3).unwrap();
        let (w, h) = (24usize, 18usize);
        let level = |c: BayerColor| match c {
            BayerColor::Red => 1000u16,
            BayerColor::Green => 2000,
            BayerColor::Blue => 3000,
        };
        let mosaic: Vec<u16> = (0..w * h)
            .map(|i| level(cfa.color_at(i % w, i / w)))
            .collect();
        let rgb = demosaic(
            &cfa,
            &mosaic,
            w as u32,
            h as u32,
            DebayerAlgorithm::Bilinear,
        );
        assert!(rgb.red.iter().all(|&v| v == 1000));
        assert!(rgb.green.iter().all(|&v| v == 2000));
        assert!(rgb.blue.iter().all(|&v| v == 3000));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn patterned_raw(pattern: BayerPattern, width: u32, height: u32) -> Vec<u16> {
        let mut pixels = Vec::with_capacity((width * height) as usize);
        for y in 0..height as usize {
            for x in 0..width as usize {
                let value = match pattern.color_at(x, y) {
                    BayerColor::Red => 1000,
                    BayerColor::Green => 500,
                    BayerColor::Blue => 100,
                };
                pixels.push(value);
            }
        }
        pixels
    }

    #[test]
    fn bilinear_green_interpolation_uses_correct_neighbors_for_rggb() {
        let pixels = patterned_raw(BayerPattern::Rggb, 4, 4);
        let rgb = debayer_bayer(
            &pixels,
            4,
            4,
            BayerPattern::Rggb,
            DebayerAlgorithm::Bilinear,
        )
        .to_rgb16();
        let idx = (4 + 2) * 3;
        assert_eq!(rgb[idx], 1000);
        assert_eq!(rgb[idx + 1], 500);
        assert_eq!(rgb[idx + 2], 100);
    }

    #[test]
    fn bilinear_green_interpolation_uses_correct_neighbors_for_bggr() {
        let pixels = patterned_raw(BayerPattern::Bggr, 4, 4);
        let rgb = debayer_bayer(
            &pixels,
            4,
            4,
            BayerPattern::Bggr,
            DebayerAlgorithm::Bilinear,
        )
        .to_rgb16();
        let idx = ((2 * 4) + 1) * 3;
        assert_eq!(rgb[idx], 1000);
        assert_eq!(rgb[idx + 1], 500);
        assert_eq!(rgb[idx + 2], 100);
    }

    #[test]
    fn vng_border_green_phase_picks_correct_axis() {
        // A green border pixel in a *blue* row (RGGB (0,1)) has blue
        // neighbours horizontally and red vertically, so the border handler
        // must pick the phase from the row, not assume the red-row phase. A
        // 4x4 image is entirely within the 2-pixel VNG border, so every pixel
        // exercises `process_border_pixel`.
        // With uniform per-colour values (R=1000, G=500, B=100) the recovered
        // channels must equal the true colours regardless of stencil size.
        let pixels = patterned_raw(BayerPattern::Rggb, 4, 4);
        let rgb =
            debayer_bayer(&pixels, 4, 4, BayerPattern::Rggb, DebayerAlgorithm::VNG).to_rgb16();
        // Green site at (x=0, y=1): a blue-row green on the border.
        let (x, y) = (0usize, 1usize);
        let idx = (y * 4 + x) * 3;
        assert_eq!(
            rgb[idx], 1000,
            "red must come from the vertical red neighbours"
        );
        assert_eq!(rgb[idx + 1], 500, "green is the sampled value");
        assert_eq!(
            rgb[idx + 2],
            100,
            "blue must come from the horizontal blue neighbours"
        );
    }

    /// On a flat field every color keeps its level under VNG, at the green
    /// sites of both rows (a green site in a blue row has blue neighbors
    /// horizontally and red ones vertically), for 16-bit and float samples.
    #[test]
    fn vng_keeps_a_flat_colored_field_flat() {
        for pattern in [
            BayerPattern::Rggb,
            BayerPattern::Bggr,
            BayerPattern::Grbg,
            BayerPattern::Gbrg,
        ] {
            let pixels = patterned_raw(pattern, 12, 12);
            let rgb = debayer_bayer(&pixels, 12, 12, pattern, DebayerAlgorithm::VNG);
            assert!(rgb.red.iter().all(|&v| v == 1000), "{pattern:?} red");
            assert!(rgb.green.iter().all(|&v| v == 500), "{pattern:?} green");
            assert!(rgb.blue.iter().all(|&v| v == 100), "{pattern:?} blue");

            let float: Vec<f32> = pixels.iter().map(|&v| f32::from(v) - 300.5).collect();
            let rgb = debayer_bayer(&float, 12, 12, pattern, DebayerAlgorithm::VNG);
            assert!(rgb.red.iter().all(|&v| v == 699.5), "{pattern:?} float red");
            assert!(
                rgb.green.iter().all(|&v| v == 199.5),
                "{pattern:?} float green"
            );
            assert!(
                rgb.blue.iter().all(|&v| v == -200.5),
                "{pattern:?} float blue"
            );
        }
    }

    #[test]
    fn vng_threshold_excludes_high_gradient_directions_at_vertical_edge() {
        // Synthetic 9x9 RGGB image with a sharp vertical edge between columns
        // 4 and 5: left half is dark, right half is bright. We probe the
        // gradients at the edge column (x = 4) and confirm that the E/W
        // directional gradients exceed the VNG threshold (1.5 * min_g) and
        // would therefore be excluded — the threshold actually filters
        // something rather than passing every direction.
        let w: usize = 9;
        let h: usize = 9;
        let mut pixels = vec![0u16; w * h];
        for y in 0..h {
            for x in 0..w {
                // Bright right-half, dark left-half. Use the same brightness
                // for every Bayer color so the only gradient is the edge
                // itself, not the natural color mosaic pattern.
                let base: u16 = if x >= 5 { 50_000 } else { 1_000 };
                pixels[y * w + x] = base;
            }
        }

        // Probe at (x = 4, y = 4): the pixel just to the left of the edge.
        // Direction order from calculate_gradients: [N, NE, E, SE, S, SW, W, NW].
        let gradients = calculate_gradients(&pixels, w, 4, 4);
        let min_g = gradients.iter().copied().min().unwrap();
        let threshold = (min_g * 3) / 2;

        // N and S directions look at same-brightness neighbors (all in the
        // dark half), so their gradient must be the minimum (zero here).
        assert_eq!(gradients[0], 0, "N gradient on uniform column must be 0");
        assert_eq!(gradients[4], 0, "S gradient on uniform column must be 0");
        assert_eq!(min_g, 0, "minimum gradient on uniform column must be 0");
        assert_eq!(threshold, 0, "(min_g * 3) / 2 must be 0 when min_g = 0");

        // E direction crosses the edge: idx(2,0) is in the bright half,
        // idx(0,0) is in the dark half — the gradient must be huge and
        // therefore exceed the threshold.
        let east = gradients[2];
        assert!(
            east > threshold,
            "east gradient {east} must exceed threshold {threshold} at vertical edge",
        );
        // Same goes for NE and SE — all have a sample in the bright half.
        assert!(
            gradients[1] > threshold,
            "NE gradient must exceed threshold"
        );
        assert!(
            gradients[3] > threshold,
            "SE gradient must exceed threshold"
        );

        // Sanity check: the buggy formula min + 1.5*(max - min) would have
        // produced a threshold strictly greater than max, so every direction
        // would have passed. Verify our new threshold is NOT degenerate.
        let max_g = gradients.iter().copied().max().unwrap();
        let buggy_threshold = min_g + (max_g - min_g) * 3 / 2;
        assert!(
            buggy_threshold > max_g,
            "buggy formula would have passed every direction (sanity check)",
        );
        assert!(
            threshold < max_g,
            "fixed threshold must be below max gradient so it actually filters",
        );

        // Finally, run VNG end-to-end and ensure it produces a non-trivial
        // result (no panics, output preserves the bright/dark contrast).
        let rgb = debayer_bayer(
            &pixels,
            w as u32,
            h as u32,
            BayerPattern::Rggb,
            DebayerAlgorithm::VNG,
        )
        .to_rgb16();
        let dark_idx = (4 * w + 2) * 3;
        let bright_idx = (4 * w + 7) * 3;
        let dark_sum: u32 =
            rgb[dark_idx] as u32 + rgb[dark_idx + 1] as u32 + rgb[dark_idx + 2] as u32;
        let bright_sum: u32 =
            rgb[bright_idx] as u32 + rgb[bright_idx + 1] as u32 + rgb[bright_idx + 2] as u32;
        assert!(
            bright_sum > dark_sum * 10,
            "VNG must preserve the vertical-edge contrast: bright_sum={bright_sum} dark_sum={dark_sum}",
        );
    }
}
