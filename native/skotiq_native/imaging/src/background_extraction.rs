//! Polynomial surface fitting for background removal, shared by the Darkroom's
//! `background_extract` operation ([`crate::recipe::ops::background_extract`])
//! and the composite flattening (`recipe::composite::flatten`).
//!
//! A surface is a 2-D polynomial in `x`/`y` normalized to `[-1, 1]` (the
//! normalization keeps the normal equations conditioned), fitted by least
//! squares to background samples and refitted while residual outliers are
//! clipped, the rejection loop PixInsight's ABE/DBE run. Degrees stay at 6 or
//! below: beyond that the normal equations are ill-conditioned even after
//! normalization and the surface fits noise.

use crate::robust_stats::median_and_sigma;
use skotiq_frame_codec::linear::solve_linear_system;

/// Why a surface could not be fitted. Never answered with a degraded surface.
#[derive(Debug, thiserror::Error, PartialEq)]
pub enum BackgroundError {
    /// After star-masking and sigma clipping, fewer clean background samples
    /// survived than the number of polynomial terms — the surface is
    /// under-determined and any "fit" would be fabricated.
    #[error(
        "too few clean background samples for channel {channel}: {samples} survived but {needed} are required to fit a degree-{degree} surface"
    )]
    TooFewSamples {
        channel: usize,
        samples: usize,
        needed: usize,
        degree: usize,
    },
    /// The normal-equation system was singular even with enough samples (e.g.
    /// every surviving sample fell on a single line, so the surface is not
    /// determined transverse to it).
    #[error(
        "background fit for channel {channel} is singular (samples are degenerate / collinear)"
    )]
    SingularFit { channel: usize },
}

/// One background sample: its pixel-space center and its robust level.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Sample {
    /// Sample center, x in pixels.
    pub(crate) x: f64,
    /// Sample center, y in pixels.
    pub(crate) y: f64,
    /// The sample's robust background level.
    pub(crate) value: f64,
}

/// Iteratively fit the polynomial, reject high/low **residual** outliers, and
/// refit — the standard ABE/DBE rejection loop.
///
/// On each pass we fit the surface to the current survivors, evaluate the
/// residual `value − surface` at every survivor, compute the residuals' robust
/// center (median) and MAD-derived σ, and drop any survivor whose residual lies
/// below `−sigma_low·σ` or above `+sigma_high·σ`. Because the model has already
/// absorbed the gradient, the residual carries only noise plus contamination,
/// so the asymmetric clip removes star wings and faint-nebulosity samples
/// without touching the legitimate (possibly steep) background. The loop runs to
/// convergence (no sample removed) or a small iteration cap, then returns the
/// final coefficients.
///
/// `samples` is mutated to the surviving set. Returns
/// [`BackgroundError::TooFewSamples`] if rejection drops the survivors below the
/// term count, or [`BackgroundError::SingularFit`] if the system is degenerate.
#[allow(clippy::too_many_arguments)]
pub(crate) fn iterative_residual_fit(
    samples: &mut Vec<Sample>,
    width: usize,
    height: usize,
    degree: usize,
    n_terms: usize,
    sigma_low: f64,
    sigma_high: f64,
    channel: usize,
) -> Result<Vec<f64>, BackgroundError> {
    const MAX_ITER: usize = 6;
    let w = width as u32;
    let h = height as u32;
    // Term list hoisted once for every residual evaluation in the loop below.
    let terms = poly_terms(degree);

    let mut coeffs = solve_poly_fit(samples, width, height, degree, n_terms)
        .ok_or(BackgroundError::SingularFit { channel })?;

    for _ in 0..MAX_ITER {
        if samples.len() <= n_terms {
            break;
        }

        let mut residuals: Vec<f64> = samples
            .iter()
            .map(|s| {
                let (nx, ny) = normalise_xy(s.x, s.y, w, h);
                s.value - eval_poly(&coeffs, &terms, nx, ny)
            })
            .collect();

        let (median, sigma) = median_and_sigma(&mut residuals);
        if sigma <= 0.0 {
            // Residuals are flat (a perfect fit, or too few distinct points) —
            // nothing more to reject.
            break;
        }
        let lower = median - sigma_low * sigma;
        let upper = median + sigma_high * sigma;

        let before = samples.len();
        let mut keep = Vec::with_capacity(before);
        for s in samples.iter() {
            let (nx, ny) = normalise_xy(s.x, s.y, w, h);
            let r = s.value - eval_poly(&coeffs, &terms, nx, ny);
            if r >= lower && r <= upper {
                keep.push(*s);
            }
        }

        if keep.len() < n_terms {
            return Err(BackgroundError::TooFewSamples {
                channel,
                samples: keep.len(),
                needed: n_terms,
                degree,
            });
        }
        let converged = keep.len() == before;
        *samples = keep;
        coeffs = solve_poly_fit(samples, width, height, degree, n_terms)
            .ok_or(BackgroundError::SingularFit { channel })?;
        if converged {
            break;
        }
    }

    Ok(coeffs)
}

/// The exponent pairs `(i, j)` of every monomial `xⁱ·yʲ` with `i + j ≤ degree`,
/// in a stable canonical order: ascending total degree, then **descending `i`**
/// (i.e. the x-power leads within each total-degree block).
///
/// For degree 2 this yields:
/// `[(0,0), (1,0), (0,1), (2,0), (1,1), (0,2)]` — a 6-term quadratic surface.
/// The count is `(degree+1)(degree+2)/2`. The exact ordering is an internal
/// detail; what matters is that [`eval_poly`] and [`solve_poly_fit`] both use
/// this single source of truth, so a coefficient and its monomial never drift.
pub(crate) fn poly_terms(degree: usize) -> Vec<(u32, u32)> {
    let mut terms = Vec::with_capacity((degree + 1) * (degree + 2) / 2);
    for total in 0..=degree {
        // i descends from `total` to 0 so the x-power leads: (total,0) … (0,total).
        for i in (0..=total).rev() {
            let j = total - i;
            terms.push((i as u32, j as u32));
        }
    }
    terms
}

/// Evaluate `Σ coeffs[k] · nxⁱ · nyʲ` for the canonical term order at the given
/// normalized coordinates.
///
/// `terms` is the precomputed [`poly_terms`] list for the model's degree, passed
/// in by the caller so a per-pixel loop never re-allocates it. `terms` and
/// `coeffs` must come from the same degree.
pub(crate) fn eval_poly(coeffs: &[f64], terms: &[(u32, u32)], nx: f64, ny: f64) -> f64 {
    let mut acc = 0.0;
    for (k, &(i, j)) in terms.iter().enumerate() {
        if k >= coeffs.len() {
            break;
        }
        acc += coeffs[k] * powi_u32(nx, i) * powi_u32(ny, j);
    }
    acc
}

/// Map pixel coordinates to `[-1, 1]` for fit conditioning. A frame with a
/// single column/row maps that axis to 0 (a degenerate axis is constant, which
/// the fit handles via the constant term).
#[inline]
pub(crate) fn normalise_xy(x: f64, y: f64, width: u32, height: u32) -> (f64, f64) {
    let nx = if width > 1 {
        2.0 * x / (width as f64 - 1.0) - 1.0
    } else {
        0.0
    };
    let ny = if height > 1 {
        2.0 * y / (height as f64 - 1.0) - 1.0
    } else {
        0.0
    };
    (nx, ny)
}

/// Integer power for small non-negative exponents (the polynomial degrees here
/// are ≤ 6, so this is cheaper and more accurate than `powf`).
#[inline]
fn powi_u32(base: f64, exp: u32) -> f64 {
    let mut acc = 1.0;
    for _ in 0..exp {
        acc *= base;
    }
    acc
}

/// Solve the normalized-coordinate least-squares polynomial fit by assembling
/// and solving the normal equations `(AᵀA) c = Aᵀb`.
///
/// `A` is the `n_samples × n_terms` design matrix of monomials evaluated at the
/// (normalized) sample positions; `b` is the sample values. We form the
/// symmetric `n_terms × n_terms` normal matrix and the `n_terms` right-hand
/// side, then solve by Gauss-Jordan elimination with partial pivoting. Returns
/// `None` if the system is singular (degenerate / collinear samples).
///
/// `needless_range_loop` is allowed for the normal-matrix accumulation: the
/// triangular `r..n_terms` inner loop indexes both `ata[r][c]` and the basis
/// row by the same running index, which is the natural and clearest form for a
/// symmetric outer product.
#[allow(clippy::needless_range_loop)]
pub(crate) fn solve_poly_fit(
    samples: &[Sample],
    width: usize,
    height: usize,
    degree: usize,
    n_terms: usize,
) -> Option<Vec<f64>> {
    let terms = poly_terms(degree);
    debug_assert_eq!(terms.len(), n_terms);

    // Precompute each sample's basis row in normalized coordinates.
    let w = width as u32;
    let h = height as u32;
    let basis: Vec<Vec<f64>> = samples
        .iter()
        .map(|s| {
            let (nx, ny) = normalise_xy(s.x, s.y, w, h);
            terms
                .iter()
                .map(|&(i, j)| powi_u32(nx, i) * powi_u32(ny, j))
                .collect()
        })
        .collect();

    // Normal matrix AᵀA (n_terms × n_terms) and RHS Aᵀb (n_terms).
    let mut ata = vec![vec![0.0_f64; n_terms]; n_terms];
    let mut atb = vec![0.0_f64; n_terms];
    for (row, s) in basis.iter().zip(samples.iter()) {
        for r in 0..n_terms {
            atb[r] += row[r] * s.value;
            for c in r..n_terms {
                ata[r][c] += row[r] * row[c];
            }
        }
    }
    // Mirror the symmetric lower triangle.
    for r in 0..n_terms {
        for c in 0..r {
            ata[r][c] = ata[c][r];
        }
    }

    solve_linear_system(ata, atb)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn poly_terms_has_expected_count_and_order() {
        // (degree+1)(degree+2)/2 terms; canonical order = ascending total degree.
        assert_eq!(poly_terms(0), vec![(0, 0)]);
        assert_eq!(poly_terms(1), vec![(0, 0), (1, 0), (0, 1)]);
        assert_eq!(
            poly_terms(2),
            vec![(0, 0), (1, 0), (0, 1), (2, 0), (1, 1), (0, 2)]
        );
        assert_eq!(poly_terms(4).len(), 15);
        assert_eq!(poly_terms(6).len(), 28);
    }

    #[test]
    fn eval_poly_takes_hoisted_terms_and_matches_known_polynomial() {
        // eval_poly takes the term list by reference, hoisted out of the
        // per-pixel hot loop rather than allocated per call. Pin both the
        // signature and the arithmetic against a hand-computed value so a
        // change that mis-orders the terms or drops the hoist is caught.
        //
        // Degree-2 term order is [(0,0),(1,0),(0,1),(2,0),(1,1),(0,2)]; with
        // coeffs c and (nx,ny)=(0.5,-0.25):
        //   c0 + c1·nx + c2·ny + c3·nx² + c4·nx·ny + c5·ny²
        let terms = poly_terms(2);
        let coeffs = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0];
        let (nx, ny) = (0.5_f64, -0.25_f64);
        let expected = 1.0 + 2.0 * nx + 3.0 * ny + 4.0 * nx * nx + 5.0 * nx * ny + 6.0 * ny * ny;
        let got = eval_poly(&coeffs, &terms, nx, ny);
        assert!(
            (got - expected).abs() < 1e-12,
            "eval_poly {got} != hand-computed {expected}"
        );

        // The same coeffs+terms must be reusable across many calls without the
        // function needing to rebuild the list internally — exercise that the
        // borrowed slice path is what's evaluated (a stand-in for the hot loop).
        for k in 0..100 {
            let t = k as f64 / 99.0;
            let a = eval_poly(&coeffs, &terms, t, -t);
            let b = eval_poly(&coeffs, &poly_terms(2), t, -t);
            assert!(
                (a - b).abs() < 1e-12,
                "hoisted vs fresh terms disagree at t={t}"
            );
        }
    }
}
