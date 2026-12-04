use std::sync::OnceLock;

use rayon::prelude::*;

/// Visible and exported field of a live stack. Registration and accumulation
/// always use the complete reference pixel grid.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum LiveStackFraming {
    #[default]
    Intersection,
    Reference,
}

/// One bit per reference pixel. It stays set only while every accepted frame
/// sampled that location on its detector with finite data in every channel.
pub(super) struct Coverage {
    width: usize,
    height: usize,
    words_per_row: usize,
    bits: Vec<u64>,
    rect: OnceLock<(u32, u32, u32, u32)>,
}

impl Coverage {
    pub(super) fn full(width: u32, height: u32) -> Self {
        let words_per_row = (width as usize).div_ceil(64);
        Self {
            width: width as usize,
            height: height as usize,
            words_per_row,
            bits: vec![u64::MAX; words_per_row * height as usize],
            rect: OnceLock::new(),
        }
    }

    pub(super) fn from_reference(width: u32, height: u32, channels: usize, pixels: &[f64]) -> Self {
        let mut coverage = Self::full(width, height);
        coverage
            .rows_mut()
            .zip(pixels.par_chunks_exact(width as usize * channels))
            .for_each(|(row, samples)| {
                for (x, pixel) in samples.chunks_exact(channels).enumerate() {
                    if pixel.iter().any(|v| !v.is_finite()) {
                        Self::exclude(row, x);
                    }
                }
            });
        coverage
    }

    pub(super) fn rows_mut(&mut self) -> impl IndexedParallelIterator<Item = &mut [u64]> {
        self.rect.take();
        self.bits.par_chunks_mut(self.words_per_row)
    }

    pub(super) fn exclude(row: &mut [u64], x: usize) {
        row[x / 64] &= !(1u64 << (x % 64));
    }

    pub(super) fn rectangle(&self) -> (u32, u32, u32, u32) {
        *self.rect.get_or_init(|| {
            if self.bits.iter().all(|&word| word == u64::MAX) {
                return (0, 0, self.width as u32, self.height as u32);
            }
            crate::common_coverage::largest_rectangle(self.width, self.height, |x, y| {
                self.bits[y * self.words_per_row + x / 64] & (1u64 << (x % 64)) != 0
            })
            .map_or((0, 0, 0, 0), |(x, y, w, h)| {
                (x as u32, y as u32, w as u32, h as u32)
            })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::stacking::{apply_transform_bilinear, AffineTransform};

    #[test]
    fn zero_science_values_are_covered_and_holes_in_any_channel_remain_uncovered() {
        let mut pixels = vec![0.0; 9 * 6 * 3];
        pixels[(2 * 9 + 4) * 3 + 2] = f64::NAN;
        let mut scope = Coverage::from_reference(9, 6, 3, &pixels);
        assert_eq!(scope.rectangle(), (0, 3, 9, 3));
        let clean = vec![0.0; 9 * 6 * 3];
        let aligned =
            apply_transform_bilinear(&clean, 9, 6, 3, &AffineTransform::identity(), &mut scope);
        assert!(aligned.iter().all(|p| *p == 0.0));
        assert_eq!(scope.rectangle(), (0, 3, 9, 3));

        let mut fresh = Coverage::full(9, 6);
        let aligned =
            apply_transform_bilinear(&pixels, 9, 6, 3, &AffineTransform::identity(), &mut fresh);
        assert!(aligned[(2 * 9 + 4) * 3 + 2].is_nan());
        assert_eq!(
            aligned[(2 * 9 + 3) * 3 + 2],
            0.0,
            "on-grid neighbour has zero weight"
        );
        assert_eq!(fresh.rectangle(), (0, 3, 9, 3));
    }

    #[test]
    fn translated_flipped_and_rotated_frames_intersect_on_actual_bilinear_support() {
        let (w, h) = (11usize, 9usize);
        let mut scope = Coverage::full(w as u32, h as u32);
        let light = vec![0.; w * h];
        let mut expected = vec![true; w * h];
        let theta: f64 = 0.19;
        let frames = [
            AffineTransform {
                tx: 1.25,
                ty: -0.5,
                ..AffineTransform::identity()
            },
            AffineTransform {
                tx: 10.,
                ty: 8.,
                cos_theta: -1.,
                sin_theta: 0.,
            },
            AffineTransform {
                tx: 0.4,
                ty: -0.7,
                cos_theta: theta.cos(),
                sin_theta: theta.sin(),
            },
        ];
        for (i, t) in frames.iter().enumerate() {
            apply_transform_bilinear(&light, w, h, 1, t, &mut scope);
            for (n, covered) in expected.iter_mut().enumerate() {
                let dx = (n % w) as f64 - t.tx;
                let dy = (n / w) as f64 - t.ty;
                let sx = t.cos_theta * dx + t.sin_theta * dy;
                let sy = t.cos_theta * dy - t.sin_theta * dx;
                *covered &=
                    (0.0..=(w - 1) as f64).contains(&sx) && (0.0..=(h - 1) as f64).contains(&sy);
            }
            if i == 0 {
                assert_eq!(scope.rectangle(), (2, 0, 9, 8));
            }
            let (x, y, width, height) = scope.rectangle();
            let is_covered = |x0: usize, y0: usize, x1: usize, y1: usize| {
                (y0..y1).all(|y| (x0..x1).all(|x| expected[y * w + x]))
            };
            assert!(is_covered(
                x as usize,
                y as usize,
                (x + width) as usize,
                (y + height) as usize
            ));
            let mut best = 0;
            for y0 in 0..h {
                for x0 in 0..w {
                    for y1 in y0 + 1..=h {
                        for x1 in x0 + 1..=w {
                            if is_covered(x0, y0, x1, y1) {
                                best = best.max((x1 - x0) * (y1 - y0));
                            }
                        }
                    }
                }
            }
            assert_eq!(width as usize * height as usize, best);
        }
        let outside = AffineTransform {
            tx: 16.,
            ..AffineTransform::identity()
        };
        apply_transform_bilinear(&light, w, h, 1, &outside, &mut scope);
        assert_eq!(scope.rectangle(), (0, 0, 0, 0));
    }
}
