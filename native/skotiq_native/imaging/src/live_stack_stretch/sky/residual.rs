//! Regularized thin-plate interpolation of the residual left by the quadratic.
//! The small lookup grid keeps the per-pixel cost independent of the knot count.
use skotiq_frame_codec::linear::solve_linear_system;

const SIDE: usize = 33;

pub(super) struct ResidualGrid(Box<[[f64; SIDE]; SIDE]>);

fn kernel(dx: f64, dy: f64) -> f64 {
    let r2 = dx * dx + dy * dy;
    if r2 == 0.0 {
        0.0
    } else {
        0.5 * r2 * r2.ln()
    }
}

impl ResidualGrid {
    pub(super) fn fit(knots: &[(f64, f64, f64)]) -> Option<Self> {
        let n = knots.len();
        // The last three rows constrain the radial weights; the corresponding
        // columns carry the constant and linear part of the spline.
        let mut matrix = vec![vec![0.0; n + 3]; n + 3];
        let mut rhs = vec![0.0; n + 3];
        for (i, &(x, y, residual)) in knots.iter().enumerate() {
            for (j, &(kx, ky, _)) in knots[..i].iter().enumerate() {
                let weight = kernel(x - kx, y - ky);
                matrix[i][j] = weight;
                matrix[j][i] = weight;
            }
            // In normalized [-1, 1] coordinates this regularization rounds
            // variations at adjacent sky cells instead of interpolating noise.
            matrix[i][i] = 0.04;
            for (j, term) in [1.0, x, y].into_iter().enumerate() {
                matrix[i][n + j] = term;
                matrix[n + j][i] = term;
            }
            rhs[i] = residual;
        }
        let weights = solve_linear_system(matrix, rhs)?;
        let mut grid = Box::new([[0.0; SIDE]; SIDE]);
        for (j, row) in grid.iter_mut().enumerate() {
            let y = 2.0 * j as f64 / (SIDE - 1) as f64 - 1.0;
            for (i, cell) in row.iter_mut().enumerate() {
                let x = 2.0 * i as f64 / (SIDE - 1) as f64 - 1.0;
                let radial: f64 = knots
                    .iter()
                    .zip(&weights)
                    .map(|(&(kx, ky, _), w)| w * kernel(x - kx, y - ky))
                    .sum();
                *cell = weights[n] + weights[n + 1] * x + weights[n + 2] * y + radial;
            }
        }
        Some(Self(grid))
    }

    #[inline]
    pub(super) fn at(&self, x: f64, y: f64) -> f64 {
        let at = |coord: f64| {
            let t = ((coord + 1.0) * (0.5 * (SIDE - 1) as f64)).clamp(0.0, (SIDE - 1) as f64);
            let i = (t as usize).min(SIDE - 2);
            (i, t - i as f64)
        };
        let (i, dx) = at(x);
        let (j, dy) = at(y);
        let along = |row: &[f64; SIDE]| row[i] + dx * (row[i + 1] - row[i]);
        let top = along(&self.0[j]);
        top + dy * (along(&self.0[j + 1]) - top)
    }
}
