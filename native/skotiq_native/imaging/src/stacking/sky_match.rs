//! Match the changing sky of an exposure to the stack at the same celestial
//! coordinates. A persistent diffuse source cancels in this difference.
use super::{DetectedStar, PixelAccumulator};
use crate::background_extraction::{iterative_residual_fit, normalize_xy, Sample};
use crate::robust_stats::{median_and_sigma, median_in_place};
use rayon::prelude::*;

/// Fixed-aperture photometry, including a local sky annulus, at the same
/// registered stars. Fit a single throughput for all colors. Too few stellar
/// witnesses, clipping, or disagreement leave the exposure at unity.
pub(super) fn throughput(
    stars: &[DetectedStar],
    aligned: &[f64],
    stack: &[PixelAccumulator],
    width: usize,
    height: usize,
    channels: usize,
) -> f64 {
    let mut ratios = Vec::new();
    for star in stars.iter().take(200) {
        let (cx, cy) = (star.x.round() as isize, star.y.round() as isize);
        let aperture = (star.hfr * 3.5).ceil().clamp(6.0, 18.0) as isize;
        let outer = aperture + 6;
        if cx < outer || cy < outer || cx + outer >= width as isize || cy + outer >= height as isize
        {
            continue;
        }
        let mut sky = [Vec::new(), Vec::new()];
        let mut sums = [0.0; 2];
        let mut n = 0;
        let mut usable = true;
        'patch: for dy in -outer..=outer {
            for dx in -outer..=outer {
                let r2 = dx * dx + dy * dy;
                if r2 > outer * outer || (r2 > aperture * aperture && r2 < (aperture + 3).pow(2)) {
                    continue;
                }
                let i = ((cy + dy) as usize * width + (cx + dx) as usize) * channels;
                let mut values = [0.0; 2];
                for ch in 0..channels {
                    let acc = &stack[i + ch];
                    let incoming = aligned[i + ch];
                    if acc.count == 0 || !incoming.is_finite() {
                        usable = false;
                        break 'patch;
                    }
                    let reference = acc.mean;
                    if incoming > 55000.0 || reference > 55000.0 {
                        usable = false;
                        break 'patch;
                    }
                    values[0] += reference;
                    values[1] += incoming;
                }
                if r2 <= aperture * aperture {
                    n += 1;
                    for k in 0..2 {
                        sums[k] += values[k];
                    }
                } else {
                    for k in 0..2 {
                        sky[k].push(values[k]);
                    }
                }
            }
        }
        if usable {
            for k in 0..2 {
                sums[k] -= n as f64 * median_in_place(&mut sky[k]);
            }
            if sums[0] > 0.0 && sums[1] > 0.0 {
                ratios.push(sums[1] / sums[0]);
            }
        }
    }
    if ratios.len() < 8 {
        return 1.0;
    }
    let (ratio, scatter) = median_and_sigma(&mut ratios);
    // Wide enough for a stack that mixes exposure lengths, such as 3 s and
    // 30 s subs; the scatter test below still refuses disagreeing stars.
    if (0.01..=100.0).contains(&ratio)
        && scatter < 0.3 * ratio
        && (1.0 - ratio).abs() > (3.0 * scatter / (ratios.len() as f64).sqrt()).max(0.02)
    {
        ratio
    } else {
        1.0
    }
}

/// Estimate detector noise before interpolation: a neighboring-pixel
/// difference cancels the sky signal even on an extended target.
pub(super) fn detector_noise(frame: &[f64], width: usize, height: usize, channels: usize) -> f64 {
    if width < 2 || height < 2 {
        return 0.0;
    }
    let mut differences = Vec::new();
    for y in (0..height).step_by(height.div_ceil(64)) {
        for x in (0..width - 1).step_by(width.div_ceil(64)) {
            let i = (y * width + x) * channels;
            let d = frame[i] - frame[i + channels];
            if d.is_finite() {
                differences.push(d);
            }
        }
    }
    if differences.len() < 64 {
        return 0.0;
    }
    median_and_sigma(&mut differences).1 / std::f64::consts::SQRT_2
}

pub(super) fn match_sky(
    aligned: &mut [f64],
    stack: &[PixelAccumulator],
    width: usize,
    height: usize,
    channels: usize,
    throughput: f64,
) -> [f64; 3] {
    let mut coefficients = [[0.0; 6]; 3];
    let mut noise = [0.0; 3];
    let x_step = width.div_ceil(48).max(16);
    let y_step = height.div_ceil(48).max(16);
    for ch in 0..channels {
        let mut samples = Vec::new();
        let mut individual = Vec::new();
        for y0 in (0..height).step_by(y_step) {
            for x0 in (0..width).step_by(x_step) {
                let mut points = Vec::new();
                for iy in 0..5 {
                    for ix in 0..5 {
                        let x = x0 + (2 * ix + 1) * x_step / 10;
                        let y = y0 + (2 * iy + 1) * y_step / 10;
                        if x >= width || y >= height {
                            continue;
                        }
                        let i = (y * width + x) * channels + ch;
                        let acc = &stack[i];
                        if acc.count == 0 {
                            continue;
                        }
                        let value = aligned[i] / throughput - acc.mean;
                        if value.is_finite() {
                            individual.push(Sample {
                                x: x as f64,
                                y: y as f64,
                                value,
                            });
                            points.push(value);
                        }
                    }
                }
                if points.len() >= 16 {
                    points.sort_unstable_by(f64::total_cmp);
                    let trimmed = &points[1..points.len() - 1];
                    samples.push(Sample {
                        x: (x0 + x_step / 2) as f64,
                        y: (y0 + y_step / 2) as f64,
                        value: trimmed.iter().sum::<f64>() / trimmed.len() as f64,
                    });
                }
            }
        }
        if samples.len() < 64 {
            continue;
        }
        let Ok(fit) = iterative_residual_fit(&mut samples, width, height, 2, 6, 3.5, 3.5, ch)
        else {
            continue;
        };
        let c: [f64; 6] = fit.try_into().expect("six quadratic coefficients");
        let mut residuals: Vec<f64> = individual
            .iter()
            .map(|s| {
                let (x, y) = normalize_xy(s.x, s.y, width as u32, height as u32);
                s.value - (c[0] + y * (c[2] + y * c[5]) + x * (c[1] + y * c[4] + x * c[3]))
            })
            .collect();
        noise[ch] = median_and_sigma(&mut residuals).1;
        // Avoid changing a constant sky for an insignificant fit to noise.
        if c.iter()
            .any(|v| v.abs() > (5.0 * noise[ch] / (samples.len() as f64).sqrt()).max(1.0))
        {
            coefficients[ch] = c;
        }
    }

    if throughput != 1.0 || coefficients.iter().flatten().any(|v| *v != 0.0) {
        aligned
            .par_chunks_mut(width * channels)
            .enumerate()
            .for_each(|(y, row)| {
                let (_, y) = normalize_xy(0.0, y as f64, width as u32, height as u32);
                for ch in 0..channels {
                    let c = coefficients[ch];
                    let constant = c[0] + y * (c[2] + y * c[5]);
                    let linear = c[1] + y * c[4];
                    for (x, sample) in row[ch..].iter_mut().step_by(channels).enumerate() {
                        let (x, _) = normalize_xy(x as f64, 0.0, width as u32, height as u32);
                        *sample = *sample / throughput - (constant + x * (linear + x * c[3]));
                    }
                }
            });
    }
    noise
}
