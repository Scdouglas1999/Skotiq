//! The dense linear solvers.
//!
//! Two eliminations, kept apart because they round differently and pinned
//! outputs depend on each: [`solve_dense`] (forward elimination and
//! back-substitution, an absolute pivot threshold the caller picks; image
//! registration, mosaic and composite flattening) and [`solve_linear_system`]
//! (Gauss-Jordan, a pivot threshold relative to the largest entry; the WCS
//! and background-surface fits).

/// Solve the dense `n × n` system `a · x = b` by Gaussian elimination with
/// partial pivoting. `a` is row-major. `None` when a pivot's magnitude is
/// below `singular_below`: the system has no stable solution at the caller's
/// scale.
pub fn solve_dense(mut a: Vec<f64>, mut b: Vec<f64>, singular_below: f64) -> Option<Vec<f64>> {
    let n = b.len();
    if a.len() != n * n {
        return None;
    }
    for col in 0..n {
        let mut pivot = col;
        let mut largest = a[col * n + col].abs();
        for row in (col + 1)..n {
            let candidate = a[row * n + col].abs();
            if candidate > largest {
                largest = candidate;
                pivot = row;
            }
        }
        if largest < singular_below {
            return None;
        }
        if pivot != col {
            for k in 0..n {
                a.swap(col * n + k, pivot * n + k);
            }
            b.swap(col, pivot);
        }
        let pivot_value = a[col * n + col];
        for row in (col + 1)..n {
            let factor = a[row * n + col] / pivot_value;
            if factor != 0.0 {
                for k in col..n {
                    a[row * n + k] -= factor * a[col * n + k];
                }
                b[row] -= factor * b[col];
            }
        }
    }
    let mut x = vec![0.0; n];
    for row in (0..n).rev() {
        let mut sum = b[row];
        for k in (row + 1)..n {
            sum -= a[row * n + k] * x[k];
        }
        x[row] = sum / a[row * n + row];
    }
    Some(x)
}

/// Solve `M x = b` for a square `M` by Gauss-Jordan elimination with partial
/// pivoting. Returns `None` if `M` is singular (a near-zero pivot).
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
    fn a_dense_system_is_solved_and_a_singular_one_refused() {
        // 2x + y = 5, x + 3y = 10  ->  x = 1, y = 3.
        let x = solve_dense(vec![2.0, 1.0, 1.0, 3.0], vec![5.0, 10.0], 1e-12).unwrap();
        assert!((x[0] - 1.0).abs() < 1e-14 && (x[1] - 3.0).abs() < 1e-14);
        // A zero on the diagonal needs the pivot.
        let x = solve_dense(vec![0.0, 1.0, 1.0, 0.0], vec![2.0, 7.0], 1e-12).unwrap();
        assert_eq!(x, [7.0, 2.0]);
        assert!(solve_dense(vec![1.0, 2.0, 2.0, 4.0], vec![1.0, 2.0], 1e-12).is_none());
        assert!(solve_dense(vec![1.0; 3], vec![1.0, 2.0], 1e-12).is_none());
        assert_eq!(solve_dense(Vec::new(), Vec::new(), 1e-12), Some(Vec::new()));
    }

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
