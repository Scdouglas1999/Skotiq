//! The live stack's display transfer removes a supported broad sky gradient
//! and stretches contrast around the measured sky level, independently per
//! channel. The running means stay linear.

mod sky;

use crate::background_extraction::normalize_xy;
use crate::robust_stats::percentile_lower_rank;
use rayon::prelude::*;
use sky::{fit_sky, SkySurface};

/// An 8-bit RGBA preview of a live stack.
#[derive(Debug, Clone, PartialEq)]
pub struct LiveStackPreview {
    pub width: u32,
    pub height: u32,
    /// 1 or 3: the channels the stack had.
    pub channels: u32,
    pub rgba: Vec<u8>,
}

/// Remove only the broad illumination model validated on held-out sky patches.
/// Each selected filter has its own illumination and sky offset.
pub(crate) fn flatten_color_sky(data: &mut [f32], width: usize, height: usize) {
    let Some(surface) = fit_sky(data, width, height, 1, 0) else {
        return;
    };
    data.par_chunks_mut(width).enumerate().for_each(|(y, row)| {
        for (x, value) in row.iter_mut().enumerate() {
            let (nx, ny) = normalize_xy(x as f64, y as f64, width as u32, height as u32);
            *value -= surface.variation(nx, ny) as f32;
        }
    });
}

/// Parallel area-average downscale for f32 mono or interleaved RGB images.
pub(crate) fn downscale_f32_area(
    width: u32,
    height: u32,
    channels: u32,
    data: &[f32],
    max_dimension: u32,
) -> (u32, u32, Vec<f32>) {
    let ch = if channels == 3 { 3usize } else { 1usize };
    let src_w = width as usize;
    let src_h = height as usize;
    let expected = src_w.checked_mul(src_h).and_then(|p| p.checked_mul(ch));
    if src_w == 0 || src_h == 0 || expected.is_none_or(|n| data.len() < n) {
        return (width, height, data.to_vec());
    }
    let max_dim = max_dimension as usize;
    if max_dim == 0 || src_w.max(src_h) <= max_dim {
        return (width, height, data.to_vec());
    }

    let (dst_w, dst_h) = if src_w >= src_h {
        let dw = max_dim.max(1);
        let dh = ((src_h as u64 * dw as u64) / src_w as u64).max(1) as usize;
        (dw, dh)
    } else {
        let dh = max_dim.max(1);
        let dw = ((src_w as u64 * dh as u64) / src_h as u64).max(1) as usize;
        (dw, dh)
    };

    let mut out = vec![0.0_f32; dst_w * dst_h * ch];
    let row_stride_dst = dst_w * ch;
    let row_stride_src = src_w * ch;

    out.par_chunks_exact_mut(row_stride_dst)
        .enumerate()
        .for_each(|(dy, dst_row)| {
            let sy0 = (dy * src_h) / dst_h;
            let sy1 = (((dy + 1) * src_h) / dst_h).max(sy0 + 1).min(src_h);
            for dx in 0..dst_w {
                let sx0 = (dx * src_w) / dst_w;
                let sx1 = (((dx + 1) * src_w) / dst_w).max(sx0 + 1).min(src_w);
                let mut sum = [0.0_f64; 3];
                let mut count = 0;
                for sy in sy0..sy1 {
                    let row = &data[sy * row_stride_src..(sy + 1) * row_stride_src];
                    for pixel in row[sx0 * ch..sx1 * ch].chunks_exact(ch) {
                        if pixel.iter().all(|v| v.is_finite()) {
                            for c in 0..ch {
                                sum[c] += f64::from(pixel[c]);
                            }
                            count += 1;
                        }
                    }
                }
                // A partial reference-field bin uses its measured samples. A
                // completely uncovered bin retains NaN through the stretch.
                let inv_area = 1.0 / f64::from(count);
                for c in 0..ch {
                    dst_row[dx * ch + c] = (sum[c] * inv_area) as f32;
                }
            }
        });

    (dst_w as u32, dst_h as u32, out)
}

#[derive(Debug, Clone, Copy)]
enum LiveStackChannelStretch {
    Linear {
        black: f64,
        range: f64,
    },
    Sky {
        median: f64,
        scale: f64,
        white: f64,
        noise: f64,
    },
}

impl LiveStackChannelStretch {
    #[inline]
    fn apply(self, val: f64) -> u8 {
        let tone = match self {
            Self::Linear { black, range } => 255.0 * (val - black) / range,
            Self::Sky {
                median,
                scale,
                white,
                ..
            } => {
                let z = (val - median) / scale;
                // Match slope on each side of the sky. A concave asinh curve
                // keeps faint midtones from acquiring more contrast than the sky.
                const SKY: f64 = 29.0;
                const TOE: f64 = 16.0;
                const SLOPE: f64 = 27.0;
                const SOFTNESS: f64 = 2.3;
                if z <= 0.0 {
                    TOE + (SKY - TOE) / (1.0 - z * SLOPE / (SKY - TOE))
                } else if val >= white {
                    255.0
                } else {
                    let bright = SKY + SLOPE * SOFTNESS * (z / SOFTNESS).asinh();
                    if bright <= 195.0 {
                        bright
                    } else {
                        195.0 - 60.0 * (-(bright - 195.0) / 60.0).exp_m1()
                    }
                }
            }
        };
        tone.round().clamp(0.0, 255.0) as u8
    }
}

const WAVELET_SCALES: [usize; 3] = [1, 2, 4];

/// Measure registered noise at display resolution. Demosaicing, registration
/// and area binning all change the relationship between adjacent samples.
fn measure_band_noise(
    data: &[f32],
    width: usize,
    height: usize,
    channels: usize,
    channel: usize,
    noise: f64,
) -> Result<[f64; 3], String> {
    use crate::recipe::{ops::denoise::low_pass, OpContext};
    let fallback = [0.891, 0.201, 0.086].map(|coefficient| coefficient * noise);
    const SIDE: usize = 48;
    const MARGIN: usize = 14; // complete support of three B3-spline bands
    if width < SIDE || height < SIDE || noise <= 0.0 {
        return Ok(fallback);
    }
    // Pack disjoint patches in one buffer. Only their independent interiors
    // contribute, so the filter never measures a seam between samples.
    let mut patches = Vec::with_capacity(25 * SIDE * SIDE);
    for gy in 0..5 {
        for gx in 0..5 {
            let x = (2 * gx + 1) * (width - SIDE) / 10;
            let y = (2 * gy + 1) * (height - SIDE) / 10;
            for py in y..y + SIDE {
                for px in x..x + SIDE {
                    let v = data[(py * width + px) * channels + channel];
                    patches.push(if v > 0.0 { f64::from(v) } else { f64::NAN });
                }
            }
        }
    }
    let ctx = OpContext::default();
    let mut sigmas = fallback;
    for (band, spacing) in WAVELET_SCALES.into_iter().enumerate() {
        let low = low_pass(&patches, SIDE, patches.len() / SIDE, spacing, &ctx)
            .map_err(|e| e.to_string())?;
        let mut details = Vec::new();
        for (j, (&high, &smooth)) in patches.iter().zip(&low).enumerate() {
            let inset = MARGIN..SIDE - MARGIN;
            if inset.contains(&(j % SIDE)) && inset.contains(&(j / SIDE % SIDE)) {
                let detail = high - smooth;
                if detail.is_finite() {
                    details.push(detail);
                }
            }
        }
        if details.len() >= 64 {
            let sigma = crate::robust_stats::median_and_sigma(&mut details).1;
            if sigma > 0.0 {
                sigmas[band] = sigma;
            }
        }
        patches = low;
    }
    Ok(sigmas)
}

/// Suppress low-significance detail at three preview scales. Strong detail
/// retains its measured value. NaNs around gaps leave the valid source pixel
/// intact; the display still draws missing samples black.
fn denoise_strip(
    plane: &[f64],
    width: usize,
    height: usize,
    noise: f64,
    bands: [f64; 3],
) -> Result<Vec<f64>, String> {
    use crate::recipe::{ops::denoise::low_pass, OpContext};
    let mut out = plane.to_vec();
    if noise <= 0.0 {
        return Ok(out);
    }
    // An isolated cold sample can survive soft thresholding as a high-SNR
    // feature. Require seven brighter neighbors before treating it as an
    // impulse; a narrow resolved dark lane has neighbors along its length.
    for y in 1..height.saturating_sub(1) {
        for x in 1..width.saturating_sub(1) {
            let i = y * width + x;
            let v = plane[i];
            let limit = v + 2.5 * noise;
            if !v.is_finite()
                || (plane[i - 1] <= limit && plane[i + 1] <= limit)
                || (plane[i - width] <= limit && plane[i + width] <= limit)
            {
                continue;
            }
            let mut neighbors = [
                plane[i - width - 1],
                plane[i - width],
                plane[i - width + 1],
                plane[i - 1],
                plane[i + 1],
                plane[i + width - 1],
                plane[i + width],
                plane[i + width + 1],
            ];
            if neighbors.iter().any(|n| !n.is_finite()) {
                continue;
            }
            let low = *neighbors.select_nth_unstable_by(1, f64::total_cmp).1;
            let t = ((low - limit) / (2.0 * noise)).clamp(0.0, 1.0);
            out[i] += (low - v) * t * t * (3.0 - 2.0 * t);
        }
    }
    let mut current = out.clone();
    let ctx = OpContext::default();
    for ((spacing, sigma), strength) in WAVELET_SCALES
        .into_iter()
        .zip(bands)
        .zip([0.85, 0.68, 0.35])
    {
        let low = low_pass(&current, width, height, spacing, &ctx).map_err(|e| e.to_string())?;
        for ((value, &high), &smooth) in out.iter_mut().zip(&current).zip(&low) {
            let detail = high - smooth;
            let significance = detail.abs() / sigma;
            if detail.is_finite() && significance < 12.0 {
                // Smoothly taper the subtraction to zero for strong detail.
                let taper = (12.0 - significance).min(1.0);
                *value -= detail * strength * taper / (1.0 + (significance / 3.0).powi(2));
            }
        }
        current = low;
    }
    Ok(out)
}

/// A display stretch can make a one-pixel depression in a bright
/// region look like a hole. Bound only its displayed contrast. A thin dark
/// lane has at least two other low samples and keeps its original contrast.
fn soften_isolated_shadow(tones: &[u8], width: usize, i: usize) -> u8 {
    let value = tones[i];
    let limit = value.saturating_add(3);
    if value == 0 || (tones[i - 1] <= limit && tones[i + 1] <= limit) {
        return value;
    }
    let mut neighbors = [
        tones[i - width - 1],
        tones[i - width],
        tones[i - width + 1],
        tones[i - 1],
        tones[i + 1],
        tones[i + width - 1],
        tones[i + width],
        tones[i + width + 1],
    ];
    if neighbors.contains(&0) {
        return value;
    }
    neighbors.sort_unstable();
    let gap = neighbors[1].saturating_sub(value);
    if gap <= 3 {
        return value;
    }
    let median_gap = f64::from(neighbors[3] - value);
    let weight = (f64::from(gap - 3) / 15.0).min(1.0);
    let lift = (0.68 * median_gap).min(1.65 * f64::from(gap)) * weight;
    value + lift.round() as u8
}

/// Compute progressive EAA live-stack stretch parameters for one channel from
/// native full-resolution floating-point pixels.
fn compute_live_stack_channel_stretch(
    data: &[f32],
    width: usize,
    height: usize,
    channels: usize,
    channel_idx: usize,
    stacked_frame_count: u32,
    sky: &SkySurface,
) -> LiveStackChannelStretch {
    // Use the same full-precision normal scale for sky and neighbor differences.
    const MAD_TO_SIGMA: f64 = 1.482602218505602;
    const DIFF_TO_SIGMA: f64 = MAD_TO_SIGMA / std::f64::consts::SQRT_2;
    const SAMPLE_BUDGET: usize = 131_072;

    let pixel_count = width * height;
    let stride = (pixel_count / SAMPLE_BUDGET).max(1);
    let mut samples = Vec::with_capacity((pixel_count / stride) + 1);
    let mut p = 0usize;
    while p < pixel_count {
        let v = data[p * channels + channel_idx] as f64;
        if v.is_finite() && v > 0.0 {
            let (nx, ny) = normalize_xy(
                (p % width) as f64,
                (p / width) as f64,
                width as u32,
                height as u32,
            );
            samples.push(v - sky.variation(nx, ny));
        }
        p += stride;
    }
    if samples.is_empty() {
        return LiveStackChannelStretch::Linear {
            black: 0.0,
            range: 65535.0,
        };
    }

    samples.sort_unstable_by(f64::total_cmp);
    let median = percentile_lower_rank(&samples, 0.5);
    let max_val = *samples.last().unwrap_or(&65535.0);

    let mut deviations: Vec<f64> = samples.iter().map(|&v| (v - median).abs()).collect();
    deviations.sort_unstable_by(f64::total_cmp);
    let sigma_global = percentile_lower_rank(&deviations, 0.5) * MAD_TO_SIGMA;

    let pair_dx = if width >= 4 { 2usize } else { 1usize };
    let usable_w = width.saturating_sub(pair_dx);
    let sky_ceiling = median + 3.0 * sigma_global.max(1.0);
    let mut sigma_local = 0.0_f64;
    if usable_w > 0 {
        let row_step = (((height * usable_w) / SAMPLE_BUDGET) as f64)
            .sqrt()
            .floor() as usize;
        let step = row_step.max(1);
        let mut diffs = Vec::with_capacity(SAMPLE_BUDGET.min(pixel_count));
        let mut y = 0usize;
        while y < height {
            let row_base = y * width;
            let mut x = 0usize;
            while x < usable_w {
                let a = data[(row_base + x) * channels + channel_idx] as f64;
                let b = data[(row_base + x + pair_dx) * channels + channel_idx] as f64;
                let (nx, ny) = normalize_xy(x as f64, y as f64, width as u32, height as u32);
                let ceiling = sky_ceiling + sky.variation(nx, ny);
                if a > 0.0 && b > 0.0 && a <= ceiling && b <= ceiling {
                    diffs.push((b - a).abs());
                }
                x += step;
            }
            y += step;
        }
        if diffs.len() >= 64 {
            diffs.sort_unstable_by(f64::total_cmp);
            sigma_local = percentile_lower_rank(&diffs, 0.5) * DIFF_TO_SIGMA;
        }
    }

    let sigma_eff = if sigma_local > 1e-5 {
        sigma_local
    } else {
        sigma_global
    };

    if sigma_eff <= 1e-6 {
        let min_val = samples[0];
        let range = (max_val - min_val).max(1.0);
        return LiveStackChannelStretch::Linear {
            black: min_val,
            range,
        };
    }

    let progress = 1.0 - 1.0 / (stacked_frame_count.max(1) as f64).sqrt();
    LiveStackChannelStretch::Sky {
        median,
        scale: sigma_eff.max(0.65 * sigma_global) * (1.35 - 0.53 * progress),
        white: max_val.max(65535.0),
        noise: sigma_eff,
    }
}

/// Render a progressive, noise-adaptive RGBA8 preview from un-quantized `f32`
/// running means (measuring native local sky noise *before* downscaling).
pub fn render_preview(
    width: u32,
    height: u32,
    channels: u32,
    data: &[f32],
    stacked_frame_count: u32,
    max_dimension: u32,
) -> Result<LiveStackPreview, String> {
    let ch = if channels == 3 { 3u32 } else { 1u32 };
    let expected = (width as usize)
        .checked_mul(height as usize)
        .and_then(|p| p.checked_mul(ch as usize))
        .ok_or_else(|| {
            format!(
                "Invalid image dimensions (overflow): {}x{}x{}",
                width, height, ch
            )
        })?;
    if width == 0 || height == 0 || data.len() < expected {
        return Err(format!(
            "Invalid image dimensions or buffer length: {}x{}x{} (got {} samples)",
            width,
            height,
            ch,
            data.len()
        ));
    }

    let native_slice = &data[..expected];
    let w_usize = width as usize;
    let h_usize = height as usize;

    let stretches: Vec<_> = (0..ch as usize)
        .map(|c| {
            let sky = fit_sky(native_slice, w_usize, h_usize, ch as usize, c).unwrap_or_default();
            let stretch = compute_live_stack_channel_stretch(
                native_slice,
                w_usize,
                h_usize,
                ch as usize,
                c,
                stacked_frame_count,
                &sky,
            );
            (sky, stretch)
        })
        .collect();

    let (pw, ph, scaled_owned);
    let preview_slice: &[f32] = if max_dimension > 0 && width.max(height) > max_dimension {
        let (dw, dh, buf) = downscale_f32_area(width, height, ch, native_slice, max_dimension);
        pw = dw;
        ph = dh;
        scaled_owned = buf;
        &scaled_owned
    } else {
        pw = width;
        ph = height;
        native_slice
    };

    let rgba_len = (pw as usize)
        .checked_mul(ph as usize)
        .and_then(|p| p.checked_mul(4))
        .ok_or_else(|| format!("Preview dimensions overflow RGBA buffer: {}x{}", pw, ph))?;
    let bin_area = (w_usize as f64 / pw as f64) * (h_usize as f64 / ph as f64);
    let preview_noise: Vec<_> = stretches
        .iter()
        .map(|(_, stretch)| match stretch {
            LiveStackChannelStretch::Sky { noise, .. } => noise / bin_area.sqrt(),
            LiveStackChannelStretch::Linear { .. } => 0.0,
        })
        .collect();
    let row_stride = pw as usize * ch as usize;
    // Evaluate illumination at each source bin's center. Mapping the first
    // and last preview pixels to the sensor edges leaves a false bright rim.
    let bin_coordinates = |native: u32, preview: u32| -> Vec<f64> {
        (0..u64::from(preview))
            .map(|i| {
                let first = i * u64::from(native) / u64::from(preview);
                let end = (i + 1) * u64::from(native) / u64::from(preview);
                if native > 1 {
                    (first + end - 1) as f64 / f64::from(native - 1) - 1.0
                } else {
                    0.0
                }
            })
            .collect()
    };
    let xs = bin_coordinates(width, pw);
    let ys = bin_coordinates(height, ph);
    // Each strip includes the complete support of all three wavelet scales.
    // Process RGB planes in turn to bound scratch space at native resolution.
    const STRIP_ROWS: usize = 128;
    const HALO: usize = 2 + 2 * (1 + 2 + 4);
    let w = pw as usize;
    let h = ph as usize;
    let channels = ch as usize;
    let band_noise = preview_noise
        .iter()
        .enumerate()
        .map(|(c, &noise)| measure_band_noise(preview_slice, w, h, channels, c, noise))
        .collect::<Result<Vec<_>, _>>()?;
    let mut rgba = vec![255u8; rgba_len];
    rgba.par_chunks_mut(4 * w * STRIP_ROWS.min(h))
        .enumerate()
        .try_for_each(|(strip_index, strip)| -> Result<(), String> {
            let start = strip_index * STRIP_ROWS;
            let end = start + strip.len() / (4 * w);
            let top = start.saturating_sub(HALO);
            let bottom = (end + HALO).min(h);
            for (c, (sky, stretch)) in stretches.iter().enumerate() {
                let mut plane = Vec::with_capacity((bottom - top) * w);
                for y in top..bottom {
                    let row = &preview_slice[y * row_stride..(y + 1) * row_stride];
                    for (&nx, pixel) in xs.iter().zip(row.chunks_exact(channels)) {
                        let value = pixel[c];
                        plane.push(if value.is_finite() && value > 0.0 {
                            f64::from(value) - sky.variation(nx, ys[y])
                        } else {
                            f64::NAN
                        });
                    }
                }
                let smoothed = denoise_strip(&plane, w, bottom - top, preview_noise[c], band_noise[c])?;
                let tones: Vec<u8> = smoothed.iter().zip(&plane).map(|(&value, &original)| {
                    if matches!(stretch, LiveStackChannelStretch::Sky { white, .. } if original >= *white) {
                        255
                    } else if value.is_finite() {
                        stretch.apply(value)
                    } else {
                        0
                    }
                }).collect();
                let adaptive = matches!(stretch, LiveStackChannelStretch::Sky { .. });
                for (j, dst) in strip.as_chunks_mut::<4>().0.iter_mut().enumerate() {
                    let i = (start - top) * w + j;
                    let x = j % w;
                    let byte = if adaptive && x > 0 && x + 1 < w && i >= w && i + w < tones.len() {
                        soften_isolated_shadow(&tones, w, i)
                    } else {
                        tones[i]
                    };
                    if channels == 1 {
                        dst[..3].fill(byte);
                    } else {
                        dst[c] = byte;
                    }
                }
            }
            Ok(())
        })?;

    Ok(LiveStackPreview {
        width: pw,
        height: ph,
        channels: ch,
        rgba,
    })
}

#[cfg(test)]
mod tests;
