//! A display-only sky surface. A quadratic describes a tilt and broad
//! vignetting, with too few degrees of freedom to follow small objects or dust.
use crate::background_extraction::{iterative_residual_fit, normalize_xy, Sample};
use crate::robust_stats::{median_and_sigma, median_in_place};

#[derive(Clone, Copy, Default)]
pub(super) struct SkySurface([f64; 6]);

impl SkySurface {
    /// The nonconstant terms of a degree-2 fit in `poly_terms` order. Keeping
    /// the constant leaves the sky on the stack's original intensity scale.
    pub(super) fn variation(self, nx: f64, ny: f64) -> f64 {
        let [_, x, y, xx, xy, yy] = self.0;
        nx * (x + nx * xx + ny * xy) + ny * (y + ny * yy)
    }
}

/// Fit alternating cells; judge the improvement on the other half. A flat
/// field, insufficient coverage or a field poorly described by a broad surface
/// keeps its original sky. The bounded lattice is independent of sensor size.
pub(super) fn fit_sky(
    data: &[f32],
    width: usize,
    height: usize,
    channels: usize,
    channel: usize,
) -> Option<SkySurface> {
    const GRID: usize = 16;
    const BOX: usize = 7;
    if width.min(height) < GRID * BOX {
        return None;
    }
    let mut fit = Vec::with_capacity(GRID * GRID / 2);
    let mut check = Vec::with_capacity(GRID * GRID / 2);
    let cell_width = width as f64 / GRID as f64;
    let cell_height = height as f64 / GRID as f64;
    let center = (BOX / 2) as f64;
    let patch_steps = (2 * BOX) as f64;
    for gy in 0..GRID {
        for gx in 0..GRID {
            let mut patch = [0.0; BOX * BOX];
            let mut n = 0;
            // A patch centered in the cell, spread over half its width. The
            // median rejects stars and hot pixels; a mostly empty patch has
            // no measured sky and must not steer the surface.
            let cx = (gx as f64 + 0.5) * cell_width - 0.5;
            let cy = (gy as f64 + 0.5) * cell_height - 0.5;
            for j in 0..BOX {
                let y = (cy + (j as f64 - center) * cell_height / patch_steps).round() as usize;
                for i in 0..BOX {
                    let x = (cx + (i as f64 - center) * cell_width / patch_steps).round() as usize;
                    let v = data[(y * width + x) * channels + channel];
                    if v.is_finite() && v > 0.0 {
                        patch[n] = v as f64;
                        n += 1;
                    }
                }
            }
            if n > BOX * BOX / 2 {
                let samples = if (gx + gy) % 2 == 0 {
                    &mut fit
                } else {
                    &mut check
                };
                samples.push(Sample {
                    x: cx,
                    y: cy,
                    value: median_in_place(&mut patch[..n]),
                });
            }
        }
    }
    // Require sky over most of the grid so a partial frame does not ask the
    // polynomial to extrapolate a background through unobserved sky.
    let min_cells = GRID * GRID / 3;
    if fit.len() < min_cells || check.len() < min_cells {
        return None;
    }
    let coeffs = iterative_residual_fit(&mut fit, width, height, 2, 6, 3.0, 2.0, channel).ok()?;
    if fit.len() < GRID * GRID / 4 {
        return None;
    }
    let surface = SkySurface(coeffs.try_into().ok()?);
    let mut raw: Vec<_> = check.iter().map(|s| s.value).collect();
    let mut corrected: Vec<_> = check
        .iter()
        .map(|s| {
            let (nx, ny) = normalize_xy(s.x, s.y, width as u32, height as u32);
            s.value - surface.variation(nx, ny)
        })
        .collect();
    let (_, before) = median_and_sigma(&mut raw);
    let (_, after) = median_and_sigma(&mut corrected);
    (after < before * 0.5).then_some(surface)
}
