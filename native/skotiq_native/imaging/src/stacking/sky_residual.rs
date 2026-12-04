//! A preview-only estimate of residual flat-field structure. A fixed celestial
//! signal cancels when differencing the same registered cell across exposures.
//! A remaining gain error changes with the (pre sky-matching) sky brightness.
use rayon::prelude::*;

#[derive(Clone, Copy, Default)]
struct Moments {
    seen: u32,
    w: f64,
    x: f64,
    xx: f64,
    y: f64,
    xy: f64,
}

#[derive(Default)]
pub(super) struct SkyResidual {
    width: usize,
    height: usize,
    step: usize,
    cols: usize,
    rows: usize,
    moments: Vec<[Moments; 4]>,
    anchor: Vec<f64>,
    stars: Vec<bool>,
    counts: [usize; 2],
    correction: Vec<f32>,
}

impl SkyResidual {
    pub fn new(width: usize, height: usize) -> Option<Self> {
        let step = width.max(height).div_ceil(300).max(4);
        let cols = width / step;
        let rows = height / step;
        if cols.min(rows) < 24 {
            return None;
        }
        Some(Self {
            width,
            height,
            step,
            cols,
            rows,
            moments: vec![[Moments::default(); 4]; cols * rows],
            anchor: vec![f64::NAN; cols * rows],
            ..Self::default()
        })
    }

    pub fn brightness(&self, sample: impl Fn(usize) -> f64) -> f64 {
        let mut sky: Vec<_> = (0..self.rows)
            .flat_map(|y| (0..self.cols).map(move |x| (x, y)))
            .map(|(x, y)| {
                sample((y * self.step + self.step / 2) * self.width + x * self.step + self.step / 2)
            })
            .filter(|v| v.is_finite())
            .collect();
        if sky.len() < self.cols * self.rows / 2 {
            return f64::NAN;
        }
        let mid = sky.len() / 2;
        *sky.select_nth_unstable_by(mid, f64::total_cmp).1
    }

    pub fn observe(
        &mut self,
        sky: f64,
        weight: f64,
        cos_angle: f64,
        sample: impl Fn(usize) -> f64 + Sync,
    ) {
        if !(sky > 0.0 && sky.is_finite() && weight > 0.0 && weight.is_finite())
            || cos_angle.abs() < 0.97
        {
            return;
        }
        let pier = usize::from(cos_angle < 0.0);
        let slot = 2 * (self.counts[pier] % 2) + pier;
        self.counts[pier] += 1;
        let (cols, step, width) = (self.cols, self.step, self.width);
        self.moments
            .par_iter_mut()
            .zip(&mut self.anchor)
            .enumerate()
            .for_each(|(i, (cell, anchor))| {
                let x0 = (i % cols) * step;
                let y0 = (i / cols) * step;
                let stride = (step / 6).max(1);
                let mut sum = 0.0;
                let mut n = 0;
                let mut possible = 0;
                for y in (y0..y0 + step).step_by(stride) {
                    for x in (x0..x0 + step).step_by(stride) {
                        possible += 1;
                        let value = sample(y * width + x);
                        if value.is_finite() {
                            n += 1;
                            sum += value;
                        }
                    }
                }
                if n * 4 < possible * 3 {
                    return;
                }
                let value = sum / n as f64;
                if !anchor.is_finite() {
                    *anchor = value;
                }
                let residual = value - *anchor;
                let m = &mut cell[slot];
                m.seen += 1;
                m.w += weight;
                m.x += weight * sky;
                m.xx += weight * sky * sky;
                m.y += weight * residual;
                m.xy += weight * sky * residual;
            });
        if self.stars.is_empty() {
            self.stars = stellar_cells(&self.anchor, self.cols, self.rows);
        }
        self.rebuild();
    }

    fn rebuild(&mut self) {
        // Each represented orientation must be witnessed on both time folds.
        if self.counts.iter().sum::<usize>() < 12 || self.counts.iter().any(|&n| n > 0 && n < 6) {
            self.correction.clear();
            return;
        }
        let n = self.moments.len();
        let mut values = [vec![0.0; n], vec![0.0; n]];
        let mut mask = vec![0.0; n];
        for (i, cell) in self.moments.iter().enumerate() {
            let weight: f64 = cell.iter().map(|m| m.w).sum();
            if weight <= 0.0 {
                continue;
            }
            let mean = cell.iter().map(|m| m.y).sum::<f64>() / weight;
            let mut valid = true;
            for fold in 0..2 {
                // Eliminate each pier's own slope from the weighted normal
                // equations, leaving the one sky-independent intercept.
                let mut num = 0.;
                let mut den = 0.;
                let mut sw = 0.;
                for (m, &count) in cell[2 * fold..2 * fold + 2].iter().zip(&self.counts) {
                    if count == 0 {
                        continue;
                    }
                    if m.seen < 3 || m.w == 0. || m.xx <= 0. {
                        valid = false;
                        break;
                    }
                    sw += m.w;
                    num += m.y - m.x * m.xy / m.xx;
                    den += m.w - m.x * m.x / m.xx;
                }
                // Relative leverage is scale-free: do not extrapolate a
                // zero-sky intercept from a nearly constant sky brightness.
                if !valid || den < 0.012 * sw || den <= 0. {
                    valid = false;
                    break;
                }
                values[fold][i] = (num / den - mean) as f32;
            }
            if valid {
                mask[i] = 1.;
            } else {
                values[0][i] = 0.;
                values[1][i] = 0.;
            }
        }
        if mask.iter().sum::<f32>() < n as f32 * 0.5 {
            self.correction.clear();
            return;
        }
        // A star's changing PSF is not a flat-field witness. Estimate the
        // slowly varying residual at these cells from the surrounding sky.
        // Zeroing it at the star would put the edge of its mask into the display.
        let background: Vec<_> = mask
            .iter()
            .zip(&self.stars)
            .map(|(&weight, &star)| if star { 0. } else { weight })
            .collect();
        if background.iter().sum::<f32>() < n as f32 * 0.25 {
            self.correction.clear();
            return;
        }
        for field in &mut values {
            interpolate_stars(field, &background, &mask, self.cols, self.rows);
        }
        let smooth = |v: &[f32], r: usize| masked_box(v, &mask, self.cols, self.rows, r);
        let mut low = [smooth(&values[0], 2), smooth(&values[1], 2)];
        let mut correction = vec![0.; n];
        let size = self.cols.max(self.rows);
        for fraction in [0.012, 0.035, 0.10, 0.23] {
            let radius = ((size as f32 * fraction).round() as usize).max(3);
            let next = [smooth(&values[0], radius), smooth(&values[1], radius)];
            let mut cross = vec![0.; n];
            let mut power = vec![0.; n];
            let mut band = vec![0.; n];
            for i in 0..n {
                let a = low[0][i] - next[0][i];
                let b = low[1][i] - next[1][i];
                cross[i] = 2. * a * b;
                power[i] = a * a + b * b;
                band[i] = (a + b) * 0.5;
            }
            let cross = smooth(&cross, (radius / 2).max(2));
            let power = smooth(&power, (radius / 2).max(2));
            for i in 0..n {
                let agree = (cross[i] / power[i].max(1.)).clamp(0., 0.95);
                correction[i] += 0.5 * band[i] * agree * mask[i];
            }
            low = next;
        }
        self.correction = correction;
    }

    pub fn apply(&self, pixels: &mut [u16]) {
        self.apply_offsets(pixels, |pixel, offset| {
            if *pixel != 0 {
                *pixel = (f32::from(*pixel) + offset).round().clamp(0.0, 65535.0) as u16;
            }
        });
    }

    pub fn apply_f32(&self, pixels: &mut [f32]) {
        self.apply_offsets(pixels, |pixel, offset| {
            if *pixel > 0.0 {
                *pixel = (*pixel + offset).max(0.0);
            }
        });
    }

    pub(super) fn offset_row(&self, y: usize) -> impl Fn(usize) -> f32 + '_ {
        let fy = ((y as f32 + 0.5) / self.step as f32 - 0.5).clamp(0., (self.rows - 1) as f32);
        let y0 = fy as usize;
        let y1 = (y0 + 1).min(self.rows - 1);
        let ty = fy - y0 as f32;
        move |x| {
            if self.correction.is_empty() {
                return 0.;
            }
            let fx = ((x as f32 + 0.5) / self.step as f32 - 0.5).clamp(0., (self.cols - 1) as f32);
            let x0 = fx as usize;
            let x1 = (x0 + 1).min(self.cols - 1);
            let tx = fx - x0 as f32;
            let at = |row, col| self.correction[row * self.cols + col];
            (at(y0, x0) * (1. - tx) + at(y0, x1) * tx) * (1. - ty)
                + (at(y1, x0) * (1. - tx) + at(y1, x1) * tx) * ty
        }
    }

    fn apply_offsets<T: Send>(&self, pixels: &mut [T], add: impl Fn(&mut T, f32) + Sync) {
        if self.correction.is_empty() || pixels.len() != self.width * self.height {
            return;
        }
        pixels
            .par_chunks_mut(self.width)
            .enumerate()
            .for_each(|(y, row)| {
                let offset = self.offset_row(y);
                for (x, pixel) in row.iter_mut().enumerate() {
                    add(pixel, offset(x));
                }
            });
    }
}

// Match the research witness mask at the resolution of the regression. A
// local median follows an illumination gradient; positive compact outliers
// and their wings are excluded even when they agree between time folds.
fn stellar_cells(anchor: &[f64], cols: usize, rows: usize) -> Vec<bool> {
    let mut contrast = vec![0.; anchor.len()];
    for (i, &v) in anchor.iter().enumerate() {
        if !v.is_finite() {
            continue;
        }
        let (x, y) = (i % cols, i / cols);
        let mut local = [0.; 25];
        let mut n = 0;
        for yy in y.saturating_sub(2)..=(y + 2).min(rows - 1) {
            for xx in x.saturating_sub(2)..=(x + 2).min(cols - 1) {
                let value = anchor[yy * cols + xx];
                if value.is_finite() {
                    local[n] = value;
                    n += 1;
                }
            }
        }
        if n >= 9 {
            contrast[i] = v - *local[..n].select_nth_unstable_by(n / 2, f64::total_cmp).1;
        }
    }
    let mut deviations = contrast.iter().map(|v| v.abs()).collect::<Vec<_>>();
    let middle = deviations.len() / 2;
    let noise = 1.4826
        * deviations
            .select_nth_unstable_by(middle, f64::total_cmp)
            .1
            .to_owned();
    let threshold = (4.2 * noise).max(1.0);
    let mut stars = vec![false; anchor.len()];
    for (i, &signal) in contrast.iter().enumerate() {
        if signal <= threshold {
            continue;
        }
        let (x, y) = (i % cols, i / cols);
        let radius = (1.0 + (signal / threshold).sqrt() * 0.7).clamp(1.5, 6.0);
        let r = radius.ceil() as usize;
        for yy in y.saturating_sub(r)..=(y + r).min(rows - 1) {
            for xx in x.saturating_sub(r)..=(x + r).min(cols - 1) {
                if (xx.abs_diff(x).pow(2) + yy.abs_diff(y).pow(2)) as f64 <= radius * radius {
                    stars[yy * cols + xx] = true;
                }
            }
        }
    }
    stars
}

fn interpolate_stars(
    field: &mut [f32],
    background: &[f32],
    coverage: &[f32],
    cols: usize,
    rows: usize,
) {
    let holes: Vec<_> = (0..field.len())
        .filter(|&i| coverage[i] > 0. && background[i] == 0.)
        .collect();
    if holes.is_empty() {
        return;
    }
    let wide = masked_box(field, background, cols, rows, 10);
    for &i in &holes {
        field[i] = wide[i];
    }
    // A harmonic fill carries the surrounding illumination through the
    // stellar footprints without using the changing stellar profiles.
    let mut next = vec![0.; holes.len()];
    for _ in 0..24 {
        for (&i, value) in holes.iter().zip(&mut next) {
            let (x, y) = (i % cols, i / cols);
            let mut total = 0.;
            let mut n = 0.;
            for j in [
                y * cols + x.saturating_sub(1),
                y * cols + (x + 1).min(cols - 1),
                y.saturating_sub(1) * cols + x,
                (y + 1).min(rows - 1) * cols + x,
            ] {
                if coverage[j] > 0. {
                    total += field[j];
                    n += 1.;
                }
            }
            *value = if n > 0. { total / n } else { field[i] };
        }
        for (&i, &value) in holes.iter().zip(&next) {
            field[i] = value;
        }
    }
}

// Window sums with missing-cell weights. Integral images keep each spatial
// band linear in the number of cells even for a wide illumination residual.
fn masked_box(v: &[f32], mask: &[f32], w: usize, h: usize, r: usize) -> Vec<f32> {
    let stride = w + 1;
    let mut sums = vec![[0f64; 2]; stride * (h + 1)];
    for y in 0..h {
        let mut row = [0.; 2];
        for x in 0..w {
            let i = y * w + x;
            row[0] += (v[i] * mask[i]) as f64;
            row[1] += mask[i] as f64;
            let j = (y + 1) * stride + x + 1;
            sums[j] = [sums[j - stride][0] + row[0], sums[j - stride][1] + row[1]];
        }
    }
    (0..w * h)
        .map(|i| {
            let (x, y) = (i % w, i / w);
            let (a, b) = (x.saturating_sub(r), y.saturating_sub(r));
            let (c, d) = ((x + r + 1).min(w), (y + r + 1).min(h));
            let sum = |k: usize| {
                sums[d * stride + c][k] - sums[d * stride + a][k] - sums[b * stride + c][k]
                    + sums[b * stride + a][k]
            };
            (sum(0) / sum(1).max(1.)) as f32
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn float_display_correction_preserves_hdr_fractional_and_missing_samples() {
        let mut model = SkyResidual::new(128, 128).unwrap();
        model.correction = vec![1.25; model.cols * model.rows];
        let mut pixels = vec![70000.5; 128 * 128];
        pixels[0] = 0.0;
        model.apply_f32(&mut pixels);
        assert_eq!(pixels[0], 0.0);
        assert!(pixels[1..].iter().all(|&v| v == 70001.75));
    }

    #[test]
    fn a_bright_stars_variable_wings_do_not_cut_a_hole_in_the_sky_model() {
        let (w, h) = (256, 192);
        let mut model = SkyResidual::new(w, h).unwrap();
        for k in 0..24 {
            let sky = [500., 900., 800., 1200., 700., 450., 1100.][k % 7];
            model.observe(sky, 1., if k < 10 { 1. } else { -1. }, |i| {
                let dx = (i % w) as f64 - 124.;
                let dy = (i / w) as f64 - 95.;
                let r2 = dx * dx + dy * dy;
                sky + 5000. * (-r2 / 28.).exp() + 0.4 * sky * (-r2 / 120.).exp()
            });
        }
        let mut shown = vec![2000; w * h];
        model.apply(&mut shown);
        for y in 87..104 {
            for x in 116..133 {
                assert!(shown[y * w + x].abs_diff(2000) < 3);
            }
        }
    }

    #[test]
    fn repeated_sky_response_is_removed_without_changing_fixed_structure() {
        let width = 208;
        let height = 192;
        let field = |i: usize| {
            let x = i % width;
            let y = i / width;
            15.0 * ((x as f64 * 0.075).sin() + (y as f64 * 0.059).cos())
                + if (x / 17 + y / 19).is_multiple_of(2) {
                    11.
                } else {
                    0.
                }
        };
        let dust = |i: usize| {
            let x = (i % width) as f64 - 92.;
            let y = (i / width) as f64 - 96.;
            -0.16 * (-(x * x + y * y) / 450.).exp()
        };
        let fit = |injected: bool, variable: bool| {
            let mut model = SkyResidual::new(width, height).unwrap();
            for k in 0..24 {
                let sky = if variable {
                    [450., 610., 1190., 960., 890., 530., 820.][k % 7]
                } else {
                    700.
                };
                model.observe(sky, 1., if k < 10 { 1. } else { -1. }, |i| {
                    sky * dust(i) + if injected { field(i) } else { 0. }
                });
            }
            let mut pixels = vec![2000; width * height];
            model.apply(&mut pixels);
            pixels
        };
        let clean = fit(false, true);
        let injected = fit(true, true);
        assert_eq!(clean, injected);
        assert!(clean[96 * width + 92] > 2020);
        assert!(fit(true, false).iter().all(|&p| p == 2000));
    }
}
