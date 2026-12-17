//! Stars far out of focus, found as rings and measured across.
//!
//! Far from focus a star spreads into the image of the telescope's pupil: a
//! disc, with a hole where a secondary mirror blocks the middle. Its light is
//! spread over thousands of pixels, so each pixel sits near the noise and the
//! star detector finds nothing. Seen at a coarser scale the ring stands out,
//! and its outer diameter is the defocus distance divided by the focal ratio.
//!
//! The search bins the frame, flattens its background, smooths it, and keeps
//! the round, significant patches brighter than the sky. Dust shadows are
//! darker than the sky, so they are never kept. Each patch is measured by its
//! radial profile: the outer edge is where the light falls to half of the
//! ring's own level. Taking the ring's level as a median over its body, not
//! its brightest pixel, keeps a faint ring's edge where a bright one's is.
//!
//! A ring broken into knots by seeing and spider vanes is found whole at a
//! coarser level, which is why the search runs at three bin factors and keeps,
//! of any rings that overlap, the most significant.

use crate::background_extraction::{
    eval_poly, iterative_residual_fit, normalize_xy, poly_terms, Sample,
};
use crate::robust_stats::{median_in_place, median_of};

/// What the search keeps.
#[derive(Debug, Clone, PartialEq)]
pub struct RingSearchConfig {
    /// The smallest outer diameter, in frame pixels, worth calling a ring.
    /// Smaller defocused stars are the star detector's to measure.
    pub min_diameter_px: f64,
    /// Detection threshold on the smoothed frame, in its noise.
    pub threshold_sigma: f64,
    /// The least significance of a whole ring: its summed light over the
    /// noise that many pixels would carry.
    pub min_snr: f64,
    /// Fraction of each side left out at the frame's edges, where vignetting
    /// leaves the flattened background least reliable.
    pub edge_margin: f64,
}

impl Default for RingSearchConfig {
    fn default() -> Self {
        Self {
            min_diameter_px: 40.0,
            threshold_sigma: 3.0,
            min_snr: 15.0,
            edge_margin: 0.02,
        }
    }
}

/// One defocused star.
#[derive(Debug, Clone, PartialEq)]
pub struct DefocusRing {
    /// Center, in frame pixels.
    pub x: f64,
    pub y: f64,
    /// Outer diameter, in frame pixels.
    pub outer_diameter_px: f64,
    /// Summed light over the noise of as many pixels.
    pub snr: f64,
    /// Light in the middle over the ring's level: near 0 behind a central
    /// obstruction, near 1 for an unobstructed disc.
    pub center_fill: f64,
}

/// The rings of one frame.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct DefocusRings {
    /// Most significant first.
    pub rings: Vec<DefocusRing>,
    /// The frame's ring size: the median outer diameter of the rings at least
    /// half as significant as the best, and of those, of the ones showing a
    /// central obstruction's shadow when two or more do. `None` when there is
    /// no ring, or when fewer than half the rings agree with that size.
    pub diameter_px: Option<f64>,
}

/// Rings less than this fraction of the best ring's significance do not
/// size the frame: a faint ring's edge is the least certain.
const SIZING_SNR_FRACTION: f64 = 0.5;
/// How far, as a fraction, a ring's size may be from the frame's and still
/// agree with it.
const SIZE_AGREEMENT: f64 = 0.5;
/// A ring whose middle is darker than this fraction of its level shows a
/// central obstruction's shadow.
const SHADOWED_CENTER_FILL: f64 = 0.5;
/// Box smoothing radius, in binned pixels.
const SMOOTH_RADIUS: usize = 4;
/// Background tiles across the short side of the binned frame.
const BACKGROUND_TILES: usize = 12;
/// Degree of the sky surface: enough for vignetting's fall to the corners.
const SKY_DEGREE: usize = 4;
/// Tiles darker or brighter than the surface by this many of the tiles'
/// scatter are dust or rings, not sky.
const SKY_CLIP_LOW: f64 = 3.0;
const SKY_CLIP_HIGH: f64 = 2.0;
/// Binned frames below this on a side are too small to search.
const MIN_BINNED_SIDE: usize = 24;
/// The largest ring kept, as a fraction of the binned frame's short side.
const MAX_DIAMETER_FRACTION: f64 = 0.5;
/// A center brighter than this over the ring's level is a blob, not a
/// defocused star.
const MAX_CENTER_FILL: f64 = 1.5;

/// Find the defocused stars in a monochrome frame.
pub fn find_defocus_rings(
    pixels: &[u16],
    width: usize,
    height: usize,
    config: &RingSearchConfig,
) -> DefocusRings {
    if width == 0 || height == 0 || pixels.len() < width * height {
        return DefocusRings::default();
    }
    let base = height.min(width).div_ceil(1000).max(1);
    let levels: Vec<Level> = [base, base * 2, base * 4]
        .into_iter()
        .filter_map(|factor| Level::new(pixels, width, height, factor))
        .collect();
    // A ring is found at whichever level shows it, and always measured on the
    // finest: a coarse level's wide bins and smoothing blur its edge outward.
    let Some(finest) = levels.first() else {
        return DefocusRings::default();
    };
    let found: Vec<DefocusRing> = levels
        .iter()
        .flat_map(|level| level.rings(config, finest))
        .collect();
    let rings = keep_distinct(found);
    let diameter_px = frame_diameter(&rings);
    DefocusRings { rings, diameter_px }
}

/// Of rings that overlap, the most significant; most significant first.
fn keep_distinct(mut found: Vec<DefocusRing>) -> Vec<DefocusRing> {
    found.sort_by(|a, b| b.snr.total_cmp(&a.snr));
    let mut kept: Vec<DefocusRing> = Vec::new();
    for ring in found {
        let overlaps = kept.iter().any(|other| {
            let dx = ring.x - other.x;
            let dy = ring.y - other.y;
            let distance = (dx * dx + dy * dy).sqrt();
            distance < other.outer_diameter_px / 2.0 || distance < ring.outer_diameter_px / 2.0
        });
        if !overlaps {
            kept.push(ring);
        }
    }
    kept
}

fn frame_diameter(rings: &[DefocusRing]) -> Option<f64> {
    let best = rings.first()?.snr;
    let strong: Vec<&DefocusRing> = rings
        .iter()
        .filter(|ring| ring.snr >= SIZING_SNR_FRACTION * best)
        .collect();
    // Behind a central obstruction a lone ring shows the secondary's shadow;
    // two overlapping rings, measured as one, fill each other's hole and read
    // too large. Where rings show the shadow, they size the frame.
    let holed: Vec<&DefocusRing> = strong
        .iter()
        .copied()
        .filter(|ring| ring.center_fill < SHADOWED_CENTER_FILL)
        .collect();
    let sizing = if holed.len() >= 2 { holed } else { strong };
    let mut sizes: Vec<f64> = sizing.iter().map(|ring| ring.outer_diameter_px).collect();
    let size = median_in_place(&mut sizes);
    // Out of focus, every star is a ring of one size. A few round patches
    // of many sizes are clumps of stars near focus, not rings.
    let agreeing = rings
        .iter()
        .filter(|ring| (ring.outer_diameter_px / size - 1.0).abs() <= SIZE_AGREEMENT)
        .count();
    (2 * agreeing >= rings.len()).then_some(size)
}

/// The frame binned by `factor`, its background removed.
struct Level {
    factor: usize,
    width: usize,
    height: usize,
    /// Binned frame less its background.
    residual: Vec<f64>,
    /// Noise of one residual pixel.
    noise: f64,
}

impl Level {
    fn new(pixels: &[u16], width: usize, height: usize, factor: usize) -> Option<Self> {
        let bw = width / factor;
        let bh = height / factor;
        if bw < MIN_BINNED_SIDE || bh < MIN_BINNED_SIDE {
            return None;
        }
        let binned = bin(pixels, width, factor, bw, bh);
        let residual = subtract(&binned, &background(&binned, bw, bh));
        let noise = robust_sigma(&residual);
        (noise > 0.0).then_some(Self {
            factor,
            width: bw,
            height: bh,
            residual,
            noise,
        })
    }

    fn rings(&self, config: &RingSearchConfig, finest: &Level) -> Vec<DefocusRing> {
        let smoothed = box_smooth(&self.residual, self.width, self.height, SMOOTH_RADIUS);
        let threshold = config.threshold_sigma * robust_sigma(&smoothed);
        // A flat frame, or one whose noise could not be read.
        if threshold.is_nan() || threshold <= 0.0 {
            return Vec::new();
        }
        let mask: Vec<bool> = smoothed.iter().map(|value| *value > threshold).collect();
        let factor = self.factor as f64;
        let min_side = config.min_diameter_px / factor;
        let max_side = MAX_DIAMETER_FRACTION * self.width.min(self.height) as f64;
        let margin_x = (config.edge_margin * self.width as f64).ceil() as usize + 1;
        let margin_y = (config.edge_margin * self.height as f64).ceil() as usize + 1;
        let mut rings = Vec::new();
        for patch in patches(&mask, self.width, self.height) {
            let side_x = (patch.x1 - patch.x0 + 1) as f64;
            let side_y = (patch.y1 - patch.y0 + 1) as f64;
            let side = side_x.max(side_y);
            if side < min_side || side > max_side {
                continue;
            }
            let aspect = side_x / side_y;
            if !(0.6..=1.6).contains(&aspect) {
                continue;
            }
            let fill = patch.pixels.len() as f64 / (std::f64::consts::PI * (side / 2.0).powi(2));
            if !(0.25..=1.2).contains(&fill) {
                continue;
            }
            if patch.x0 < margin_x
                || patch.y0 < margin_y
                || patch.x1 + margin_x >= self.width
                || patch.y1 + margin_y >= self.height
            {
                continue;
            }
            let light: f64 = patch.pixels.iter().map(|&i| self.residual[i]).sum();
            let snr = light / (self.noise * (patch.pixels.len() as f64).sqrt());
            if snr < config.min_snr {
                continue;
            }
            let Some((cx, cy)) = self.centroid(&patch.pixels) else {
                continue;
            };
            let scale = factor / finest.factor as f64;
            let fx = (cx + 0.5) * scale - 0.5;
            let fy = (cy + 0.5) * scale - 0.5;
            let Some(profile) = finest.measure(fx, fy, side / 2.0 * scale) else {
                continue;
            };
            let finest_factor = finest.factor as f64;
            let outer_diameter_px = 2.0 * profile.edge * finest_factor;
            if outer_diameter_px < config.min_diameter_px {
                continue;
            }
            rings.push(DefocusRing {
                x: (fx + 0.5) * finest_factor,
                y: (fy + 0.5) * finest_factor,
                outer_diameter_px,
                snr,
                center_fill: profile.center_fill,
            });
        }
        rings
    }

    /// Light-weighted center of a patch, in binned pixels.
    fn centroid(&self, pixels: &[usize]) -> Option<(f64, f64)> {
        let (mut sum, mut sx, mut sy) = (0.0, 0.0, 0.0);
        for &i in pixels {
            let weight = self.residual[i].max(0.0);
            sum += weight;
            sx += weight * (i % self.width) as f64;
            sy += weight * (i / self.width) as f64;
        }
        (sum > 0.0).then(|| (sx / sum, sy / sum))
    }

    /// The ring's radial profile around (`cx`, `cy`), for a patch of radius
    /// `radius`, all in binned pixels.
    fn measure(&self, cx: f64, cy: f64, radius: f64) -> Option<RingProfile> {
        let reach = 2.2 * radius;
        let x0 = (cx - reach).floor().max(0.0) as usize;
        let y0 = (cy - reach).floor().max(0.0) as usize;
        let x1 = ((cx + reach).ceil() as usize).min(self.width - 1);
        let y1 = ((cy + reach).ceil() as usize).min(self.height - 1);
        let bins = (1.6 * radius) as usize + 1;
        let mut sums = vec![0.0; bins];
        let mut counts = vec![0usize; bins];
        let mut sky = Vec::new();
        for y in y0..=y1 {
            for x in x0..=x1 {
                let dx = x as f64 - cx;
                let dy = y as f64 - cy;
                let r = (dx * dx + dy * dy).sqrt();
                let value = self.residual[y * self.width + x];
                if r >= 1.6 * radius && r < reach {
                    sky.push(value);
                } else if r < 1.6 * radius {
                    let bin = r as usize;
                    if bin < bins {
                        sums[bin] += value;
                        counts[bin] += 1;
                    }
                }
            }
        }
        if sky.len() < 20 {
            return None;
        }
        // The ring's own sky, so a gradient the background left is not light.
        let local_sky = median_in_place(&mut sky);
        let profile: Vec<f64> = sums
            .iter()
            .zip(&counts)
            .map(|(sum, &count)| {
                if count == 0 {
                    0.0
                } else {
                    sum / count as f64 - local_sky
                }
            })
            .collect();
        let total: f64 = sums.iter().sum::<f64>() - local_sky * counts.iter().sum::<usize>() as f64;
        if total <= 0.0 {
            return None;
        }
        let smooth: Vec<f64> = (0..profile.len())
            .map(|i| {
                let lo = i.saturating_sub(1);
                let hi = (i + 1).min(profile.len() - 1);
                profile[lo..=hi].iter().sum::<f64>() / (hi - lo + 1) as f64
            })
            .collect();
        // The ring's level is the median over its body, taken first from the
        // detected patch's size and then again from the edge that level gives:
        // a faint ring's patch is wider than the ring, and its body from the
        // patch alone reaches into the fall and lowers the level.
        let mut body_radius = radius;
        let mut level = 0.0;
        let mut edge = 0.0;
        for _ in 0..2 {
            let body_from = (0.4 * body_radius) as usize;
            let body_to = ((0.9 * body_radius) as usize)
                .max(body_from + 1)
                .min(profile.len());
            if body_from >= body_to {
                return None;
            }
            level = median_of(&profile[body_from..body_to]);
            if level <= 0.0 {
                return None;
            }
            let half = 0.5 * level;
            // The last fall through half the ring's level, searched from outside.
            edge = (1..smooth.len()).rev().find_map(|i| {
                let inner = smooth[i - 1];
                let outer = smooth[i];
                (inner >= half && outer < half && i as f64 > 0.5 * body_radius)
                    .then(|| (i - 1) as f64 + (inner - half) / (inner - outer) + 0.5)
            })?;
            body_radius = edge;
        }
        let core_to = ((0.25 * radius) as usize).max(1).min(profile.len());
        let core = profile[..core_to].iter().sum::<f64>() / core_to as f64;
        let center_fill = core / level;
        (center_fill <= MAX_CENTER_FILL).then_some(RingProfile { edge, center_fill })
    }
}

struct RingProfile {
    /// Outer edge radius, in binned pixels.
    edge: f64,
    center_fill: f64,
}

fn subtract(values: &[f64], sky: &[f64]) -> Vec<f64> {
    values
        .iter()
        .zip(sky)
        .map(|(value, sky)| value - sky)
        .collect()
}

fn bin(pixels: &[u16], width: usize, factor: usize, bw: usize, bh: usize) -> Vec<f64> {
    let mut binned = vec![0.0; bw * bh];
    let scale = 1.0 / (factor * factor) as f64;
    for by in 0..bh {
        for bx in 0..bw {
            let mut sum = 0u64;
            for y in by * factor..(by + 1) * factor {
                let row = &pixels[y * width + bx * factor..y * width + (bx + 1) * factor];
                sum += row.iter().map(|&p| u64::from(p)).sum::<u64>();
            }
            binned[by * bw + bx] = sum as f64 * scale;
        }
    }
    binned
}

/// The sky: a smooth surface fitted to the medians of small tiles, with the
/// tiles a ring or a dust shadow lifts or darkens clipped from the fit. A
/// surface follows vignetting across the whole frame, where tiles large
/// enough to hold a ring would follow it only in steps; small tiles are
/// mostly sky, and those that are not stand out from the surface.
fn background(binned: &[f64], width: usize, height: usize) -> Vec<f64> {
    let tile = (width.min(height) / BACKGROUND_TILES).max(4);
    let tiles_x = (width / tile).max(1);
    let tiles_y = (height / tile).max(1);
    let mut medians = vec![0.0; tiles_x * tiles_y];
    let mut samples = Vec::with_capacity(tiles_x * tiles_y);
    for ty in 0..tiles_y {
        for tx in 0..tiles_x {
            let (x0, x1) = (tx * width / tiles_x, (tx + 1) * width / tiles_x);
            let (y0, y1) = (ty * height / tiles_y, (ty + 1) * height / tiles_y);
            let mut values: Vec<f64> = (y0..y1)
                .flat_map(|y| binned[y * width + x0..y * width + x1].iter().copied())
                .collect();
            let median = median_in_place(&mut values);
            medians[ty * tiles_x + tx] = median;
            samples.push(Sample {
                x: (x0 + x1) as f64 / 2.0,
                y: (y0 + y1) as f64 / 2.0,
                value: median,
            });
        }
    }
    let terms = poly_terms(SKY_DEGREE);
    if samples.len() > 2 * terms.len() {
        if let Ok(coeffs) = iterative_residual_fit(
            &mut samples,
            width,
            height,
            SKY_DEGREE,
            terms.len(),
            SKY_CLIP_LOW,
            SKY_CLIP_HIGH,
            0,
        ) {
            let (w, h) = (width as u32, height as u32);
            return (0..width * height)
                .map(|i| {
                    let (nx, ny) = normalize_xy((i % width) as f64, (i / width) as f64, w, h);
                    eval_poly(&coeffs, &terms, nx, ny)
                })
                .collect();
        }
    }
    interpolate_tiles(&medians, tiles_x, tiles_y, width, height)
}

/// The tile medians interpolated between tile centers, for a frame too small
/// or too uneven for a surface.
fn interpolate_tiles(
    medians: &[f64],
    tiles_x: usize,
    tiles_y: usize,
    width: usize,
    height: usize,
) -> Vec<f64> {
    let center = |index: usize, tiles: usize, side: usize| {
        (index as f64 + 0.5) * side as f64 / tiles as f64 - 0.5
    };
    let mut sky = vec![0.0; width * height];
    for y in 0..height {
        let (ty0, ty1, wy) = between(y as f64, tiles_y, |i| center(i, tiles_y, height));
        for x in 0..width {
            let (tx0, tx1, wx) = between(x as f64, tiles_x, |i| center(i, tiles_x, width));
            let top = medians[ty0 * tiles_x + tx0] * (1.0 - wx) + medians[ty0 * tiles_x + tx1] * wx;
            let bottom =
                medians[ty1 * tiles_x + tx0] * (1.0 - wx) + medians[ty1 * tiles_x + tx1] * wx;
            sky[y * width + x] = top * (1.0 - wy) + bottom * wy;
        }
    }
    sky
}

/// The two tiles either side of `at`, and the weight of the second; held
/// flat beyond the outer tile centers.
fn between(at: f64, tiles: usize, center: impl Fn(usize) -> f64) -> (usize, usize, f64) {
    if tiles == 1 || at <= center(0) {
        return (0, 0, 0.0);
    }
    if at >= center(tiles - 1) {
        return (tiles - 1, tiles - 1, 0.0);
    }
    let mut i = 0;
    while center(i + 1) < at {
        i += 1;
    }
    let (c0, c1) = (center(i), center(i + 1));
    (i, i + 1, (at - c0) / (c1 - c0))
}

/// Mean over a (2r+1)² box, the box clipped at the frame's edges.
fn box_smooth(values: &[f64], width: usize, height: usize, radius: usize) -> Vec<f64> {
    let stride = width + 1;
    let mut integral = vec![0.0; stride * (height + 1)];
    for y in 0..height {
        let mut row = 0.0;
        for x in 0..width {
            row += values[y * width + x];
            integral[(y + 1) * stride + x + 1] = integral[y * stride + x + 1] + row;
        }
    }
    let mut out = vec![0.0; width * height];
    for y in 0..height {
        let y0 = y.saturating_sub(radius);
        let y1 = (y + radius + 1).min(height);
        for x in 0..width {
            let x0 = x.saturating_sub(radius);
            let x1 = (x + radius + 1).min(width);
            let sum = integral[y1 * stride + x1]
                - integral[y0 * stride + x1]
                - integral[y1 * stride + x0]
                + integral[y0 * stride + x0];
            out[y * width + x] = sum / ((y1 - y0) * (x1 - x0)) as f64;
        }
    }
    out
}

/// 1.4826 times the median absolute deviation, on every fourth pixel.
fn robust_sigma(values: &[f64]) -> f64 {
    let mut sample: Vec<f64> = values.iter().step_by(4).copied().collect();
    if sample.is_empty() {
        return 0.0;
    }
    let center = median_in_place(&mut sample);
    let mut deviations: Vec<f64> = sample.iter().map(|value| (value - center).abs()).collect();
    1.4826 * median_in_place(&mut deviations)
}

/// A connected patch of the mask: its pixel indices and bounding box.
struct Patch {
    pixels: Vec<usize>,
    x0: usize,
    y0: usize,
    x1: usize,
    y1: usize,
}

/// The mask's 8-connected patches.
fn patches(mask: &[bool], width: usize, height: usize) -> Vec<Patch> {
    let mut seen = vec![false; mask.len()];
    let mut out = Vec::new();
    let mut stack = Vec::new();
    for start in 0..mask.len() {
        if !mask[start] || seen[start] {
            continue;
        }
        seen[start] = true;
        stack.push(start);
        let mut patch = Patch {
            pixels: Vec::new(),
            x0: usize::MAX,
            y0: usize::MAX,
            x1: 0,
            y1: 0,
        };
        while let Some(i) = stack.pop() {
            let (x, y) = (i % width, i / width);
            patch.pixels.push(i);
            patch.x0 = patch.x0.min(x);
            patch.y0 = patch.y0.min(y);
            patch.x1 = patch.x1.max(x);
            patch.y1 = patch.y1.max(y);
            for ny in y.saturating_sub(1)..=(y + 1).min(height - 1) {
                for nx in x.saturating_sub(1)..=(x + 1).min(width - 1) {
                    let j = ny * width + nx;
                    if mask[j] && !seen[j] {
                        seen[j] = true;
                        stack.push(j);
                    }
                }
            }
        }
        out.push(patch);
    }
    out
}

#[cfg(test)]
mod tests;
