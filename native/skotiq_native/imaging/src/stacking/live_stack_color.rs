//! Register bounded snapshots of independently stacked filters, combine their
//! linear light, and transfer the composite's luminance through Natural.
use rayon::prelude::*;

use super::{LiveStackFraming, LiveStacker};
use crate::live_stack_stretch::{
    downscale_f32_area, flatten_color_sky, render_preview, LiveStackPreview,
};
use crate::recipe::composite::mix::background_and_noise;
use crate::recipe::composite::{
    apply_luminance, overlap_rect, register_onto, robust_fit, warp_window, Affine2, Rect,
};
use crate::recipe::{OpContext, OpImage};
use crate::FitsHeader;

/// A mono, area-averaged preview locally indexed on its own filter's sky.
/// A pixel represents a complete `bin × bin` square on that reference.
pub struct LiveColorPlane {
    image: OpImage,
    origin_x: u32,
    origin_y: u32,
    bin: u32,
    framing: LiveStackFraming,
    reference_width: u32,
    reference_height: u32,
}

impl LiveColorPlane {
    pub fn new(image: OpImage, origin_x: u32, origin_y: u32, bin: u32) -> Result<Self, String> {
        if image.channels() != 1 || bin == 0 {
            return Err(
                "A color channel requires a monochrome stack and a positive pixel scale.".into(),
            );
        }
        Ok(Self {
            framing: LiveStackFraming::Intersection,
            reference_width: origin_x.saturating_add(image.width().saturating_mul(bin)),
            reference_height: origin_y.saturating_add(image.height().saturating_mul(bin)),
            image,
            origin_x,
            origin_y,
            bin,
        })
    }

    /// Detector bin needed to fit a slot's currently visible field. A color
    /// render takes the largest of these across its distinct filter slots.
    pub fn sampling_bin(width: u32, height: u32, max_dimension: u32) -> u32 {
        width
            .max(height)
            .div_ceil(max_dimension.clamp(1, 2048))
            .max(1)
    }

    pub fn from_stacker(stacker: &LiveStacker, max_dimension: u32) -> Result<Self, String> {
        let (_, _, width, height) = stacker.framing_rect();
        Self::from_stacker_binned(stacker, Self::sampling_bin(width, height, max_dimension))
    }

    /// Area-average each selected slot at the same detector sampling before
    /// star matching, even if their individually framed fields differ in size.
    pub fn from_stacker_binned(stacker: &LiveStacker, bin: u32) -> Result<Self, String> {
        if bin == 0 || stacker.channels != 1 || stacker.frame_count() == 0 {
            return Err(
                "A color channel needs an accumulated monochrome filter and a positive bin.".into(),
            );
        }
        let (ox, oy, w, h) = stacker.framing_rect();
        let reference = stacker.framing() == LiveStackFraming::Reference;
        let (width, height) = if reference {
            (w.div_ceil(bin), h.div_ceil(bin))
        } else {
            (w / bin, h / bin)
        };
        if width == 0 || height == 0 {
            return Err("This filter has no shared preview field.".into());
        }
        let b = bin as usize;
        let mut out = vec![0.0; width as usize * height as usize];
        out.par_chunks_mut(width as usize)
            .enumerate()
            .for_each(|(y, row)| {
                let mut counts = vec![0u32; row.len()];
                for dy in 0..b.min(h as usize - y * b) {
                    let sy = oy as usize + y * b + dy;
                    let residual = stacker.sky_residual.as_ref().map(|m| m.offset_row(sy));
                    let start = sy * stacker.width as usize + ox as usize;
                    for (x, value) in row.iter_mut().enumerate() {
                        let first = x * b;
                        let end = (first + b).min(w as usize);
                        for (dx, pixel) in stacker.accumulators[start + first..start + end]
                            .iter()
                            .enumerate()
                        {
                            if pixel.count > 0 && pixel.mean.is_finite() {
                                *value += (pixel.mean
                                    + residual
                                        .as_ref()
                                        .map_or(0., |r| f64::from(r(ox as usize + first + dx))))
                                    as f32;
                                counts[x] += 1;
                            }
                        }
                    }
                }
                for (v, n) in row.iter_mut().zip(counts) {
                    *v = if n > 0 { *v / n as f32 } else { f32::NAN };
                }
            });
        let image =
            OpImage::new(width, height, 1, out, FitsHeader::new()).map_err(|e| e.to_string())?;
        let mut snapshot = Self::new(image, ox, oy, bin)?;
        snapshot.framing = stacker.framing();
        snapshot.reference_width = stacker.width;
        snapshot.reference_height = stacker.height;
        Ok(snapshot)
    }
}

/// Bilinear sampling for the full reference field. A sample must land on the
/// detector, and only finite source samples with positive weights contribute.
fn warp_reference(src: &OpImage, transform: Affine2, rect: Rect) -> Vec<f32> {
    let inv = transform
        .inverse()
        .expect("registration guarantees an invertible transform");
    let (w, h) = (src.width() as usize, src.height() as usize);
    let row = rect.width as usize;
    (0..row * rect.height as usize)
        .into_par_iter()
        .map(|i| {
            let (x, y) = inv.apply((i % row) as f64, (i / row) as f64);
            if x < 0. || y < 0. || x > (w - 1) as f64 || y > (h - 1) as f64 {
                return f32::NAN;
            }
            let (x0, y0) = (x as usize, y as usize);
            let (fx, fy) = (x - x0 as f64, y - y0 as f64);
            let mut sum = 0.;
            let mut total = 0.;
            for (yy, wy) in [(y0, 1. - fy), ((y0 + 1).min(h - 1), fy)] {
                for (xx, wx) in [(x0, 1. - fx), ((x0 + 1).min(w - 1), fx)] {
                    let v = src.data()[yy * w + xx];
                    if v.is_finite() {
                        sum += f64::from(v) * wx * wy;
                        total += wx * wy;
                    }
                }
            }
            if total > 0. {
                (sum / total) as f32
            } else {
                f32::NAN
            }
        })
        .collect()
}

pub struct LiveColorImage {
    pub width: u32,
    pub height: u32,
    /// Upper-left native green reference pixel included in the color view.
    pub origin_x: u32,
    pub origin_y: u32,
    pub bin: u32,
    pub reference_width: u32,
    pub reference_height: u32,
    /// Interleaved linear RGB, background neutralized on the green scale.
    pub pixels: Vec<f32>,
    color_floor: f32,
}

impl LiveColorImage {
    pub fn render_natural(&self, stacked_frame_count: u32) -> Result<LiveStackPreview, String> {
        self.render_natural_at(stacked_frame_count, 0)
    }

    pub fn render_natural_at(
        &self,
        stacked_frame_count: u32,
        max_dimension: u32,
    ) -> Result<LiveStackPreview, String> {
        let luminance: Vec<_> = self
            .pixels
            .par_chunks_exact(3)
            .map(|p| (p[0] + p[1] + p[2]) / 3.)
            .collect();
        let mut preview = render_preview(
            self.width,
            self.height,
            1,
            &luminance,
            stacked_frame_count,
            max_dimension,
        )?;
        let reduced;
        let rgb = if (preview.width, preview.height) != (self.width, self.height) {
            reduced = downscale_f32_area(self.width, self.height, 3, &self.pixels, max_dimension).2;
            reduced.as_slice()
        } else {
            &self.pixels
        };
        preview
            .rgba
            .par_chunks_exact_mut(4)
            .zip(rgb.par_chunks_exact(3))
            .for_each(|(out, p)| {
                if !p[0].is_finite() {
                    out[..3].fill(0);
                    return;
                }
                let y = (p[0] + p[1] + p[2]) / 3.;
                let tone = f32::from(out[0]);
                // A linked transfer preserves chromaticity. Fade uncertain color
                // toward neutral in the sky and compress chroma at the gamut edge.
                let depth = (y - self.color_floor).max(0.);
                let strength = depth / (depth + 0.35 * self.color_floor.max(1e-4));
                let denominator = depth.max(0.5 * self.color_floor).max(1e-4);
                let deviations = [0, 1, 2].map(|c| tone * strength * (p[c] - y) / denominator);
                let candidate = deviations.map(|d| (tone + d).max(0.));
                let peak = candidate.into_iter().fold(255., f32::max);
                for (dst, c) in out.iter_mut().zip(candidate) {
                    *dst = (c * 255. / peak).round() as u8;
                }
            });
        preview.channels = 3;
        Ok(preview)
    }
}

/// Register every distinct input to the green plane. Reusing a filter in two
/// assigned channels reuses its registration and resampled light.
pub fn compose_live_rgb(
    red: &LiveColorPlane,
    green: &LiveColorPlane,
    blue: &LiveColorPlane,
    luminance: Option<&LiveColorPlane>,
) -> Result<LiveColorImage, String> {
    let ctx = OpContext::new();
    let mut unique = vec![green];
    let mut indices = Vec::new();
    for input in [Some(red), Some(green), Some(blue), luminance]
        .into_iter()
        .flatten()
    {
        let i = unique
            .iter()
            .position(|&p| std::ptr::eq(p, input))
            .unwrap_or_else(|| {
                unique.push(input);
                unique.len() - 1
            });
        indices.push(i);
    }
    let mut maps = vec![(Affine2::IDENTITY, green.image.width(), green.image.height())];
    for (i, plane) in unique.iter().enumerate().skip(1) {
        let role =
            ["red", "green", "blue", "luminance"][indices.iter().position(|&j| j == i).unwrap()];
        let fit = register_onto(&green.image, &plane.image, &ctx)
            .map_err(|e| format!("Could not align the {role} filter to green: {e}"))?;
        maps.push((fit.transform, plane.image.width(), plane.image.height()));
    }
    let reference = green.framing == LiveStackFraming::Reference;
    let rect = if reference || unique.len() == 1 {
        Rect {
            x: 0,
            y: 0,
            width: green.image.width(),
            height: green.image.height(),
        }
    } else {
        overlap_rect(green.image.width(), green.image.height(), &maps, 3., 1)
            .ok_or("The selected filters have no shared sky field.")?
    };
    let mut planes = unique
        .iter()
        .zip(&maps)
        .map(|(p, (t, _, _))| {
            if reference {
                Ok(warp_reference(&p.image, *t, rect))
            } else {
                warp_window(&p.image, t, rect, &ctx).map_err(|e| e.to_string())
            }
        })
        .collect::<Result<Vec<_>, String>>()?;
    let valid: Vec<bool> = if reference {
        (0..planes[0].len())
            .into_par_iter()
            .map(|i| planes.iter().all(|p| p[i].is_finite()))
            .collect()
    } else {
        Vec::new()
    };
    if !valid.is_empty() {
        if !valid.iter().any(|&v| v) {
            return Err("The selected filters have no shared sky field.".into());
        }
        for p in &mut planes {
            p.par_iter_mut().zip(&valid).for_each(|(v, &good)| {
                if !good {
                    *v = f32::NAN;
                }
            });
        }
    }
    for plane in &mut planes {
        flatten_color_sky(plane, rect.width as usize, rect.height as usize);
    }
    let (green_sky, green_noise) = background_and_noise(&planes[0]);
    let floor = (3. * green_noise).max(1e-3);
    // Unsaturated common stellar flux sets relative filter throughput. When
    // there are too few suitable signal pixels, only the sky offset is matched.
    for c in 1..planes.len() {
        let scale = robust_fit(&planes[c], &planes[0]).map_or(1., |fit| fit.scale);
        let sky = background_and_noise(&planes[c]).0;
        planes[c]
            .par_iter_mut()
            .for_each(|v| *v = ((f64::from(*v) - sky) * scale + floor) as f32);
    }
    planes[0]
        .par_iter_mut()
        .for_each(|v| *v = (f64::from(*v) - green_sky + floor) as f32);
    for plane in &mut planes {
        plane.par_iter_mut().for_each(|v| {
            if !v.is_finite() {
                *v = floor as f32
            }
        });
    }
    let rgb = [0, 1, 2].map(|i| planes[indices[i]].as_slice());
    let own_luma;
    let luma = if indices.len() == 4 {
        planes[indices[3]].as_slice()
    } else {
        own_luma = (0..planes[0].len())
            .into_par_iter()
            .map(|i| (rgb[0][i] + rgb[1][i] + rgb[2][i]) / 3.)
            .collect::<Vec<_>>();
        own_luma.as_slice()
    };
    let color = apply_luminance(
        rgb,
        luma,
        rect.width as usize,
        rect.height as usize,
        [0.75; 3],
    );
    let mut pixels = vec![0.; color[0].len() * 3];
    pixels
        .par_chunks_exact_mut(3)
        .enumerate()
        .for_each(|(i, p)| {
            if !valid.is_empty() && !valid[i] {
                p.fill(f32::NAN);
                return;
            }
            for c in 0..3 {
                p[c] = color[c][i];
            }
        });
    Ok(LiveColorImage {
        width: rect.width,
        height: rect.height,
        origin_x: green.origin_x + green.bin * rect.x,
        origin_y: green.origin_y + green.bin * rect.y,
        bin: green.bin,
        reference_width: green.reference_width,
        reference_height: green.reference_height,
        pixels,
        color_floor: floor as f32,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::recipe::composite::test_scene::{render_master, similarity, stars};
    const W: u32 = 256;
    const H: u32 = 192;
    fn band(
        stars: &[crate::recipe::composite::test_scene::Star],
        mix: [f64; 3],
        t: Affine2,
        seed: u64,
    ) -> LiveColorPlane {
        let data = render_master(W, H, stars, mix, &t, 90., 0.8, seed);
        let image = OpImage::new(W, H, 1, data, FitsHeader::new()).unwrap();
        LiveColorPlane::new(image, 20, 9, 1).unwrap()
    }

    #[test]
    fn flip_and_translation_preserve_stellar_color_with_optional_luminance() {
        let scene = stars(W, H, 70, 310);
        let r = band(&scene, [1., 0., 0.], similarity(180., 4., 2., W, H), 11);
        let g = band(&scene, [0., 1., 0.], Affine2::IDENTITY, 12);
        let b = band(&scene, [0., 0., 1.], similarity(2., -2., 1., W, H), 13);
        let l = band(&scene, [0.3, 0.5, 0.2], similarity(-1., 5., -3., W, H), 14);
        for lum in [None, Some(&l)] {
            let color = compose_live_rgb(&r, &g, &b, lum).unwrap();
            assert!(color.width < W && color.height < H);
            let mut ratios = vec![];
            for star in &scene {
                let sx = star.x + 20. - f64::from(color.origin_x);
                let sy = star.y + 9. - f64::from(color.origin_y);
                if sx < 7.
                    || sy < 7.
                    || sx + 7. >= f64::from(color.width)
                    || sy + 7. >= f64::from(color.height)
                {
                    continue;
                }
                let mut flux = [0.0; 3];
                for y in sy as usize - 3..=sy as usize + 3 {
                    for x in sx as usize - 3..=sx as usize + 3 {
                        for (c, v) in flux.iter_mut().enumerate() {
                            *v += f64::from(color.pixels[(y * color.width as usize + x) * 3 + c]);
                        }
                    }
                }
                ratios.push((star.rgb[0] / star.rgb[2], flux[0] / flux[2]));
            }
            ratios.sort_by(|a, b| a.0.total_cmp(&b.0));
            let n = ratios.len();
            assert!(n > 30);
            let group = |s: &[(f64, f64)]| s.iter().map(|p| p.1).sum::<f64>() / s.len() as f64;
            assert!(group(&ratios[n * 3 / 4..]) > 1.35 * group(&ratios[..n / 4]));
            let render = color.render_natural_at(15, 90).unwrap();
            assert_eq!(render.channels, 3);
            assert_eq!(render.width, 90);
        }
    }

    #[test]
    fn reference_keeps_anchor_and_only_displays_supported_samples() {
        let scene = stars(W, H, 60, 111);
        let r = band(&scene, [1., 0., 0.], similarity(0., 17., 0., W, H), 11);
        let mut green = band(&scene, [0., 1., 0.], Affine2::IDENTITY, 12);
        green.framing = LiveStackFraming::Reference;
        let color = compose_live_rgb(&r, &green, &green, None).unwrap();
        assert_eq!(
            (color.width, color.height, color.origin_x, color.origin_y),
            (W, H, 20, 9)
        );
        let i = (H as usize / 2) * W as usize;
        assert!(color.pixels[3 * (i + 5)].is_nan());
        assert!(color.pixels[3 * (i + 40)].is_finite());
        let preview = color.render_natural_at(20, W / 2).unwrap();
        let row = preview.width as usize * preview.height as usize / 2;
        assert_eq!(
            &preview.rgba[4 * (row + 2)..4 * (row + 2) + 4],
            &[0, 0, 0, 255]
        );
        assert!(preview.rgba[4 * (row + 30)] > 0);
    }

    #[test]
    fn mature_and_single_frame_filters_register_across_a_sampling_threshold() {
        let (w, h) = (1030, 384);
        let stars = stars(w, h, 135, 919);
        let frame = |shift: f64| {
            let p = render_master(
                w,
                h,
                &stars,
                [0.3, 0.5, 0.2],
                &similarity(0., shift, 0., w, h),
                650.,
                1.,
                61,
            );
            crate::ImageData::from_f32(w, h, 1, &p)
        };
        let seed = frame(0.);
        let mut mature = LiveStacker::new(&seed, Default::default()).unwrap();
        mature.add_frame(&frame(16.), 0.).unwrap();
        let single = LiveStacker::new(&seed, Default::default()).unwrap();
        let requested = |s: &LiveStacker| {
            let (_, _, width, height) = s.framing_rect();
            LiveColorPlane::sampling_bin(width, height, 1024)
        };
        assert_eq!((requested(&mature), requested(&single)), (1, 2));
        let bin = requested(&mature).max(requested(&single));
        let m = LiveColorPlane::from_stacker_binned(&mature, bin).unwrap();
        let g = LiveColorPlane::from_stacker_binned(&single, bin).unwrap();
        let color = compose_live_rgb(&m, &g, &m, Some(&g)).unwrap();
        assert_eq!(color.bin, 2);
        assert!(color.width > 450 && color.height > 160);
        assert!(!color.render_natural(1).unwrap().rgba.is_empty());

        // The common bin follows the live fields: a completed crop recovers
        // its finer sampling once the other channel has also acquired the dither.
        let mut later = single;
        later.add_frame(&frame(16.), 0.).unwrap();
        assert_eq!(requested(&mature).max(requested(&later)), 1);
    }

    #[test]
    fn repeated_filter_mapping_is_neutral_and_featureless_distinct_filters_are_refused() {
        let plane = |v| {
            LiveColorPlane::new(
                OpImage::new(32, 32, 1, vec![v; 1024], FitsHeader::new()).unwrap(),
                0,
                0,
                1,
            )
            .unwrap()
        };
        let a = plane(12.);
        let b = plane(64.);
        let combined = compose_live_rgb(&a, &a, &a, None).unwrap();
        assert!(combined
            .pixels
            .as_chunks::<3>()
            .0
            .iter()
            .all(|p| p[0] == p[1] && p[1] == p[2]));
        assert!(compose_live_rgb(&b, &a, &a, None).is_err());
    }
}
