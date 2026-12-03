//! A display-only sky model. A quadratic handles tilt and broad vignetting.
//! A smooth residual is used only when supported by independent sky samples.
mod residual;

use self::residual::ResidualGrid;
use crate::background_extraction::{iterative_residual_fit, normalize_xy, Sample};
use crate::robust_stats::{median_and_sigma, median_in_place};

#[derive(Default)]
pub(super) struct SkySurface {
    quadratic: [f64; 6],
    residual: Option<ResidualGrid>,
}

impl SkySurface {
    pub(super) fn variation(&self, x: f64, y: f64) -> f64 {
        let [_, dx, dy, xx, xy, yy] = self.quadratic;
        x * (dx + x * xx + y * xy)
            + y * (dy + y * yy)
            + self.residual.as_ref().map_or(0.0, |grid| grid.at(x, y))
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
    const MAX_BOX: usize = 13;
    if width.min(height) < GRID * 7 {
        return None;
    }
    let mut fit = Vec::with_capacity(GRID * GRID / 2);
    let mut check = Vec::with_capacity(GRID * GRID / 2);
    let cell_width = width as f64 / GRID as f64;
    let cell_height = height as f64 / GRID as f64;
    let box_side = if width.min(height) >= 2 * MAX_BOX * GRID {
        MAX_BOX
    } else {
        7
    };
    let center = (box_side / 2) as f64;
    let patch_steps = (2 * box_side) as f64;
    for gy in 0..GRID {
        for gx in 0..GRID {
            let mut patch = [0.0; MAX_BOX * MAX_BOX];
            let mut n = 0;
            // A patch centered in the cell, spread over half its width. The
            // median rejects stars and hot pixels; a mostly empty patch has
            // no measured sky and must not steer the surface.
            let cx = ((gx as f64 + 0.5) * cell_width - 0.5).round();
            let cy = ((gy as f64 + 0.5) * cell_height - 0.5).round();
            // A framed galaxy and its diffuse outskirts are poor sky samples.
            let (nx, ny) = normalize_xy(cx, cy, width as u32, height as u32);
            if nx * nx + ny * ny < 0.42 * 0.42 {
                continue;
            }
            for j in 0..box_side {
                let y = (cy + ((j as f64 - center) * cell_height / patch_steps).round()) as usize;
                for i in 0..box_side {
                    let x =
                        (cx + ((i as f64 - center) * cell_width / patch_steps).round()) as usize;
                    let v = data[(y * width + x) * channels + channel];
                    if v.is_finite() && v > 0.0 {
                        patch[n] = v as f64;
                        n += 1;
                    }
                }
            }
            if n > box_side * box_side / 2 {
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
    let min_cells = GRID * GRID / 4;
    if fit.len() < min_cells || check.len() < min_cells {
        return None;
    }

    let scatter = |surface: &SkySurface| {
        let mut residuals: Vec<_> = check
            .iter()
            .map(|s| {
                let (nx, ny) = normalize_xy(s.x, s.y, width as u32, height as u32);
                s.value - surface.variation(nx, ny)
            })
            .collect();
        median_and_sigma(&mut residuals).1
    };

    let raw_error = scatter(&SkySurface::default());
    let mut clean = fit.clone();
    let coefficients =
        iterative_residual_fit(&mut clean, width, height, 2, 6, 3.0, 2.0, channel).ok()?;
    if clean.len() < min_cells {
        return None;
    }
    let mut model = SkySurface {
        quadratic: coefficients.try_into().ok()?,
        residual: None,
    };
    let quadratic_error = scatter(&model);
    if quadratic_error >= 0.5 * raw_error {
        return None;
    }

    // Retain the peripheral samples here: a non-parabolic corner can be an
    // outlier to the quadratic yet be corroborated by neighboring sky cells.
    if quadratic_error > 0.025 * raw_error {
        let knots: Vec<_> = fit
            .iter()
            .map(|s| {
                let (x, y) = normalize_xy(s.x, s.y, width as u32, height as u32);
                (x, y, s.value - model.quadratic[0] - model.variation(x, y))
            })
            .collect();
        model.residual = ResidualGrid::fit(&knots);
        if scatter(&model) >= 0.7 * quadratic_error {
            model.residual = None;
        }
    }
    Some(model)
}
