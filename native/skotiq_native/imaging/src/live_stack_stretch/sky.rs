//! Estimate the display background from robust sky patches. Independent
//! patches determine how much curvature the measurements support.
use crate::background_extraction::{
    eval_poly, iterative_residual_fit, normalize_xy, poly_terms, Sample,
};
use crate::robust_stats::{median_and_sigma, median_in_place};

const SIDE: usize = 65;
#[derive(Default)]
pub(super) struct SkySurface {
    grid: Option<Box<[[f32; SIDE]; SIDE]>>,
}

impl SkySurface {
    pub(super) fn variation(&self, x: f64, y: f64) -> f64 {
        let Some(grid) = &self.grid else {
            return 0.0;
        };
        let coord = |v: f64| {
            let at = ((v + 1.0) * (0.5 * (SIDE - 1) as f64)).clamp(0.0, (SIDE - 1) as f64);
            let i = (at as usize).min(SIDE - 2);
            (i, at - i as f64)
        };
        let (ix, fx) = coord(x);
        let (iy, fy) = coord(y);
        let along =
            |row: &[f32; SIDE]| f64::from(row[ix]) * (1.0 - fx) + f64::from(row[ix + 1]) * fx;
        (1.0 - fy) * along(&grid[iy]) + fy * along(&grid[iy + 1])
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
    let grid = (width.min(height) / 20).clamp(16, 36);
    const MAX_BOX: usize = 13;
    if width.min(height) < grid * 7 {
        return None;
    }
    let mut fit = Vec::with_capacity(grid * grid / 2);
    let mut check = Vec::with_capacity(grid * grid / 2);
    let cell_width = width as f64 / grid as f64;
    let cell_height = height as f64 / grid as f64;
    let box_side = if width.min(height) >= 2 * MAX_BOX * grid {
        MAX_BOX
    } else {
        7
    };
    let center = (box_side / 2) as f64;
    let patch_steps = (2 * box_side) as f64;
    for gy in 0..grid {
        for gx in 0..grid {
            let mut patch = [0.0; MAX_BOX * MAX_BOX];
            let mut n = 0;
            // A patch centered in the cell, spread over half its width. The
            // median rejects stars and hot pixels; a mostly empty patch has
            // no measured sky and must not steer the surface.
            let cx = ((gx as f64 + 0.5) * cell_width - 0.5).round();
            let cy = ((gy as f64 + 0.5) * cell_height - 0.5).round();
            // A framed galaxy and its diffuse outskirts are poor sky samples.
            let (nx, ny) = normalize_xy(cx, cy, width as u32, height as u32);
            if nx * nx + ny * ny < 0.55 * 0.55 {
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
    let min_cells = grid * grid / 4;
    if fit.len() < min_cells || check.len() < min_cells {
        return None;
    }

    let coords: Vec<_> = check
        .iter()
        .map(|s| normalize_xy(s.x, s.y, width as u32, height as u32))
        .collect();
    let raw_error = median_and_sigma(&mut check.iter().map(|s| s.value).collect::<Vec<_>>()).1;
    let mut best = None;
    let mut best_error = raw_error;
    for degree in 1..=6 {
        let terms = poly_terms(degree);
        let mut clean = fit.clone();
        let Ok(coeff) = iterative_residual_fit(
            &mut clean,
            width,
            height,
            degree,
            terms.len(),
            3.0,
            2.5,
            channel,
        ) else {
            continue;
        };
        if clean.len() < min_cells {
            continue;
        }
        let mut residuals: Vec<_> = check
            .iter()
            .zip(&coords)
            .map(|(s, &(x, y))| s.value - eval_poly(&coeff, &terms, x, y))
            .collect();
        let error = median_and_sigma(&mut residuals).1;
        // A more flexible fit earns its place by predicting held-out sky.
        if error + 1e-5 < 0.88 * best_error {
            best = Some((coeff, terms));
            best_error = error;
        }
    }
    let (coeff, terms) = best?;
    let mut surface = Box::new([[0.0; SIDE]; SIDE]);
    for (j, row) in surface.iter_mut().enumerate() {
        let y = 2.0 * j as f64 / (SIDE - 1) as f64 - 1.0;
        for (i, cell) in row.iter_mut().enumerate() {
            let x = 2.0 * i as f64 / (SIDE - 1) as f64 - 1.0;
            *cell = (eval_poly(&coeff, &terms, x, y) - coeff[0]) as f32;
        }
    }
    Some(SkySurface {
        grid: Some(surface),
    })
}
