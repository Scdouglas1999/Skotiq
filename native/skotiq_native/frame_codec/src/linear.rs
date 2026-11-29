//! Small dense linear algebra the WCS fit and the background fit share.

/// Solve `M x = b` for a square `M` by Gauss-Jordan elimination with partial
/// pivoting. Returns `None` if `M` is singular (a near-zero pivot).
///
/// `needless_range_loop` is allowed here for the same reason as
/// `skotiq_imaging::registration`'s solver: this is textbook elimination where the
/// inner loop reads the *pivot* row `m[col]` while mutating row `m[r]`, and the
/// outer loop swaps whole rows. Index arithmetic is the clearest and most
/// borrow-checker-friendly way to express the simultaneous cross-row access.
#[allow(clippy::needless_range_loop)]
pub fn solve_linear_system(mut m: Vec<Vec<f64>>, mut b: Vec<f64>) -> Option<Vec<f64>> {
    let n = b.len();
    if n == 0 || m.len() != n {
        return None;
    }

    // Scale-aware singularity threshold: relate the pivot tolerance to the
    // matrix magnitude so a well-scaled but large-valued system is not wrongly
    // flagged singular.
    let max_abs = m
        .iter()
        .flat_map(|row| row.iter())
        .fold(0.0_f64, |acc, &v| acc.max(v.abs()));
    let eps = (max_abs * 1e-12).max(1e-300);

    for col in 0..n {
        // Partial pivot: largest |value| in this column at or below the
        // diagonal.
        let mut pivot_row = col;
        let mut pivot_val = m[col][col].abs();
        for (r, row) in m.iter().enumerate().skip(col + 1) {
            let v = row[col].abs();
            if v > pivot_val {
                pivot_val = v;
                pivot_row = r;
            }
        }
        if pivot_val < eps {
            return None;
        }
        m.swap(col, pivot_row);
        b.swap(col, pivot_row);

        let pivot = m[col][col];
        for c in col..n {
            m[col][c] /= pivot;
        }
        b[col] /= pivot;

        for r in 0..n {
            if r == col {
                continue;
            }
            let factor = m[r][col];
            if factor == 0.0 {
                continue;
            }
            for c in col..n {
                m[r][c] -= factor * m[col][c];
            }
            b[r] -= factor * b[col];
        }
    }

    Some(b)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn linear_solver_recovers_known_solution() {
        // 2x + y = 5 ; x + 3y = 10  → x = 1, y = 3.
        let m = vec![vec![2.0, 1.0], vec![1.0, 3.0]];
        let b = vec![5.0, 10.0];
        let sol = solve_linear_system(m, b).expect("non-singular");
        assert!((sol[0] - 1.0).abs() < 1e-9, "x = {}", sol[0]);
        assert!((sol[1] - 3.0).abs() < 1e-9, "y = {}", sol[1]);
    }

    #[test]
    fn linear_solver_reports_singular() {
        // Rank-deficient (second row = 2× first) → no unique solution.
        let m = vec![vec![1.0, 2.0], vec![2.0, 4.0]];
        let b = vec![3.0, 6.0];
        assert!(solve_linear_system(m, b).is_none());
    }
}
