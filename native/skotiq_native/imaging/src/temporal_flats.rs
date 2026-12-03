//! Reference-backed flat calibration in detector coordinates. The reference
//! supplies the full-resolution response. Only compact changes confirmed on
//! displaced sky are learned from science frames. No sky plane is subtracted.

use crate::robust_stats::median_in_place;
use crate::samples::{sample_from_le, sample_to_le};
use crate::{BayerColor, ColorFilterArray, ImageData, PixelType};
use rayon::prelude::*;
use std::sync::Arc;

#[derive(Debug, Clone, Copy, Default)]
pub struct TemporalFlatPose {
    pub shift_x_px: f64,
    pub shift_y_px: f64,
    pub rotation_deg: f64,
}

#[derive(Clone, Copy, Debug)]
struct Motion {
    tx: f64,
    ty: f64,
    sin: f64,
    cos: f64,
}

impl Motion {
    fn distance_squared(self, other: Self, x: f64, y: f64) -> f64 {
        let c = self.cos - other.cos;
        let s = self.sin - other.sin;
        (c * x - s * y + self.tx - other.tx).powi(2) + (s * x + c * y + self.ty - other.ty).powi(2)
    }
}

const MAX_GROUPS: usize = 6;
const MAX_FRAMES_PER_GROUP: usize = 3;

#[derive(Debug)]
struct SkyGroup {
    motion: Motion,
    samples: Vec<Vec<f32>>,
    observations: usize,
    consensus: Vec<f32>,
}

impl SkyGroup {
    fn push(&mut self, response: Vec<f32>) {
        if self.samples.len() < MAX_FRAMES_PER_GROUP {
            self.samples.push(response);
        } else {
            self.samples[self.observations % MAX_FRAMES_PER_GROUP] = response;
        }
        self.observations += 1;
        if self.samples.len() >= 2 {
            self.consensus = (0..self.samples[0].len())
                .into_par_iter()
                .map(|i| {
                    let a = self.samples[0][i];
                    let b = self.samples[1][i];
                    if self.samples.len() == 2 {
                        agree(a, b)
                    } else {
                        let c = self.samples[2][i];
                        // Median of three resists a star, passing cloud, or bad sample.
                        a.min(b).max(a.max(b).min(c))
                    }
                })
                .collect();
        }
    }
}

// Use the smaller fractional change corroborated with the same sign.
fn agree(a: f32, b: f32) -> f32 {
    if a * b > 0.0 {
        a.signum() * a.abs().min(b.abs())
    } else {
        0.0
    }
}

fn check_buffer(img: &ImageData) -> Result<(), String> {
    if img.width == 0 || img.height == 0 || !matches!(img.channels, 1 | 3) {
        return Err("Temporal Flats requires a nonempty mono, CFA or RGB detector image".into());
    }
    let bytes = (img.width as usize)
        .checked_mul(img.height as usize)
        .and_then(|n| n.checked_mul(img.channels as usize))
        .and_then(|n| n.checked_mul(img.bytes_per_pixel()));
    if bytes != Some(img.bytes().len()) {
        return Err("Invalid detector image buffer for Temporal Flats".into());
    }
    Ok(())
}

fn scaled_sample(bytes: &mut [u8], ty: PixelType, gain: f32, zero: f64) {
    if gain == 1.0 {
        return;
    }
    let value = (sample_from_le(bytes, ty) - zero) * f64::from(gain) + zero;
    let value = if matches!(ty, PixelType::U8 | PixelType::U16 | PixelType::U32) {
        value.round()
    } else {
        value
    };
    sample_to_le(bytes, ty, value);
}

#[derive(Debug, Clone, Copy)]
struct Mesh {
    bin: usize,
    patch: usize,
    width: usize,
    height: usize,
    radius: usize,
}

impl Mesh {
    fn new(width: usize, height: usize, patch: usize) -> Self {
        // The sampling mesh always covers complete colour cells.
        let bin = patch
            * (((width * height) as f64 / 350_000.).sqrt() / patch as f64)
                .ceil()
                .max(2.) as usize;
        let width = width.div_ceil(bin);
        let height = height.div_ceil(bin);
        Self {
            patch,
            bin,
            width,
            height,
            radius: (width.min(height) / 6).clamp(2, 8),
        }
    }

    /// Robust cell brightness from four spatially separated patches.
    /// Each patch contributes equally across mosaic phases and RGB channels.
    fn brightness<F: Fn(usize) -> f32 + Sync>(
        &self,
        width: usize,
        height: usize,
        channels: usize,
        at: F,
    ) -> Vec<f32> {
        (0..self.width * self.height)
            .into_par_iter()
            .map(|i| {
                let x0 = (i % self.width) * self.bin;
                let y0 = (i / self.width) * self.bin;
                let nx = self.bin.min(width - x0);
                let ny = self.bin.min(height - y0);
                let patch = self.patch;
                if nx < patch || ny < patch {
                    return f32::NAN;
                }
                let mut patches = [0f32; 4];
                for (p, (sx, sy)) in [(0, 0), (1, 0), (0, 1), (1, 1)].into_iter().enumerate() {
                    let x = x0 + (sx * (nx - patch)) / patch * patch;
                    let y = y0 + (sy * (ny - patch)) / patch * patch;
                    for dy in 0..patch {
                        for dx in 0..patch {
                            for c in 0..channels {
                                patches[p] += at(((y + dy) * width + x + dx) * channels + c);
                            }
                        }
                    }
                }
                patches.sort_unstable_by(f32::total_cmp);
                (patches[1] + patches[2]) / (2 * patch * patch * channels) as f32
            })
            .collect()
    }

    /// Symmetric pairs cancel a local linear sky slope. Taking their median
    /// limits contamination from a star or an adjacent dust shadow.
    fn contrast(self, sky: &[f32]) -> Vec<f32> {
        let r = self.radius;
        let d = (r as f64 * std::f64::consts::FRAC_1_SQRT_2).round() as usize;
        (0..sky.len())
            .into_par_iter()
            .map(|i| {
                let x = i % self.width;
                let y = i / self.width;
                if x < r || y < r || x + r >= self.width || y + r >= self.height {
                    return 0.;
                }
                let mut pairs = [0f32; 4];
                for (j, delta) in [
                    r,
                    r * self.width,
                    d * (self.width + 1),
                    d * (self.width - 1),
                ]
                .into_iter()
                .enumerate()
                {
                    pairs[j] = 0.5 * (sky[i - delta] + sky[i + delta]);
                }
                pairs.sort_unstable_by(f32::total_cmp);
                let bg = (pairs[1] + pairs[2]) * 0.5;
                if !(bg.is_finite() && bg > 0. && sky[i].is_finite() && sky[i] > 0.) {
                    return 0.;
                }
                (sky[i] / bg - 1.).clamp(-0.15, 0.15)
            })
            .collect()
    }

    fn supports(self, flat: &[f32]) -> Vec<f32> {
        let contrast = self.contrast(flat);
        (0..contrast.len())
            .into_par_iter()
            .map(|i| {
                let x = i % self.width;
                let y = i / self.width;
                let mut depth = 0.0_f32;
                // Include a small neighbourhood around a measured shadow so a
                // slightly moved mote can produce a signed correction on its edge.
                for yy in y.saturating_sub(1)..=(y + 1).min(self.height - 1) {
                    for xx in x.saturating_sub(1)..=(x + 1).min(self.width - 1) {
                        depth = depth.max(-contrast[yy * self.width + xx]);
                    }
                }
                if depth >= 0.006 {
                    (depth * 1.5).min(0.08)
                } else {
                    0.0
                }
            })
            .collect()
    }

    fn gain(self, grid: &[f32], x: usize, y: usize) -> f32 {
        let gx = (((x as f32 + 0.5) / self.bin as f32) - 0.5).max(0.);
        let gy = (((y as f32 + 0.5) / self.bin as f32) - 0.5).max(0.);
        let x0 = (gx as usize).min(self.width - 1);
        let y0 = (gy as usize).min(self.height - 1);
        let x1 = (x0 + 1).min(self.width - 1);
        let y1 = (y0 + 1).min(self.height - 1);
        let dx = gx.fract();
        let dy = gy.fract();
        (1. - dy) * ((1. - dx) * grid[y0 * self.width + x0] + dx * grid[y0 * self.width + x1])
            + dy * ((1. - dx) * grid[y1 * self.width + x0] + dx * grid[y1 * self.width + x1])
    }
}

#[derive(Debug)]
pub struct TemporalFlats {
    width: usize,
    height: usize,
    channels: usize,
    reference_gain: Arc<[f32]>,
    mesh: Mesh,
    support: Arc<[f32]>,
    groups: Vec<SkyGroup>,
    gain: Option<Vec<f32>>,
}

impl TemporalFlats {
    /// The reference is a calibrated master flat, in raw sensor orientation.
    /// Mosaic masters are normalized separately by filter colour.
    pub fn from_reference(
        reference: &ImageData,
        cfa: Option<ColorFilterArray>,
    ) -> Result<Self, String> {
        check_buffer(reference)?;
        let patch = match cfa {
            Some(ColorFilterArray::XTrans(_)) => 6,
            _ => 2,
        };
        if cfa.is_some()
            && (reference.channels != 1
                || (reference.width as usize) < patch
                || (reference.height as usize) < patch)
        {
            return Err("A CFA master flat must contain a single detector mosaic".into());
        }
        let width = reference.width as usize;
        let height = reference.height as usize;
        let channels = reference.channels as usize;
        let phase = |x: usize, y: usize, c: usize| match cfa {
            Some(pattern) => match pattern.color_at(x, y) {
                BayerColor::Red => 0,
                BayerColor::Green => 1,
                BayerColor::Blue => 2,
            },
            None => c,
        };
        let reference_samples = reference.sample_reader();
        let mut levels = vec![Vec::new(); if cfa.is_some() { 3 } else { channels }];
        let step = patch * (((width * height) as f64 / 262144.).sqrt().ceil().max(1.) as usize);
        for y0 in (0..height).step_by(step) {
            for x0 in (0..width).step_by(step) {
                for y in y0..(y0 + patch).min(height) {
                    for x in x0..(x0 + patch).min(width) {
                        for c in 0..channels {
                            let value = reference_samples.get((y * width + x) * channels + c);
                            if value.is_finite() && value > 0. {
                                levels[phase(x, y, c)].push(value);
                            }
                        }
                    }
                }
            }
        }
        if levels.iter().any(Vec::is_empty) {
            return Err("The reference flat has no usable signal in a detector channel".into());
        }
        let medians = levels
            .iter_mut()
            .map(|l| median_in_place(l))
            .collect::<Vec<_>>();
        let reference_gain = (0..reference.pixel_count())
            .into_par_iter()
            .map(|i| {
                let value = reference_samples.get(i);
                let n = i / channels;
                let gain = medians[phase(n % width, n / width, i % channels)] / value;
                // Dead and invalid flat pixels must not create infinite output.
                if value > 0. && gain.is_finite() && gain <= f32::MAX as f64 {
                    gain as f32
                } else {
                    1.
                }
            })
            .collect::<Vec<_>>();
        let mesh = Mesh::new(width, height, patch);
        let support =
            mesh.supports(&mesh.brightness(width, height, channels, |i| reference_gain[i].recip()));
        Ok(Self {
            width,
            height,
            channels,
            reference_gain: reference_gain.into(),
            mesh,
            support: support.into(),
            groups: Vec::new(),
            gain: None,
        })
    }

    /// Start a disjoint fit against the same physical reference. Batch halves
    /// share the immutable detector-sized map while keeping independent evidence.
    pub fn independent_fit(&self) -> Self {
        Self {
            width: self.width,
            height: self.height,
            channels: self.channels,
            reference_gain: Arc::clone(&self.reference_gain),
            mesh: self.mesh,
            support: Arc::clone(&self.support),
            groups: Vec::new(),
            gain: None,
        }
    }

    fn validate(&self, light: &ImageData) -> Result<(), String> {
        check_buffer(light)?;
        if (
            light.width as usize,
            light.height as usize,
            light.channels as usize,
        ) != (self.width, self.height, self.channels)
        {
            return Err("Temporal Flats requires a reference with the same detector dimensions and channels".into());
        }
        Ok(())
    }

    /// Apply the master flat and the last accepted temporal changes once, in
    /// detector coordinates. Float lights keep their negative samples and range.
    pub fn apply(&self, light: &ImageData) -> Result<ImageData, String> {
        self.apply_gains(light, true)
    }

    /// Apply the temporal residual only to a detector frame that already went
    /// through the canonical flat calibration.
    pub fn apply_residual(&self, light: &ImageData) -> Result<ImageData, String> {
        self.apply_gains(light, false)
    }

    fn apply_gains(&self, light: &ImageData, include_reference: bool) -> Result<ImageData, String> {
        self.validate(light)?;
        let mut output = light.clone();
        let size = light.bytes_per_pixel();
        output
            .bytes_mut()
            .par_chunks_mut(self.width * self.channels * size)
            .enumerate()
            .for_each(|(y, row)| {
                for (x, pixel) in row.chunks_exact_mut(self.channels * size).enumerate() {
                    let gain = self.gain.as_ref().map_or(1., |g| self.mesh.gain(g, x, y));
                    let index = (y * self.width + x) * self.channels;
                    for (c, value) in pixel.chunks_exact_mut(size).enumerate() {
                        scaled_sample(
                            value,
                            light.pixel_type,
                            if include_reference {
                                self.reference_gain[index + c] * gain
                            } else {
                                gain
                            },
                            light.range.low,
                        );
                    }
                }
            });
        Ok(output)
    }

    /// Observe a dark/bias-corrected *unflattened* light and its accepted
    /// detector-to-sky registration. Call after applying to this exposure for
    /// causal live processing, or train on disjoint exposures for batch use.
    pub fn observe(&mut self, light: &ImageData, pose: TemporalFlatPose) -> Result<(), String> {
        self.observe_frame(light, pose, false)
    }

    /// Learn only the residual left after ordinary detector calibration.
    pub fn observe_calibrated(
        &mut self,
        light: &ImageData,
        pose: TemporalFlatPose,
    ) -> Result<(), String> {
        self.observe_frame(light, pose, true)
    }

    fn observe_frame(
        &mut self,
        light: &ImageData,
        pose: TemporalFlatPose,
        already_flattened: bool,
    ) -> Result<(), String> {
        self.validate(light)?;
        if ![pose.rotation_deg, pose.shift_x_px, pose.shift_y_px]
            .iter()
            .all(|v| v.is_finite())
        {
            return Err("Temporal Flats requires a finite detector-to-sky registration".into());
        }
        let (sin, cos) = pose.rotation_deg.to_radians().sin_cos();
        let motion = Motion {
            tx: pose.shift_x_px,
            ty: pose.shift_y_px,
            sin,
            cos,
        };
        let width = self.width as f64;
        let height = self.height as f64;
        let corners = [(0., 0.), (width, 0.), (0., height), (width, height)];
        let max_drift = (self.mesh.bin as f64 * 2.).powi(2);
        let group = self.groups.iter().position(|g| {
            corners
                .iter()
                .all(|&(x, y)| motion.distance_squared(g.motion, x, y) <= max_drift)
        });
        let idx = match group {
            Some(i) => i,
            None => {
                let new = SkyGroup {
                    motion,
                    samples: Vec::new(),
                    observations: 0,
                    consensus: Vec::new(),
                };
                if self.groups.len() == MAX_GROUPS {
                    // Preserve repeated pointings and use the least-supported
                    // slot for a new pose; storage stays bounded over a night.
                    let i = self
                        .groups
                        .iter()
                        .enumerate()
                        .min_by_key(|(_, g)| g.observations)
                        .unwrap()
                        .0;
                    self.groups[i] = new;
                    i
                } else {
                    self.groups.push(new);
                    self.groups.len() - 1
                }
            }
        };
        let light_samples = light.sample_reader();
        let level = self
            .mesh
            .brightness(self.width, self.height, self.channels, |i| {
                let value = light_samples.get(i) as f32;
                if already_flattened {
                    value
                } else {
                    value * self.reference_gain[i]
                }
            });
        self.groups[idx].push(self.mesh.contrast(&level));
        self.fit();
        Ok(())
    }

    pub fn has_temporal_correction(&self) -> bool {
        self.gain.is_some()
    }

    fn fit(&mut self) {
        let groups = self
            .groups
            .iter()
            .filter(|g| !g.consensus.is_empty())
            .collect::<Vec<_>>();
        if groups.len() < 2 {
            self.gain = None;
            return;
        }
        // This is a *local* separation check. Near the centre of rotation
        // even a meridian flip may see the same sky on the same detector cell.
        let separation = ((2 * self.mesh.radius + 4) * self.mesh.bin) as f64;
        let minimum = separation * separation;
        let grid = (0..self.support.len())
            .into_par_iter()
            .map(|i| {
                let x = ((i % self.mesh.width) as f64 + 0.5) * self.mesh.bin as f64;
                let y = ((i / self.mesh.width) as f64 + 0.5) * self.mesh.bin as f64;
                let cap = self.support[i];
                let mut witnesses = [0.; MAX_GROUPS];
                let mut motions = [groups[0].motion; MAX_GROUPS];
                let mut n = 0;
                for g in &groups {
                    if motions[..n]
                        .iter()
                        .any(|m| g.motion.distance_squared(*m, x, y) < minimum)
                    {
                        continue;
                    }
                    witnesses[n] = g.consensus[i];
                    motions[n] = g.motion;
                    n += 1;
                }
                if n < if cap > 0. { 2 } else { 3 } {
                    return 1.;
                }
                let agreed = witnesses[1..n]
                    .iter()
                    .fold(witnesses[0], |a, &b| agree(a, b));
                // Entirely new shadows need three independent views, a stronger
                // deficit and a bounded correction. Never promote an unreferenced
                // bright background patch into the flat.
                let delta = if cap > 0. && agreed.abs() > 0.002 {
                    agreed.clamp(-cap, cap)
                } else if cap == 0. && agreed < -0.008 {
                    agreed.max(-0.045)
                } else {
                    0.
                };
                (1. + delta).recip()
            })
            .collect::<Vec<_>>();
        self.gain = grid.iter().any(|&v| v != 1.).then_some(grid);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const W: usize = 240;
    const H: usize = 220;

    fn mono(f: impl Fn(usize, usize) -> f32) -> ImageData {
        let values = (0..W * H).map(|i| f(i % W, i / W)).collect::<Vec<_>>();
        ImageData::from_f32(W as u32, H as u32, 1, &values)
    }

    fn shadow(x: usize, y: usize, cx: f32, cy: f32) -> f32 {
        (-0.5 * ((x as f32 - cx).powi(2) + (y as f32 - cy).powi(2)) / 7.0_f32.powi(2)).exp()
    }

    fn shifted(x: f64) -> TemporalFlatPose {
        TemporalFlatPose {
            shift_x_px: x,
            ..Default::default()
        }
    }

    #[test]
    fn stable_reference_and_independent_views_correct_a_changed_shadow() {
        let lamp = mono(|x, y| 10000. * (1. - 0.08 * shadow(x, y, 66., 58.)));
        let light = mono(|x, y| 1000. * (1. - 0.035 * shadow(x, y, 66., 58.)));
        let mut flats = TemporalFlats::from_reference(&lamp, None).unwrap();
        let center = 58 * W + 66;
        let original = flats.apply(&light).unwrap().as_f32().unwrap()[center];
        assert!(original > 1040.);
        for _ in 0..3 {
            flats.observe(&light, shifted(0.)).unwrap();
        }
        assert!(!flats.has_temporal_correction());
        let flip = TemporalFlatPose {
            shift_x_px: W as f64,
            shift_y_px: H as f64,
            rotation_deg: 180.,
        };
        for _ in 0..3 {
            flats.observe(&light, flip).unwrap();
        }
        assert!(flats.has_temporal_correction());
        let changed = flats.apply(&light).unwrap().as_f32().unwrap();
        assert!((changed[center] - 1000.).abs() < (original - 1000.) * 0.35);
        assert_eq!(changed[15 * W + 15], 1000.);
    }

    #[test]
    fn a_flip_does_not_independently_observe_sky_at_its_pivot() {
        let lamp = mono(|_, _| 1.);
        let light = mono(|x, y| 1000. * (1. - 0.035 * shadow(x, y, 120., 110.)));
        let mut flats = TemporalFlats::from_reference(&lamp, None).unwrap();
        for pose in [
            shifted(0.),
            TemporalFlatPose {
                shift_x_px: 240.,
                shift_y_px: 220.,
                rotation_deg: 180.,
            },
            shifted(110.),
        ] {
            for _ in 0..2 {
                flats.observe(&light, pose).unwrap();
            }
        }
        let center = 110 * W + 120;
        assert_eq!(flats.apply(&light).unwrap().as_f32().unwrap()[center], 965.);
    }

    #[test]
    fn new_dust_needs_three_independent_sky_placements() {
        let lamp = mono(|_, _| 1.);
        let light = mono(|x, y| 1000. * (1. - 0.04 * shadow(x, y, 66., 58.)));
        let mut flats = TemporalFlats::from_reference(&lamp, None).unwrap();
        for pose in [shifted(0.), shifted(95.)] {
            for _ in 0..2 {
                flats.observe(&light, pose).unwrap();
            }
        }
        assert!(!flats.has_temporal_correction());
        for _ in 0..2 {
            flats.observe(&light, shifted(-95.)).unwrap();
        }
        let center = 58 * W + 66;
        assert!(flats.apply(&light).unwrap().as_f32().unwrap()[center] > 988.);
    }

    #[test]
    fn cfa_phase_normalization_and_float_range_survive() {
        let w = 31;
        let h = 25;
        let lamp = (0..w * h)
            .map(|i| [100, 300, 300, 240][i % w % 2 + (i / w % 2) * 2])
            .collect::<Vec<_>>();
        let light = (0..w * h).map(|i| i as f32 - 42.).collect::<Vec<_>>();
        let flats = TemporalFlats::from_reference(
            &ImageData::from_u16(w as u32, h as u32, 1, &lamp),
            ColorFilterArray::parse("RGGB"),
        )
        .unwrap();
        let source = ImageData::from_f32(w as u32, h as u32, 1, &light);
        assert_eq!(flats.apply(&source).unwrap().as_f32().unwrap(), light);
        assert!(flats
            .apply(&ImageData::new(30, 25, 1, PixelType::F32))
            .is_err());
    }

    #[test]
    fn unusable_reference_and_invalid_pose_are_recoverable_errors() {
        assert!(TemporalFlats::from_reference(&mono(|_, _| 0.), None).is_err());
        let light = mono(|_, _| 1000.);
        let mut flats = TemporalFlats::from_reference(&light, None).unwrap();
        assert!(flats.observe(&light, shifted(f64::NAN)).is_err());
        let truncated = ImageData::from_bytes(20, 20, 1, PixelType::F32, vec![0; 3]);
        assert!(flats.apply(&truncated).is_err());
    }
    #[test]
    fn xtrans_colours_and_detector_pedestal_stay_distinct() {
        let pattern = ColorFilterArray::parse("GGRGGBGGBGGRBRGRBGGGBGGRGGRGGBRBGBRG").unwrap();
        let image = mono(|x, y| match pattern.color_at(x, y) {
            BayerColor::Red => 4000.,
            BayerColor::Green => 9000.,
            BayerColor::Blue => 3000.,
        });
        let flats = TemporalFlats::from_reference(&image, Some(pattern)).unwrap();
        let light =
            mono(|x, y| (x + y) as f32).with_range(crate::SampleRange::new(-100., 60000.).unwrap());
        assert_eq!(flats.apply(&light).unwrap().bytes(), light.bytes());
    }

    #[test]
    fn already_calibrated_path_never_applies_the_physical_flat_twice() {
        let lamp = mono(|x, y| 10000. * (1. - 0.08 * shadow(x, y, 66., 58.)));
        let raw = mono(|x, y| 1000. * (1. - 0.04 * shadow(x, y, 66., 58.)));
        let mut from_raw = TemporalFlats::from_reference(&lamp, None).unwrap();
        let mut from_calibrated = TemporalFlats::from_reference(&lamp, None).unwrap();
        let ordinary = from_raw.apply(&raw).unwrap();
        assert_eq!(
            from_calibrated.apply_residual(&ordinary).unwrap().bytes(),
            ordinary.bytes()
        );
        for pose in [shifted(0.), shifted(100.)] {
            for _ in 0..2 {
                from_raw.observe(&raw, pose).unwrap();
                from_calibrated.observe_calibrated(&ordinary, pose).unwrap();
            }
        }
        let a = from_raw.apply(&raw).unwrap().as_f32().unwrap();
        let b = from_calibrated
            .apply_residual(&ordinary)
            .unwrap()
            .as_f32()
            .unwrap();
        assert!(a.iter().zip(b).all(|(a, b)| (a - b).abs() < 0.001));
    }
    #[test]
    fn a_moving_sky_feature_at_a_known_dust_site_cannot_train_the_flat() {
        let lamp = mono(|x, y| 10000. * (1. - 0.06 * shadow(x, y, 66., 58.)));
        let mut flats = TemporalFlats::from_reference(&lamp, None).unwrap();
        let first = mono(|x, y| 1000. + 50. * shadow(x, y, 66., 58.));
        let second = mono(|x, y| 1000. + 50. * shadow(x, y, 166., 58.));
        for _ in 0..3 {
            flats.observe_calibrated(&first, shifted(0.)).unwrap();
            flats.observe_calibrated(&second, shifted(-100.)).unwrap();
        }
        assert_eq!(flats.apply_residual(&first).unwrap().bytes(), first.bytes());
    }
}
