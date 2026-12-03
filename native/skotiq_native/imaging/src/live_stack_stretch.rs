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

/// Parallel area-average downscale for f32 mono or interleaved RGB images.
fn downscale_f32_area(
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
                let inv_area = 1.0_f64 / ((sy1 - sy0) * (sx1 - sx0)) as f64;
                let dst_base = dx * ch;
                if ch == 1 {
                    let mut sum = 0.0_f64;
                    for sy in sy0..sy1 {
                        let row_off = sy * row_stride_src;
                        for sx in sx0..sx1 {
                            sum += data[row_off + sx] as f64;
                        }
                    }
                    dst_row[dst_base] = (sum * inv_area) as f32;
                } else {
                    let mut sum_r = 0.0_f64;
                    let mut sum_g = 0.0_f64;
                    let mut sum_b = 0.0_f64;
                    for sy in sy0..sy1 {
                        let row_off = sy * row_stride_src;
                        for sx in sx0..sx1 {
                            let idx = row_off + sx * 3;
                            sum_r += data[idx] as f64;
                            sum_g += data[idx + 1] as f64;
                            sum_b += data[idx + 2] as f64;
                        }
                    }
                    dst_row[dst_base] = (sum_r * inv_area) as f32;
                    dst_row[dst_base + 1] = (sum_g * inv_area) as f32;
                    dst_row[dst_base + 2] = (sum_b * inv_area) as f32;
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
        level: f64,
        gain: f64,
        noise: f64,
        highlight_span: f64,
    },
}

impl LiveStackChannelStretch {
    #[inline]
    fn apply(self, val: f64) -> u8 {
        let intensity = match self {
            Self::Linear { black, range } => (val - black) / range,
            Self::Sky {
                median,
                level,
                gain,
                highlight_span,
                ..
            } => {
                // The two rational curves meet at the measured sky with the
                // same slope. Darker residual sky has a soft toe; it needn't
                // set the gain for the faint structure above sky.
                let signal = (val - median) * gain;
                if signal <= 0.0 {
                    level + signal * level / (level - signal)
                } else if signal >= highlight_span {
                    1.0
                } else {
                    let room = 1.0 - level;
                    level + signal * room / (room * (1.0 - signal / highlight_span) + signal)
                }
            }
        };
        (intensity.clamp(0.0, 1.0) * 255.0).round() as u8
    }
}

/// Estimate the local diffuse light with a small Gaussian-weighted window.
/// Neighbors far from the local median (usually stars) have no weight. Keep
/// significant peaks and edges in the original pixel at full contrast.
fn smooth_preview_sample(
    data: &[f32],
    index: usize,
    stride: usize,
    channels: usize,
    noise: f64,
) -> f64 {
    let center = f64::from(data[index]);
    if noise <= 0.0 {
        return center;
    }
    let mut cross = [
        data[index],
        data[index - channels],
        data[index + channels],
        data[index - stride],
        data[index + stride],
    ];
    cross.sort_unstable_by(f32::total_cmp);
    let reference = f64::from(cross[2]);
    let cutoff = 3.0 * noise;
    if (center - reference).abs() >= 1.5 * cutoff {
        return center;
    }
    const WEIGHTS: [f64; 5] = [1.0, 4.0, 6.0, 4.0, 1.0];
    let top_left = index - 2 * (stride + channels);
    let (mut sum, mut weight) = (0.0, 0.0);
    for (y, wy) in WEIGHTS.iter().enumerate() {
        for (x, wx) in WEIGHTS.iter().enumerate() {
            let sample = f64::from(data[top_left + y * stride + x * channels]);
            if !sample.is_finite() {
                return center;
            }
            let distance = (sample - reference) / cutoff;
            let w = wx * wy * (1.0 - distance * distance).max(0.0);
            sum += w * sample;
            weight += w;
        }
    }
    if weight == 0.0 {
        return center;
    }
    let detail = center - sum / weight;
    let blend = (4.5 - detail.abs() / noise).clamp(0.0, 1.0);
    center - 0.86 * blend * detail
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
    let gain = (0.24 + 0.28 * progress) / sigma_eff;
    LiveStackChannelStretch::Sky {
        median,
        level: 0.14 + 0.06 * progress,
        // Native sky noise is measured on the running means, keeping the
        // appearance of diffuse features consistent at different zoom levels.
        gain,
        highlight_span: (max_val.max(65535.0) - median) * gain,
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
    let mut rgba = vec![0u8; rgba_len];
    // Correct the neighborhood before weighting it. A steep illumination
    // gradient otherwise looks like an edge and biases the smoothed sky.
    // Use strips with a two-pixel halo to bound full-resolution scratch space.
    const STRIP_ROWS: usize = 16;
    let w = pw as usize;
    let h = ph as usize;
    let channels = ch as usize;
    rgba.par_chunks_mut(4 * w * STRIP_ROWS.min(h))
        .enumerate()
        .for_each(|(strip_index, strip)| {
            let start = strip_index * STRIP_ROWS;
            let end = start + strip.len() / (4 * w);
            let top = start.saturating_sub(2);
            let bottom = (end + 2).min(h);
            let mut corrected = Vec::with_capacity((bottom - top) * row_stride);
            for y in top..bottom {
                let row = &preview_slice[y * row_stride..(y + 1) * row_stride];
                for (&nx, pixel) in xs.iter().zip(row.chunks_exact(channels)) {
                    for (&value, (sky, _)) in pixel.iter().zip(&stretches) {
                        corrected.push(if value.is_finite() && value > 0.0 {
                            (f64::from(value) - sky.variation(nx, ys[y])) as f32
                        } else {
                            f32::NAN
                        });
                    }
                }
            }
            for (dy, row) in strip.chunks_exact_mut(4 * w).enumerate() {
                let y = start + dy;
                for (x, dst) in row.as_chunks_mut::<4>().0.iter_mut().enumerate() {
                    let first = (y - top) * row_stride + x * channels;
                    for (c, (_, stretch)) in stretches.iter().enumerate() {
                        let index = first + c;
                        let value = corrected[index];
                        dst[c] = if !value.is_finite() {
                            0
                        } else if x >= 2 && x + 2 < w && y >= 2 && y + 2 < h {
                            stretch.apply(smooth_preview_sample(
                                &corrected,
                                index,
                                row_stride,
                                channels,
                                preview_noise[c],
                            ))
                        } else {
                            stretch.apply(f64::from(value))
                        };
                    }
                    if ch == 1 {
                        dst[1] = dst[0];
                        dst[2] = dst[0];
                    }
                    dst[3] = 255;
                }
            }
        });

    Ok(LiveStackPreview {
        width: pw,
        height: ph,
        channels: ch,
        rgba,
    })
}

#[cfg(test)]
mod tests;
