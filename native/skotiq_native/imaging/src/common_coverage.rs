//! Largest rectangle contained in a registered field's coverage mask.

/// Origin and dimensions of the largest axis-aligned rectangle consisting
/// entirely of covered cells. Each row extends a histogram of uninterrupted
/// columns. Every bar enters and leaves the monotonic stack at most once.
pub(crate) fn largest_rectangle(
    cols: usize,
    rows: usize,
    covered: impl Fn(usize, usize) -> bool,
) -> Option<(usize, usize, usize, usize)> {
    let mut heights = vec![0usize; cols];
    let mut bars = Vec::<(usize, usize)>::with_capacity(cols);
    let mut best = None;
    let mut best_area = 0;
    for row in 0..rows {
        for (col, height) in heights.iter_mut().enumerate() {
            *height = if covered(col, row) { *height + 1 } else { 0 };
        }
        bars.clear();
        for (col, height) in heights.iter().copied().chain([0]).enumerate() {
            let mut left = col;
            while let Some(&(start, old_height)) = bars.last() {
                if old_height <= height {
                    break;
                }
                bars.pop();
                let width = col - start;
                let area = old_height * width;
                if area > best_area {
                    best_area = area;
                    best = Some((start, row + 1 - old_height, width, old_height));
                }
                left = start;
            }
            if height > 0 && bars.last().is_none_or(|&(_, h)| h < height) {
                bars.push((left, height));
            }
        }
    }
    best
}
