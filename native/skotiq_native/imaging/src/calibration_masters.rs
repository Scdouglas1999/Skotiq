//! Calibration masters: the bias / dark / flat combiner, master-flat
//! construction, and cosmetic (hot/cold pixel) correction.
//!
//! [`calibration.rs`](crate::calibration) applies masters;
//! [`calibration_master_stream`](crate::calibration_master_stream) builds dark
//! and bias masters from files on disk. Here:
//!
//! - [`combine_master_frames`] combines a stack of frames in memory through
//!   [`integrate_columns`], normalizing a flat to unit mean.
//! - [`build_master_flat`] combines raw flats with [`MasterFrameKind::Flat`].
//! - defect *correction* goes through
//!   [`correct_u16_slice`](crate::defect_map::correct_u16_slice), the same
//!   neighbourhood-median repair the live capture path uses.
//!
//! ## Master flat
//!
//! A raw flat carries the same additive pedestal as any other frame (bias +,
//! for non-negligible flat exposures, dark current). Before combining we
//! subtract that pedestal — a master bias for snap flats, or a master
//! *dark-flat* (a dark taken at the flat's exposure/temperature) for longer
//! flats. The combine then normalises to mean 1.0 so dividing a light by it
//! ([`calibrate_frame_f32`](crate::calibration::calibrate_frame_f32)) is a
//! pure illumination correction.
//!
//! ## Cosmetic correction
//!
//! Two entry points, both reusing `defect_map.rs`:
//!
//! - [`build_defect_map_from_master_dark`] turns an *already combined* master
//!   dark (single frame) into a [`DefectMap`] with a robust MAD/σ outlier test.
//!   This is the "I only kept the master, not the individual darks" path.
//! - [`cosmetic_correct_transient`] repairs a single light frame against a
//!   *self-derived* local outlier test (no master dark needed) — it flags
//!   pixels that deviate hugely from their local neighbourhood median (hot
//!   *and* cold) and repairs them by the same neighbourhood median. This is
//!   the per-light cosmic-ray / residual-hot-pixel safety net for the cases
//!   where no defect map is available.

use crate::defect_map::{correct_u16_slice, CorrectionMethod, DefectMap, KernelSize};
use crate::integration::{integrate_columns, Combine, IntegrationConfig, IntegrationFrame, Reject};
use crate::robust_stats::{median_in_place, median_of, MAD_TO_SIGMA};
use crate::{calibration::CalibrationError, ImageData, PixelType};
use rayon::prelude::*;

/// What kind of master frame we are building.
///
/// The kind controls the post-combine behaviour:
/// - `Light`, `Bias` and `Dark`: take the combined value as-is (no normalization).
/// - `Flat`: normalise so the *mean* of the master equals 1.0 for `F32`
///   output or `32768` for `U16` output. Normalising is required because
///   the light/flat division step assumes the flat has unit mean; an
///   un-normalised flat would otherwise rescale the light frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MasterFrameKind {
    Light,
    Bias,
    Dark,
    Flat,
}

impl MasterFrameKind {
    pub const ALL: [Self; 4] = [Self::Light, Self::Bias, Self::Dark, Self::Flat];

    pub fn as_str(&self) -> &'static str {
        match self {
            MasterFrameKind::Light => "LIGHT",
            MasterFrameKind::Bias => "BIAS",
            MasterFrameKind::Dark => "DARK",
            MasterFrameKind::Flat => "FLAT",
        }
    }

    /// The `IMAGETYP` a Skotiq master of this kind is written with. Files on
    /// disk carry these spellings, and other tools file masters by them.
    pub fn image_type(self) -> &'static str {
        match self {
            MasterFrameKind::Light => "MASTER_LIGHT",
            MasterFrameKind::Bias => "Master Bias",
            MasterFrameKind::Dark => "Master Dark",
            MasterFrameKind::Flat => "FLAT",
        }
    }
}

/// How to combine the input frames pixel-by-pixel.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum CombineMethod {
    /// Arithmetic mean of all input values. Lowest noise, but a single
    /// transient (cosmic ray, satellite trail, hot pixel pop) propagates
    /// into the master.
    Mean,
    /// Per-pixel median. Robust to single-frame outliers; the default for
    /// bias and dark masters and the recommended fallback for flats when
    /// the user can't afford the cost of sigma clipping.
    Median,
    /// Iterative sigma clipping. For each pixel, compute mean & stddev,
    /// reject samples outside `kappa * sigma`, repeat for `iterations`,
    /// take the final mean. Preferred for >10 frames; rejects single-frame
    /// transients without the full bias of the median.
    SigmaClip { kappa: f64, iterations: u32 },
}

impl CombineMethod {
    pub fn as_str(&self) -> String {
        match self {
            CombineMethod::Mean => "MEAN".to_string(),
            CombineMethod::Median => "MEDIAN".to_string(),
            CombineMethod::SigmaClip { kappa, iterations } => {
                format!("SIGMA_CLIP({:.2}, {})", kappa, iterations)
            }
        }
    }
}

/// Pixel type preference for the produced master frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MasterOutputType {
    /// 16-bit unsigned integer (legacy calibration pipelines). For flats,
    /// mean is rescaled to 32768 ADU (half-scale) so division still uses
    /// the existing u16 divide path.
    U16,
    /// 32-bit float. Preferred for flats (no quantisation loss when
    /// normalised to mean 1.0) and for sigma-clipped masters.
    F32,
}

/// A combined master calibration frame plus the metadata describing how
/// it was built. Stored so downstream calibration knows which combine
/// method was used and how many frames contributed.
#[derive(Debug, Clone)]
pub struct MasterFrame {
    pub image: ImageData,
    pub kind: MasterFrameKind,
    pub frame_count: u32,
    pub method: CombineMethod,
    /// The final output pixel type. Mirrors `image.pixel_type` for
    /// quick inspection without unpacking `image`.
    pub output_type: MasterOutputType,
    /// Mean pixel value of the combined master. For flats this is the
    /// pre-normalisation mean; useful for diagnostics and FITS metadata.
    pub input_mean: f64,
    /// Mean pixel value AFTER normalisation (only meaningful for flats;
    /// equals `input_mean` for bias/dark since they are not normalised).
    pub output_mean: f64,
}

/// Peak size of the decoded `f64` working set, across all frames, for one band
/// of rows.
///
/// Why bands: per-column statistics need no more than the rows currently being
/// combined, so frames are decoded a band at a time and peak residency is this
/// constant instead of a multiple of the sensor. Decoding every frame to `f64`
/// up front costs `frames.len() × pixels × 8` bytes — 5.8 GB for 30 darks off a
/// 24 MP sensor, on top of the caller's own `u16` copies.
const BAND_BUDGET_BYTES: usize = 32 * 1024 * 1024;

/// Combine a stack of calibration frames into a single master frame.
///
/// Validation: returns `Err` for an empty input, mismatched dimensions /
/// channel counts, or any unsupported pixel type. We deliberately *do not*
/// fall back silently — a calibration master built from heterogeneous
/// frames would silently corrupt every science frame it touches downstream.
///
/// Output pixel type:
/// - `MasterOutputType::U16`: values are clamped to `[0, 65535]` and rounded.
///   For flats this means the *normalised* master has a target mean of 32768
///   (half-scale) so existing u16 calibration code paths still divide
///   correctly.
/// - `MasterOutputType::F32`: values stored without quantisation. For flats
///   the normalised master has a target mean of 1.0.
pub fn combine_master_frames(
    frames: &[ImageData],
    kind: MasterFrameKind,
    method: CombineMethod,
    output_type: MasterOutputType,
) -> Result<MasterFrame, String> {
    let row_samples = frames
        .first()
        .map(|f| (f.width as usize) * (f.channels as usize))
        .unwrap_or(0);
    let bytes_per_row = row_samples.saturating_mul(frames.len()).saturating_mul(8);
    let band_rows = BAND_BUDGET_BYTES
        .checked_div(bytes_per_row)
        .unwrap_or(1)
        .max(1);
    combine_master_frames_banded(frames, kind, method, output_type, band_rows)
}

/// [`combine_master_frames`] with an explicit band height, so the banding can
/// be exercised at every boundary without synthesising a multi-gigabyte stack.
fn combine_master_frames_banded(
    frames: &[ImageData],
    kind: MasterFrameKind,
    method: CombineMethod,
    output_type: MasterOutputType,
    band_rows: usize,
) -> Result<MasterFrame, String> {
    if frames.is_empty() {
        return Err(format!(
            "combine_master_frames: cannot build {} master from zero frames",
            kind.as_str()
        ));
    }

    let first = &frames[0];
    if first.is_empty() {
        return Err("combine_master_frames: first frame is empty".to_string());
    }

    let width = first.width;
    let height = first.height;
    let channels = first.channels;
    let pixel_type = first.pixel_type;

    if !matches!(pixel_type, PixelType::U16 | PixelType::F32) {
        return Err(format!(
            "combine_master_frames: unsupported input pixel type {:?}; only U16 and F32 are accepted",
            pixel_type
        ));
    }

    for (i, frame) in frames.iter().enumerate() {
        if frame.is_empty() {
            return Err(format!("combine_master_frames: frame {} is empty", i));
        }
        if frame.width != width || frame.height != height {
            return Err(format!(
                "combine_master_frames: frame {} dimensions {}x{} don't match first frame {}x{}",
                i, frame.width, frame.height, width, height
            ));
        }
        if frame.channels != channels {
            return Err(format!(
                "combine_master_frames: frame {} channel count {} doesn't match first frame {}",
                i, frame.channels, channels
            ));
        }
        if frame.pixel_type != pixel_type {
            return Err(format!(
                "combine_master_frames: frame {} pixel type {:?} doesn't match first frame {:?}",
                i, frame.pixel_type, pixel_type
            ));
        }
    }

    if let CombineMethod::SigmaClip { kappa, iterations } = method {
        if !(kappa.is_finite() && kappa > 0.0) {
            return Err(format!(
                "combine_master_frames: invalid sigma-clip kappa {} (must be > 0 and finite)",
                kappa
            ));
        }
        if iterations == 0 {
            return Err("combine_master_frames: sigma-clip iterations must be >= 1".to_string());
        }
    }

    let row_samples = (width as usize) * (channels as usize);
    let pixel_count = row_samples * (height as usize);
    let sample_bytes = pixel_type.byte_size();
    for (i, frame) in frames.iter().enumerate() {
        if frame.bytes().len() < pixel_count * sample_bytes {
            return Err(format!(
                "combine_master_frames: frame {} holds {} bytes but {}x{}x{} {:?} needs {}",
                i,
                frame.bytes().len(),
                width,
                height,
                channels,
                pixel_type,
                pixel_count * sample_bytes
            ));
        }
    }

    // Per-pixel combine, one band of rows at a time
    // The statistics themselves live in `integration::integrate_columns`: it is
    // the same population-wide rejector, row-parallel with a reused scratch
    // column instead of a heap allocation per output pixel.
    let (combine, reject, iteration_limit) = match method {
        CombineMethod::Mean => (Combine::Mean, Reject::None, 0),
        CombineMethod::Median => (Combine::Median, Reject::None, 0),
        CombineMethod::SigmaClip { kappa, iterations } => (
            Combine::Mean,
            Reject::SigmaClip {
                low: kappa,
                high: kappa,
            },
            iterations as usize,
        ),
    };
    let config = IntegrationConfig {
        combine,
        reject,
        // `integrate_columns` hands back raw f64; the output type below is
        // applied here, after the flat normalisation.
        output_type: PixelType::F32,
        generate_rejection_map: false,
        generate_weight_map: false,
        min_coverage: 1,
    };

    let band_rows = band_rows.clamp(1, (height as usize).max(1));
    let mut combined: Vec<f64> = Vec::with_capacity(pixel_count);
    let mut band: Vec<Vec<f64>> = vec![Vec::new(); frames.len()];
    let mut row = 0usize;
    while row < height as usize {
        let rows = band_rows.min(height as usize - row);
        let start = row * row_samples;
        let count = rows * row_samples;
        for (buffer, frame) in band.iter_mut().zip(frames) {
            frame.samples_f64_into(start, count, buffer);
        }
        let borrowed: Vec<IntegrationFrame<'_>> = band
            .iter()
            .map(|pixels| IntegrationFrame {
                pixels,
                weight: 1.0,
                coverage: None,
            })
            .collect();
        let columns = integrate_columns(
            &borrowed,
            width,
            rows as u32,
            channels,
            &config,
            iteration_limit,
        )
        .map_err(|e| format!("combine_master_frames: {e}"))?;
        combined.extend_from_slice(&columns.master);
        row += rows;
    }

    // Compute mean BEFORE normalisation
    let input_sum: f64 = combined.par_iter().sum();
    let input_mean = input_sum / combined.len() as f64;

    // Normalise flats only
    let (final_pixels, output_mean) = match kind {
        MasterFrameKind::Flat => {
            if !input_mean.is_finite() || input_mean <= 0.0 {
                return Err(format!(
                    "combine_master_frames: cannot normalise flat — pre-normalisation mean is {} (must be > 0)",
                    input_mean
                ));
            }
            // For F32 output we target a normalised mean of 1.0.
            // For U16 output we target 32768 so the existing u16 divide-by-flat
            // path (which divides by `flat_pixel / flat_mean`) still operates
            // on values that fit in the [0, 65535] range without saturating.
            let target_mean = match output_type {
                MasterOutputType::F32 => 1.0,
                MasterOutputType::U16 => 32768.0,
            };
            let scale = target_mean / input_mean;
            let scaled: Vec<f64> = combined.par_iter().map(|&v| v * scale).collect();
            (scaled, target_mean)
        }
        MasterFrameKind::Light | MasterFrameKind::Bias | MasterFrameKind::Dark => {
            (combined, input_mean)
        }
    };

    let image = match output_type {
        MasterOutputType::U16 => {
            let u16_data: Vec<u16> = final_pixels
                .par_iter()
                .map(|&v| v.round().clamp(0.0, 65535.0) as u16)
                .collect();
            ImageData::from_u16(width, height, channels, &u16_data)
        }
        MasterOutputType::F32 => {
            let f32_data: Vec<f32> = final_pixels.par_iter().map(|&v| v as f32).collect();
            ImageData::from_f32(width, height, channels, &f32_data)
        }
    };

    Ok(MasterFrame {
        image,
        kind,
        frame_count: frames.len() as u32,
        method,
        output_type,
        input_mean,
        output_mean,
    })
}

/// Errors specific to master-flat / cosmetic-correction construction.
#[derive(Debug, Clone)]
pub enum MasterCalibrationError {
    EmptyFlatStack,
    /// A pedestal frame (bias / dark-flat) did not match the flat geometry.
    Calibration(CalibrationError),
    /// The underlying `combine_master_frames` rejected the stack (mismatched
    /// dimensions, unsupported pixel type, degenerate flat mean, …). The
    /// inner string is the combiner's own diagnostic.
    Combine(String),
    UnsupportedPixelType {
        pixel_type: PixelType,
    },
    BufferLengthMismatch {
        expected: usize,
        actual: usize,
    },
    InvalidParameter(String),
}

impl std::fmt::Display for MasterCalibrationError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            MasterCalibrationError::EmptyFlatStack => {
                write!(f, "cannot build a master flat from zero flat frames")
            }
            MasterCalibrationError::Calibration(e) => {
                write!(f, "flat pedestal subtraction failed: {}", e)
            }
            MasterCalibrationError::Combine(msg) => write!(f, "flat combine failed: {}", msg),
            MasterCalibrationError::UnsupportedPixelType { pixel_type } => write!(
                f,
                "cosmetic correction only supports U16 frames, got {:?}",
                pixel_type
            ),
            MasterCalibrationError::BufferLengthMismatch { expected, actual } => write!(
                f,
                "frame buffer length mismatch: expected {} bytes, got {}",
                expected, actual
            ),
            MasterCalibrationError::InvalidParameter(msg) => {
                write!(f, "invalid parameter: {}", msg)
            }
        }
    }
}

impl std::error::Error for MasterCalibrationError {}

impl From<CalibrationError> for MasterCalibrationError {
    fn from(e: CalibrationError) -> Self {
        MasterCalibrationError::Calibration(e)
    }
}

/// Configuration for [`build_master_flat`].
#[derive(Debug, Clone, Copy)]
pub struct MasterFlatConfig {
    /// How to combine the pedestal-subtracted flats. Defaults (via
    /// [`Default`]) to sigma-clipping, which rejects the odd dust-mote shift
    /// or stray light gradient on an individual flat. Median is a robust
    /// fallback when the flat count is small.
    pub method: CombineMethod,
    /// Output pixel type for the master flat. `F32` (the default) keeps the
    /// unit-mean normalisation lossless; `U16` targets a mean of 32768 so the
    /// legacy u16 divide-by-flat path still works.
    pub output_type: MasterOutputType,
}

impl Default for MasterFlatConfig {
    fn default() -> Self {
        MasterFlatConfig {
            // 3-sigma, 5 iterations is a sane flat-field default: aggressive
            // enough to drop a contaminated flat, gentle enough not to bias the
            // illumination profile.
            method: CombineMethod::SigmaClip {
                kappa: 3.0,
                iterations: 5,
            },
            output_type: MasterOutputType::F32,
        }
    }
}

/// Build a master flat from a stack of raw flat frames.
///
/// Pipeline:
/// 1. Subtract the pedestal (`bias_or_dark_flat`) from each raw flat in
///    floating point and scale the result to unit median
///    ([`normalize_raw_flat`]). Pass a master **bias** for short flats, or a
///    master **dark-flat** for longer sky/panel flats. `None` skips pedestal
///    subtraction (acceptable only when the flats are already
///    pedestal-corrected). Because every frame is scaled to its own median,
///    flats of different exposure combine correctly.
/// 2. Combine the normalized flats with [`combine_master_frames`] using
///    [`MasterFrameKind::Flat`], which normalises the combined result to
///    **unit mean** (1.0 for `F32`, 32768 for `U16`).
///
/// The returned [`MasterFrame`] reports the raw flats' mean median level
/// (`input_mean`) and the post-normalisation mean (`output_mean`, ≈ the target
/// mean), which the integration layer surfaces as a flat-quality diagnostic.
///
/// Errors fail closed: a zero-length stack, a geometry/type mismatch between a
/// flat and the pedestal, or a degenerate (≤ 0) flat mean all return an error
/// rather than silently emitting a flat that would corrupt every light it
/// divides.
pub fn build_master_flat(
    flats: &[ImageData],
    bias_or_dark_flat: Option<&ImageData>,
    config: MasterFlatConfig,
) -> Result<MasterFrame, MasterCalibrationError> {
    if flats.is_empty() {
        return Err(MasterCalibrationError::EmptyFlatStack);
    }

    let mut levels = Vec::with_capacity(flats.len());
    let mut normalized = Vec::with_capacity(flats.len());
    for flat in flats {
        let (frame, level) = normalize_raw_flat(flat, bias_or_dark_flat)?;
        levels.push(level);
        normalized.push(frame);
    }
    let mut master = combine_master_frames(
        &normalized,
        MasterFrameKind::Flat,
        config.method,
        config.output_type,
    )
    .map_err(MasterCalibrationError::Combine)?;
    // The combined frames are unit-median, so the illumination level the
    // caller reports is the raw flats' own mean level.
    master.input_mean = levels.iter().sum::<f64>() / levels.len() as f64;
    Ok(master)
}

/// Subtract the pedestal from a raw flat in floating point and divide it by its
/// own median (per channel), returning the unit-median `F32` frame and the
/// median level it had.
///
/// Flats exposed for different times, or under a changing sky or panel, differ
/// only by a scale factor once the pedestal is gone. PixInsight integrates flats
/// with multiplicative normalization for this reason; without it, rejection
/// compares frames of different brightness and the combine is weighted toward
/// the brightest. Integer subtraction would also clip noise at zero.
pub fn normalize_raw_flat(
    flat: &ImageData,
    pedestal: Option<&ImageData>,
) -> Result<(ImageData, f64), MasterCalibrationError> {
    let cal = crate::calibration::FloatCalibration {
        bias: pedestal,
        ..Default::default()
    };
    let corrected = crate::calibration::calibrate_frame_f32(flat, &cal)?;
    let channels = (corrected.channels as usize).max(1);
    let mut samples = corrected.samples_f64();
    let stride = (samples.len() / (2_000_000 * channels)).max(1) * channels;
    let medians: Vec<f64> = (0..channels)
        .map(|c| {
            let mut v: Vec<f64> = samples
                .iter()
                .skip(c)
                .step_by(stride)
                .copied()
                .filter(|v| v.is_finite())
                .collect();
            if v.is_empty() {
                return 0.0;
            }
            let mid = v.len() / 2;
            *v.select_nth_unstable_by(mid, f64::total_cmp).1
        })
        .collect();
    if medians.iter().any(|m| !(m.is_finite() && *m > 0.0)) {
        return Err(MasterCalibrationError::InvalidParameter(format!(
            "a flat has no positive median after the pedestal is removed (median {medians:?})"
        )));
    }
    for (i, v) in samples.iter_mut().enumerate() {
        *v /= medians[i % channels];
    }
    let level = medians.iter().sum::<f64>() / channels as f64;
    let data: Vec<f32> = samples.iter().map(|&v| v as f32).collect();
    Ok((
        ImageData::from_f32(corrected.width, corrected.height, corrected.channels, &data),
        level,
    ))
}

/// Fraction of the frame's typical row (or column) level below which a whole
/// row (or column) counts as a band. Vignetting dims the corners, but the
/// median along a full row or column stays well above half the frame's.
const FLAT_BAND_LEVEL: f64 = 0.5;

/// Rows or columns whose median response falls far below the frame's: a
/// shutter band, a truncated readout, or an obstruction across the sensor.
///
/// Returns a description of the banded rows and columns, or `None` for a
/// clean flat. Works on raw and normalized flats alike because it compares the
/// frame with itself.
pub fn flat_bands(image: &ImageData) -> Option<String> {
    let (w, h) = (image.width as usize, image.height as usize);
    let c = (image.channels as usize).max(1);
    if w < 8 || h < 8 {
        return None;
    }
    let samples = image.samples_f64();
    let at = |x: usize, y: usize| -> f64 {
        let base = (y * w + x) * c;
        samples[base..base + c].iter().sum::<f64>() / c as f64
    };
    let median = |mut v: Vec<f64>| -> f64 {
        v.retain(|x| x.is_finite());
        if v.is_empty() {
            return 0.0;
        }
        let mid = v.len() / 2;
        *v.select_nth_unstable_by(mid, f64::total_cmp).1
    };
    let profile = |len: usize, across: usize, value: &dyn Fn(usize, usize) -> f64| -> Vec<f64> {
        let (start, end) = (across / 10, across - across / 10);
        let step = ((end - start) / 512).max(1);
        (0..len)
            .map(|i| median((start..end).step_by(step).map(|j| value(i, j)).collect()))
            .collect()
    };
    let rows = profile(h, w, &|y, x| at(x, y));
    let cols = profile(w, h, &|x, y| at(x, y));
    let describe = |profile: &[f64], what: &str| -> Option<String> {
        let typical = median(profile.to_vec());
        if typical <= 0.0 {
            return None;
        }
        let mut runs: Vec<(usize, usize)> = Vec::new();
        for (i, &v) in profile.iter().enumerate() {
            if v < FLAT_BAND_LEVEL * typical {
                match runs.last_mut() {
                    Some((_, end)) if *end + 1 == i => *end = i,
                    _ => runs.push((i, i)),
                }
            }
        }
        if runs.is_empty() {
            return None;
        }
        let count: usize = runs.iter().map(|(a, b)| b - a + 1).sum();
        let shown: Vec<String> = runs
            .iter()
            .take(3)
            .map(|(a, b)| {
                if a == b {
                    format!("{a}")
                } else {
                    format!("{a}-{b}")
                }
            })
            .collect();
        Some(format!(
            "{count} {what} below half the typical level ({}{})",
            shown.join(", "),
            if runs.len() > 3 { ", ..." } else { "" }
        ))
    };
    let found: Vec<String> = [describe(&rows, "rows"), describe(&cols, "columns")]
        .into_iter()
        .flatten()
        .collect();
    (!found.is_empty()).then(|| found.join("; "))
}

/// Sigma multiplier for the master-dark hot/cold outlier test. A pixel whose
/// dark level deviates from the frame median by more than this many robust σ
/// (estimated from the MAD) is flagged defective. 5σ on a MAD-derived sigma is
/// conservative — it catches genuine stuck/hot/cold pixels without flagging the
/// shoulders of the dark-current distribution.
const MASTER_DARK_SIGMA_K: f64 = 5.0;

/// Build a [`DefectMap`] directly from a single, already-combined **master
/// dark** (or master bias).
///
/// Unlike [`build_defect_map`](crate::defect_map::build_defect_map), which
/// needs the *stack* of individual darks (to apply a per-frame consistency
/// vote), this works from one master frame for the common "I archived the
/// master but not the subs" case. It flags both hot pixels (dark level far
/// above the median) and cold/dead pixels (far below), using a robust
/// MAD-derived σ so a handful of genuine defects can't inflate the threshold
/// enough to mask themselves.
///
/// Only `U16` masters are supported (the on-disk defect-map format and the
/// repair paths are u16). `temperature_bucket_decicelsius` is recorded in the
/// returned map so it can be filed in the temperature-keyed library.
pub fn build_defect_map_from_master_dark(
    master_dark: &ImageData,
    temperature_bucket_decicelsius: i16,
) -> Result<DefectMap, MasterCalibrationError> {
    if master_dark.pixel_type != PixelType::U16 {
        return Err(MasterCalibrationError::UnsupportedPixelType {
            pixel_type: master_dark.pixel_type,
        });
    }
    let pixels = master_dark
        .as_u16()
        .ok_or(MasterCalibrationError::UnsupportedPixelType {
            pixel_type: master_dark.pixel_type,
        })?;
    let expected = (master_dark.width as usize)
        * (master_dark.height as usize)
        * (master_dark.channels as usize);
    if pixels.len() != expected {
        return Err(MasterCalibrationError::BufferLengthMismatch {
            expected: expected * 2,
            actual: master_dark.bytes().len(),
        });
    }
    if pixels.is_empty() {
        return Err(MasterCalibrationError::EmptyFlatStack);
    }

    // Robust statistics: median and MAD over the whole frame.
    let levels: Vec<f64> = pixels.iter().map(|&v| f64::from(v)).collect();
    let median = median_of(&levels);
    let mut abs_dev: Vec<f64> = levels.iter().map(|v| (v - median).abs()).collect();
    let mad = median_in_place(&mut abs_dev).max(1.0e-9);
    let sigma = (mad * MAD_TO_SIGMA).max(1.0e-9);

    let upper = median + MASTER_DARK_SIGMA_K * sigma;
    let lower = median - MASTER_DARK_SIGMA_K * sigma;

    let width = master_dark.width;
    let height = master_dark.height;
    let channels = master_dark.channels as usize;
    let mut map = DefectMap::empty(width, height, temperature_bucket_decicelsius);

    // A pixel is flagged if it is an outlier in ANY channel. The defect map is
    // a single spatial bitmap (it has no channel dimension), so the most
    // conservative behaviour is to repair a (x,y) location if any channel there
    // is broken.
    let w = width as usize;
    for y in 0..height {
        for x in 0..width {
            let base = ((y as usize) * w + (x as usize)) * channels;
            let mut defective = false;
            for c in 0..channels {
                let v = pixels[base + c] as f64;
                if v > upper || v < lower {
                    defective = true;
                    break;
                }
            }
            if defective {
                map.mark_defective(x, y);
            }
        }
    }

    Ok(map)
}

/// Configuration for [`cosmetic_correct_transient`].
#[derive(Debug, Clone, Copy)]
pub struct CosmeticConfig {
    /// Multiplier on the local robust σ above which a pixel is treated as hot.
    /// PixInsight's CosmeticCorrection "hot sigma" knob; 3.0 is a sensible
    /// default that repairs cosmic rays / residual hot pixels without chewing
    /// stars (stars span several pixels, so neighbours are also bright and the
    /// local σ rises with them).
    pub hot_sigma: f64,
    /// Multiplier on the local robust σ below which a pixel is treated as cold.
    pub cold_sigma: f64,
    /// Kernel diameter (3, 5 or 7) for the local-median statistic and repair.
    pub kernel: KernelSize,
    /// Replacement method for repaired pixels.
    pub method: CorrectionMethod,
}

impl Default for CosmeticConfig {
    fn default() -> Self {
        CosmeticConfig {
            hot_sigma: 3.0,
            cold_sigma: 3.0,
            kernel: KernelSize::default(),
            method: CorrectionMethod::Median,
        }
    }
}

/// Report from a transient cosmetic-correction pass.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct CosmeticReport {
    /// Pixels flagged and repaired as hot (local-bright outliers).
    pub hot_repaired: u32,
    /// Pixels flagged and repaired as cold (local-dark outliers).
    pub cold_repaired: u32,
}

impl CosmeticReport {
    pub fn total(&self) -> u32 {
        self.hot_repaired + self.cold_repaired
    }
}

/// Repair a single light frame against a **self-derived** local-outlier test —
/// no master dark or pre-built defect map required.
///
/// For every pixel we compute the median of its local neighbourhood (the
/// configured kernel) and a robust σ from the neighbourhood MAD. A pixel that
/// sits more than `hot_sigma · σ` above, or `cold_sigma · σ` below, the local
/// median is flagged. The flag is *spatial* (channel-agnostic, like the defect
/// map), and the set of flagged pixels is then repaired by the same
/// neighbourhood-median engine used at capture time
/// ([`correct_u16_slice`]) so the repair behaviour is identical and tested.
///
/// This is the per-light cosmic-ray / residual-hot-pixel safety net for the
/// integration pre-pass when no defect map exists. It is intentionally
/// conservative: detection uses the *local* statistic so it does not flag real
/// extended structure (stars, galaxy cores) where neighbours are bright too.
///
/// Only `U16` frames are supported. The frame is corrected in place and the
/// report records how many hot / cold pixels were repaired.
pub fn cosmetic_correct_transient(
    frame: &mut ImageData,
    config: CosmeticConfig,
) -> Result<CosmeticReport, MasterCalibrationError> {
    if !matches!(frame.pixel_type, PixelType::U16 | PixelType::F32) {
        return Err(MasterCalibrationError::UnsupportedPixelType {
            pixel_type: frame.pixel_type,
        });
    }
    if !(config.hot_sigma.is_finite() && config.hot_sigma > 0.0) {
        return Err(MasterCalibrationError::InvalidParameter(format!(
            "hot_sigma must be finite and > 0, got {}",
            config.hot_sigma
        )));
    }
    if !(config.cold_sigma.is_finite() && config.cold_sigma > 0.0) {
        return Err(MasterCalibrationError::InvalidParameter(format!(
            "cold_sigma must be finite and > 0, got {}",
            config.cold_sigma
        )));
    }

    let width = frame.width;
    let height = frame.height;
    let channels = frame.channels;
    let expected = (width as usize) * (height as usize) * (channels as usize);
    let values = frame.samples_f64();
    if values.len() != expected {
        return Err(MasterCalibrationError::BufferLengthMismatch {
            expected: expected * frame.pixel_type.byte_size(),
            actual: frame.bytes().len(),
        });
    }
    let classification = classify_transients(&values, width, height, channels, &config);

    let mut map = DefectMap::empty(width, height, 0);
    let mut hot = 0u32;
    let mut cold = 0u32;
    let w = width as usize;
    for (loc, &p) in classification.iter().enumerate() {
        if p == 0 {
            continue;
        }
        map.mark_defective((loc % w) as u32, (loc / w) as u32);
        if p == 1 {
            hot += 1;
        } else {
            cold += 1;
        }
    }

    if map.defective_count() == 0 {
        return Ok(CosmeticReport::default());
    }

    if frame.pixel_type == PixelType::U16 {
        // Reuse the capture-path corrector so the fill behaviour (neighbour
        // median, 5x5 fallback for clusters, cluster skip) is identical and
        // already tested.
        let mut pixels = frame
            .as_u16()
            .ok_or(MasterCalibrationError::UnsupportedPixelType {
                pixel_type: frame.pixel_type,
            })?;
        correct_u16_slice(
            &mut pixels,
            width,
            height,
            channels,
            &map,
            config.method,
            config.kernel,
        )
        .map_err(|e| MasterCalibrationError::Combine(e.to_string()))?;
        *frame = ImageData::from_u16(width, height, channels, &pixels);
    } else {
        let repaired = repair_float(
            &values,
            &classification,
            width,
            height,
            channels,
            config.kernel,
        );
        *frame = ImageData::from_f32(width, height, channels, &repaired);
    }

    Ok(CosmeticReport {
        hot_repaired: hot,
        cold_repaired: cold,
    })
}

/// Per-location polarity: 0 = clean, 1 = hot, 2 = cold. A location is hot or
/// cold when any channel deviates from the median of its kernel neighbours by
/// more than the configured multiple of their MAD-derived sigma.
fn classify_transients(
    pixels: &[f64],
    width: u32,
    height: u32,
    channels: u32,
    config: &CosmeticConfig,
) -> Vec<u8> {
    let half = config.kernel.half_width();
    let w_i = width as i32;
    let h_i = height as i32;
    let w = width as usize;
    let ch = channels as usize;
    (0..(height as usize) * w)
        .into_par_iter()
        .map_init(
            || (Vec::with_capacity(48), Vec::with_capacity(48)),
            |(nbr, dev): &mut (Vec<f64>, Vec<f64>), loc| {
                let x = (loc % w) as i32;
                let y = (loc / w) as i32;
                for c in 0..ch {
                    nbr.clear();
                    for dy in -half..=half {
                        for dx in -half..=half {
                            if dx == 0 && dy == 0 {
                                continue;
                            }
                            let (nx, ny) = (x + dx, y + dy);
                            if nx < 0 || nx >= w_i || ny < 0 || ny >= h_i {
                                continue;
                            }
                            nbr.push(pixels[((ny as usize) * w + nx as usize) * ch + c]);
                        }
                    }
                    if nbr.len() < 3 {
                        // Too few neighbours to make a robust call.
                        continue;
                    }
                    let med = median_in_place(nbr);
                    dev.clear();
                    dev.extend(nbr.iter().map(|&v| (v - med).abs()));
                    let mad = median_in_place(dev).max(1.0e-9);
                    let sigma = (mad * MAD_TO_SIGMA).max(1.0e-9);
                    let centre = pixels[(y as usize * w + x as usize) * ch + c];
                    if centre > med + config.hot_sigma * sigma {
                        return 1;
                    } else if centre < med - config.cold_sigma * sigma {
                        return 2;
                    }
                }
                0
            },
        )
        .collect()
}

/// Replace each flagged location of a float frame by the median of its
/// unflagged kernel neighbours, per channel. A location with no clean
/// neighbour keeps its value.
fn repair_float(
    pixels: &[f64],
    flags: &[u8],
    width: u32,
    height: u32,
    channels: u32,
    kernel: KernelSize,
) -> Vec<f32> {
    let half = kernel.half_width();
    let (w, h, ch) = (width as usize, height as usize, channels as usize);
    let mut out: Vec<f32> = pixels.iter().map(|&v| v as f32).collect();
    let mut nbr = Vec::with_capacity(48);
    for (loc, _) in flags.iter().enumerate().filter(|(_, &f)| f != 0) {
        let (x, y) = ((loc % w) as i32, (loc / w) as i32);
        for c in 0..ch {
            nbr.clear();
            for dy in -half..=half {
                for dx in -half..=half {
                    let (nx, ny) = (x + dx, y + dy);
                    if (dx == 0 && dy == 0)
                        || nx < 0
                        || ny < 0
                        || nx as usize >= w
                        || ny as usize >= h
                    {
                        continue;
                    }
                    let n = ny as usize * w + nx as usize;
                    if flags[n] == 0 {
                        nbr.push(pixels[n * ch + c]);
                    }
                }
            }
            if !nbr.is_empty() {
                out[loc * ch + c] = median_in_place(&mut nbr) as f32;
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Build a synthetic vignetted flat: brightness falls off radially from the
    /// centre. Returns a U16 `ImageData`.
    fn vignette_flat(width: u32, height: u32, centre_adu: f64, edge_falloff: f64) -> ImageData {
        let cx = (width as f64 - 1.0) / 2.0;
        let cy = (height as f64 - 1.0) / 2.0;
        let max_r2 = cx * cx + cy * cy;
        let mut pixels = vec![0u16; (width * height) as usize];
        for y in 0..height {
            for x in 0..width {
                let dx = x as f64 - cx;
                let dy = y as f64 - cy;
                let r2 = (dx * dx + dy * dy) / max_r2.max(1.0);
                // Linear-ish radial falloff: centre = centre_adu, edge dimmer.
                let v = centre_adu * (1.0 - edge_falloff * r2);
                pixels[(y * width + x) as usize] = v.clamp(0.0, 65535.0) as u16;
            }
        }
        ImageData::from_u16(width, height, 1, &pixels)
    }

    fn flat_image(width: u32, height: u32, value: u16) -> ImageData {
        ImageData::from_u16(width, height, 1, &vec![value; (width * height) as usize])
    }

    #[test]
    fn master_flat_normalizes_vignette_to_unit_mean() {
        // A stack of identical vignetted flats must combine to a master whose
        // mean is exactly 1.0 (F32) while PRESERVING the vignette shape.
        let flats: Vec<ImageData> = (0..8)
            .map(|_| vignette_flat(32, 24, 50_000.0, 0.4))
            .collect();
        let master = build_master_flat(&flats, None, MasterFlatConfig::default())
            .expect("master flat should build");

        assert_eq!(master.kind, MasterFrameKind::Flat);
        assert_eq!(master.image.pixel_type, PixelType::F32);

        let data = master.image.as_f32().expect("f32 master");
        let mean: f64 = data.iter().map(|&v| v as f64).sum::<f64>() / data.len() as f64;
        assert!(
            (mean - 1.0).abs() < 1.0e-4,
            "normalised master-flat mean should be ~1.0, got {}",
            mean
        );

        // Vignette preserved: a centre pixel must be brighter than a corner
        // pixel in the normalised master.
        let w = master.image.width as usize;
        let centre = data[(master.image.height as usize / 2) * w + w / 2] as f64;
        let corner = data[0] as f64;
        assert!(
            centre > corner,
            "vignette must be preserved: centre {} should exceed corner {}",
            centre,
            corner
        );
        // And the normalised values straddle 1.0 (centre above, corner below).
        assert!(centre > 1.0 && corner < 1.0);
    }

    #[test]
    fn master_flat_subtracts_bias_pedestal() {
        // Flats sit on a 1000-ADU bias pedestal. After pedestal subtraction the
        // illumination ratios must match a pedestal-free build.
        let bias = flat_image(16, 16, 1000);
        let raw: Vec<ImageData> = (0..6)
            .map(|_| {
                // vignette on top of the pedestal
                let base = vignette_flat(16, 16, 40_000.0, 0.5);
                let mut p = base.as_u16().unwrap();
                for v in &mut p {
                    *v = v.saturating_add(1000);
                }
                ImageData::from_u16(16, 16, 1, &p)
            })
            .collect();

        let with_bias = build_master_flat(&raw, Some(&bias), MasterFlatConfig::default())
            .expect("build with bias");
        // The build without bias subtraction operates on the bias-free vignette.
        let pedestal_free: Vec<ImageData> = (0..6)
            .map(|_| vignette_flat(16, 16, 40_000.0, 0.5))
            .collect();
        let without_bias = build_master_flat(&pedestal_free, None, MasterFlatConfig::default())
            .expect("build without bias");

        let a = with_bias.image.as_f32().unwrap();
        let b = without_bias.image.as_f32().unwrap();
        assert_eq!(a.len(), b.len());
        // Pedestal subtraction restores the true illumination profile, so the
        // two normalised masters must agree closely.
        for (pa, pb) in a.iter().zip(b.iter()) {
            assert!(
                (*pa - *pb).abs() < 5.0e-3,
                "bias-subtracted master should match pedestal-free master: {} vs {}",
                pa,
                pb
            );
        }
    }

    #[test]
    fn master_flat_u16_targets_half_scale_mean() {
        let flats: Vec<ImageData> = (0..5).map(|_| flat_image(8, 8, 30_000)).collect();
        let cfg = MasterFlatConfig {
            method: CombineMethod::Median,
            output_type: MasterOutputType::U16,
        };
        let master = build_master_flat(&flats, None, cfg).expect("u16 master flat");
        assert_eq!(master.image.pixel_type, PixelType::U16);
        // Uniform flat → every normalised pixel equals the target mean 32768.
        let data = master.image.as_u16().unwrap();
        for v in &data {
            assert_eq!(*v, 32768);
        }
    }

    #[test]
    fn master_flat_rejects_empty_stack() {
        let empty: Vec<ImageData> = Vec::new();
        assert!(matches!(
            build_master_flat(&empty, None, MasterFlatConfig::default()),
            Err(MasterCalibrationError::EmptyFlatStack)
        ));
    }

    #[test]
    fn master_flat_rejects_pedestal_dimension_mismatch() {
        let flats: Vec<ImageData> = (0..3).map(|_| flat_image(8, 8, 20_000)).collect();
        let wrong_bias = flat_image(4, 4, 1000);
        let err = build_master_flat(&flats, Some(&wrong_bias), MasterFlatConfig::default())
            .expect_err("dimension mismatch must error");
        assert!(matches!(err, MasterCalibrationError::Calibration(_)));
    }

    #[test]
    fn defect_map_from_master_dark_flags_hot_and_cold() {
        let w = 20u32;
        let h = 20u32;
        let base = 500u16;
        let mut pixels = vec![base; (w * h) as usize];
        // Hot pixel: far above the median.
        pixels[(5 * w + 5) as usize] = 60_000;
        // Cold/dead pixel: far below the median.
        pixels[(12 * w + 8) as usize] = 0;
        let master = ImageData::from_u16(w, h, 1, &pixels);

        let map =
            build_defect_map_from_master_dark(&master, -200).expect("defect map should build");
        assert_eq!(map.defective_count(), 2);
        assert!(map.is_defective(5, 5), "hot pixel must be flagged");
        assert!(map.is_defective(8, 12), "cold pixel must be flagged");
        assert!(!map.is_defective(0, 0));
        assert_eq!(map.temperature_bucket_decicelsius, -200);
    }

    #[test]
    fn defect_map_from_master_dark_rejects_non_u16() {
        let master = ImageData::from_f32(4, 4, 1, &[0.0; 16]);
        assert!(matches!(
            build_defect_map_from_master_dark(&master, 0),
            Err(MasterCalibrationError::UnsupportedPixelType { .. })
        ));
    }

    #[test]
    fn cosmetic_correction_detects_and_repairs_hot_pixel() {
        let w = 9u32;
        let h = 9u32;
        let mut pixels = vec![1000u16; (w * h) as usize];
        // Single bright hot pixel in a uniform field.
        pixels[(4 * w + 4) as usize] = 60_000;
        let mut frame = ImageData::from_u16(w, h, 1, &pixels);

        let report = cosmetic_correct_transient(&mut frame, CosmeticConfig::default())
            .expect("cosmetic correction should run");
        assert_eq!(report.hot_repaired, 1);
        assert_eq!(report.cold_repaired, 0);

        let out = frame.as_u16().unwrap();
        // Repaired to the local median (1000).
        assert_eq!(out[(4 * w + 4) as usize], 1000);
    }

    #[test]
    fn cosmetic_correction_handles_cold_pixel() {
        let w = 9u32;
        let h = 9u32;
        let mut pixels = vec![30_000u16; (w * h) as usize];
        // Single dead/cold pixel in a bright uniform field.
        pixels[(4 * w + 4) as usize] = 0;
        let mut frame = ImageData::from_u16(w, h, 1, &pixels);

        let report = cosmetic_correct_transient(&mut frame, CosmeticConfig::default())
            .expect("cosmetic correction should run");
        assert_eq!(report.cold_repaired, 1);
        assert_eq!(report.hot_repaired, 0);

        let out = frame.as_u16().unwrap();
        assert_eq!(out[(4 * w + 4) as usize], 30_000);
    }

    #[test]
    fn cosmetic_correction_preserves_a_real_star() {
        // A small Gaussian star (extended structure) must NOT be flagged: its
        // neighbours are bright too, so the local sigma rises and the centre is
        // not an outlier.
        let w = 15u32;
        let h = 15u32;
        let mut pixels = vec![800u16; (w * h) as usize];
        let cx = 7i32;
        let cy = 7i32;
        let peak = 20_000.0;
        let sigma = 1.5;
        for dy in -3i32..=3 {
            for dx in -3i32..=3 {
                let x = cx + dx;
                let y = cy + dy;
                if x < 0 || x >= w as i32 || y < 0 || y >= h as i32 {
                    continue;
                }
                let r2 = (dx * dx + dy * dy) as f64;
                let v = 800.0 + peak * (-r2 / (2.0 * sigma * sigma)).exp();
                pixels[(y as u32 * w + x as u32) as usize] = v.clamp(0.0, 65535.0) as u16;
            }
        }
        let star_peak_before = pixels[(cy as u32 * w + cx as u32) as usize];
        let mut frame = ImageData::from_u16(w, h, 1, &pixels);

        let report = cosmetic_correct_transient(&mut frame, CosmeticConfig::default())
            .expect("cosmetic correction should run");
        let out = frame.as_u16().unwrap();
        // The star peak must survive (the corrector must not nuke it as a hot
        // pixel). We allow that some faint star-skirt pixel could trip on a
        // tiny synthetic frame, but the peak itself must be preserved.
        assert_eq!(
            out[(cy as u32 * w + cx as u32) as usize],
            star_peak_before,
            "a real star core must not be repaired away (report: {:?})",
            report
        );
    }

    #[test]
    fn cosmetic_correction_clean_frame_is_noop() {
        let w = 8u32;
        let h = 8u32;
        let pixels = vec![2500u16; (w * h) as usize];
        let original = pixels.clone();
        let mut frame = ImageData::from_u16(w, h, 1, &pixels);

        let report = cosmetic_correct_transient(&mut frame, CosmeticConfig::default())
            .expect("cosmetic correction should run");
        assert_eq!(report.total(), 0);
        assert_eq!(frame.as_u16().unwrap(), original);
    }

    #[test]
    fn cosmetic_correction_rejects_unsupported_types() {
        let mut frame = ImageData::new(4, 4, 1, PixelType::U8);
        assert!(matches!(
            cosmetic_correct_transient(&mut frame, CosmeticConfig::default()),
            Err(MasterCalibrationError::UnsupportedPixelType { .. })
        ));
    }

    /// Calibrated float frames keep negative sky samples; a hot pixel among
    /// them is repaired to its neighbours' level and nothing else changes.
    #[test]
    fn cosmetic_correction_repairs_float_frames() {
        let (w, h) = (16u32, 16u32);
        let mut values: Vec<f32> = (0..w * h)
            .map(|i| -3.0 + 0.25 * (i % w) as f32 + 0.1 * (i / w) as f32)
            .collect();
        let hot = (8 * w + 8) as usize;
        values[hot] = 5000.0;
        let mut frame = ImageData::from_f32(w, h, 1, &values);
        let report = cosmetic_correct_transient(&mut frame, CosmeticConfig::default()).unwrap();
        assert_eq!(report.hot_repaired, 1);
        let out = frame.as_f32().unwrap();
        let expected = values[hot - 1].max(values[hot + 1]);
        assert!(out[hot] <= expected + 1.0, "repaired to {}", out[hot]);
        for (i, (&a, &b)) in out.iter().zip(&values).enumerate() {
            if i != hot {
                assert_eq!(a, b);
            }
        }
    }

    #[test]
    fn cosmetic_correction_rejects_invalid_sigma() {
        let mut frame = flat_image(4, 4, 1000);
        let cfg = CosmeticConfig {
            hot_sigma: 0.0,
            ..CosmeticConfig::default()
        };
        assert!(matches!(
            cosmetic_correct_transient(&mut frame, cfg),
            Err(MasterCalibrationError::InvalidParameter(_))
        ));
    }

    #[test]
    fn defect_map_applied_repairs_full_frame() {
        // Integration-style check: build a defect map from a master dark, then
        // apply it (via the capture-path corrector) to a light that shares the
        // same hot/cold locations.
        let w = 16u32;
        let h = 16u32;
        let base = 600u16;
        let mut dark_pixels = vec![base; (w * h) as usize];
        dark_pixels[(3 * w + 3) as usize] = 65_000; // hot
        dark_pixels[(10 * w + 11) as usize] = 0; // cold
        let master_dark = ImageData::from_u16(w, h, 1, &dark_pixels);
        let map = build_defect_map_from_master_dark(&master_dark, -150).unwrap();
        assert_eq!(map.defective_count(), 2);

        // Light frame with signal + the same two defects.
        let mut light = vec![5000u16; (w * h) as usize];
        light[(3 * w + 3) as usize] = 64_000;
        light[(10 * w + 11) as usize] = 0;
        let corrected = correct_u16_slice(
            &mut light,
            w,
            h,
            1,
            &map,
            CorrectionMethod::Median,
            KernelSize::default(),
        )
        .expect("apply defect map");
        assert_eq!(corrected, 2);
        assert_eq!(light[(3 * w + 3) as usize], 5000);
        assert_eq!(light[(10 * w + 11) as usize], 5000);
    }
}

#[cfg(test)]
mod master_parity_tests {
    //! Golden parity for the master-frame combiner.
    //!
    //! [`combine_master_frames`] delegates to
    //! [`crate::integration::integrate_columns`]. `reference_combine` below is
    //! the superseded per-pixel combiner, kept verbatim as the golden: every
    //! case these tests exercise must come out bit-for-bit identical.

    use super::*;

    /// The superseded per-pixel `combine_master_frames`, transcribed
    /// unchanged.
    fn reference_combine(
        frames: &[ImageData],
        kind: MasterFrameKind,
        method: CombineMethod,
        output_type: MasterOutputType,
    ) -> (Vec<u8>, f64, f64) {
        fn median_in_place(samples: &mut [f64]) -> f64 {
            let n = samples.len();
            samples.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
            if n % 2 == 1 {
                samples[n / 2]
            } else {
                (samples[n / 2 - 1] + samples[n / 2]) * 0.5
            }
        }

        fn sigma_clip_in_place(samples: &mut [f64], kappa: f64, iterations: u32) -> f64 {
            if samples.len() <= 2 {
                return samples.iter().sum::<f64>() / samples.len() as f64;
            }
            let mut working: Vec<f64> = samples.to_vec();
            for _ in 0..iterations {
                if working.len() < 3 {
                    break;
                }
                let n = working.len() as f64;
                let mean: f64 = working.iter().sum::<f64>() / n;
                let var: f64 = working
                    .iter()
                    .map(|&v| (v - mean) * (v - mean))
                    .sum::<f64>()
                    / (n - 1.0);
                let sigma = var.max(0.0).sqrt();
                if sigma == 0.0 {
                    break;
                }
                let lo = mean - kappa * sigma;
                let hi = mean + kappa * sigma;
                let before = working.len();
                working.retain(|&v| v >= lo && v <= hi);
                if working.len() == before {
                    break;
                }
                if working.is_empty() {
                    return median_in_place(samples);
                }
            }
            working.iter().sum::<f64>() / working.len() as f64
        }

        let first = &frames[0];
        let (width, height, channels) = (first.width, first.height, first.channels);
        let pixel_count = (width as usize) * (height as usize) * (channels as usize);

        let frame_stacks: Vec<Vec<f64>> = frames
            .iter()
            .map(|f| match f.pixel_type {
                PixelType::U16 | PixelType::F32 => f.samples_f64(),
                _ => unreachable!(),
            })
            .collect();

        let combined: Vec<f64> = (0..pixel_count)
            .map(|i| {
                let mut samples: Vec<f64> = frame_stacks.iter().map(|s| s[i]).collect();
                match method {
                    CombineMethod::Mean => samples.iter().sum::<f64>() / samples.len() as f64,
                    CombineMethod::Median => median_in_place(&mut samples),
                    CombineMethod::SigmaClip { kappa, iterations } => {
                        sigma_clip_in_place(&mut samples, kappa, iterations)
                    }
                }
            })
            .collect();

        // `par_iter().sum()` (not a sequential sum): rayon's reduction order is
        // an observable part of the result, and the production path uses it.
        let input_mean = combined.par_iter().sum::<f64>() / combined.len() as f64;
        let (final_pixels, output_mean) = match kind {
            MasterFrameKind::Flat => {
                let target_mean = match output_type {
                    MasterOutputType::F32 => 1.0,
                    MasterOutputType::U16 => 32768.0,
                };
                let scale = target_mean / input_mean;
                (
                    combined.iter().map(|&v| v * scale).collect::<Vec<f64>>(),
                    target_mean,
                )
            }
            MasterFrameKind::Light | MasterFrameKind::Bias | MasterFrameKind::Dark => {
                (combined, input_mean)
            }
        };

        let data = match output_type {
            MasterOutputType::U16 => {
                let u16_data: Vec<u16> = final_pixels
                    .iter()
                    .map(|&v| v.round().clamp(0.0, 65535.0) as u16)
                    .collect();
                ImageData::from_u16(width, height, channels, &u16_data).into_bytes()
            }
            MasterOutputType::F32 => {
                let f32_data: Vec<f32> = final_pixels.iter().map(|&v| v as f32).collect();
                ImageData::from_f32(width, height, channels, &f32_data).into_bytes()
            }
        };
        (data, input_mean, output_mean)
    }

    /// Deterministic pseudo-random u16 frames with a few injected outliers, so
    /// the sigma-clip and median paths actually have something to reject.
    fn synthetic_u16_frames(
        count: usize,
        width: u32,
        height: u32,
        channels: u32,
    ) -> Vec<ImageData> {
        let n = (width * height * channels) as usize;
        (0..count)
            .map(|f| {
                let pixels: Vec<u16> = (0..n)
                    .map(|i| {
                        let mix = (i as u64)
                            .wrapping_mul(6_364_136_223_846_793_005)
                            .wrapping_add((f as u64).wrapping_mul(1_442_695_040_888_963_407));
                        let base = 1000 + ((mix >> 33) % 200) as u16;
                        // Every 17th pixel of every 3rd frame is a cosmic-ray spike.
                        if f % 3 == 0 && i % 17 == 0 {
                            base.saturating_add(20_000)
                        } else {
                            base
                        }
                    })
                    .collect();
                ImageData::from_u16(width, height, channels, &pixels)
            })
            .collect()
    }

    fn synthetic_f32_frames(
        count: usize,
        width: u32,
        height: u32,
        channels: u32,
    ) -> Vec<ImageData> {
        let n = (width * height * channels) as usize;
        (0..count)
            .map(|f| {
                let pixels: Vec<f32> = (0..n)
                    .map(|i| {
                        let mix = (i as u64)
                            .wrapping_mul(2_862_933_555_777_941_757)
                            .wrapping_add((f as u64).wrapping_mul(3_037_000_493));
                        let base = 0.4 + ((mix >> 40) % 1000) as f32 / 5000.0;
                        if f % 4 == 1 && i % 13 == 0 {
                            base * 9.0
                        } else {
                            base
                        }
                    })
                    .collect();
                ImageData::from_f32(width, height, channels, &pixels)
            })
            .collect()
    }

    fn assert_matches_reference(
        frames: &[ImageData],
        kind: MasterFrameKind,
        method: CombineMethod,
        output_type: MasterOutputType,
        label: &str,
    ) {
        let (expected_data, expected_input_mean, expected_output_mean) =
            reference_combine(frames, kind, method, output_type);
        let got = combine_master_frames(frames, kind, method, output_type).expect(label);

        assert_eq!(
            got.image.bytes(),
            expected_data,
            "{label}: pixel data diverged"
        );
        assert_eq!(
            got.input_mean, expected_input_mean,
            "{label}: input_mean diverged"
        );
        assert_eq!(
            got.output_mean, expected_output_mean,
            "{label}: output_mean diverged"
        );
        assert_eq!(got.frame_count, frames.len() as u32);
        assert_eq!(got.method, method);
        assert_eq!(got.output_type, output_type);
    }

    #[test]
    fn every_method_and_kind_matches_the_pre_merge_combiner() {
        let methods = [
            CombineMethod::Mean,
            CombineMethod::Median,
            CombineMethod::SigmaClip {
                kappa: 3.0,
                iterations: 5,
            },
            // One iteration must clip exactly once: this is what pins the
            // caller's `iterations` through to the shared rejector, whose own
            // default limit is 8.
            CombineMethod::SigmaClip {
                kappa: 1.5,
                iterations: 1,
            },
            CombineMethod::SigmaClip {
                kappa: 2.0,
                iterations: 20,
            },
        ];
        let kinds = [
            MasterFrameKind::Bias,
            MasterFrameKind::Dark,
            MasterFrameKind::Flat,
        ];
        let outputs = [MasterOutputType::U16, MasterOutputType::F32];

        for &frame_count in &[1usize, 2, 3, 8, 11] {
            for (w, h, c) in [(7u32, 5u32, 1u32), (4, 3, 3)] {
                let u16_frames = synthetic_u16_frames(frame_count, w, h, c);
                let f32_frames = synthetic_f32_frames(frame_count, w, h, c);
                for &method in &methods {
                    for &kind in &kinds {
                        for &output in &outputs {
                            assert_matches_reference(
                                &u16_frames,
                                kind,
                                method,
                                output,
                                &format!("u16 {frame_count}x{w}x{h}x{c} {method:?} {kind:?}"),
                            );
                            assert_matches_reference(
                                &f32_frames,
                                kind,
                                method,
                                output,
                                &format!("f32 {frame_count}x{w}x{h}x{c} {method:?} {kind:?}"),
                            );
                        }
                    }
                }
            }
        }
    }

    /// The combiner now walks the frames in row bands so the decoded `f64`
    /// working set is bounded instead of holding every frame at once. The band
    /// height must not be observable in the output.
    #[test]
    fn band_height_does_not_change_the_result() {
        let frames = synthetic_u16_frames(9, 6, 8, 3);
        let method = CombineMethod::SigmaClip {
            kappa: 2.5,
            iterations: 4,
        };
        let (expected, _, _) = reference_combine(
            &frames,
            MasterFrameKind::Flat,
            method,
            MasterOutputType::F32,
        );

        for band in 1..=9usize {
            let got = combine_master_frames_banded(
                &frames,
                MasterFrameKind::Flat,
                method,
                MasterOutputType::F32,
                band,
            )
            .expect("banded combine");
            assert_eq!(got.image.bytes(), expected, "band height {band} diverged");
        }
    }

    /// A column that sigma clipping rejects entirely falls back to the median
    /// of the untouched column — the pre-merge behaviour, which only a
    /// sub-1σ kappa can reach.
    #[test]
    fn total_rejection_falls_back_to_the_median() {
        // Three at 0 and three at 10 000: mean 5000, sample σ ≈ 5477, so a
        // 0.5σ band excludes every sample.
        let values = [0u16, 0, 0, 10_000, 10_000, 10_000];
        let frames: Vec<ImageData> = values
            .iter()
            .map(|&v| ImageData::from_u16(1, 1, 1, &[v]))
            .collect();
        let method = CombineMethod::SigmaClip {
            kappa: 0.5,
            iterations: 3,
        };

        let (expected, _, _) = reference_combine(
            &frames,
            MasterFrameKind::Dark,
            method,
            MasterOutputType::F32,
        );
        assert_eq!(
            f32::from_le_bytes(expected[..4].try_into().unwrap()),
            5000.0,
            "reference must take the median of the whole column"
        );

        assert_matches_reference(
            &frames,
            MasterFrameKind::Dark,
            method,
            MasterOutputType::F32,
            "total rejection",
        );
    }

    /// The one intentional divergence from the golden: a non-finite sample is
    /// dropped rather than propagated, because one NaN in a flat corrupts that
    /// pixel of the master for every light it divides.
    #[test]
    fn a_nan_in_one_frame_does_not_poison_the_master_pixel() {
        let frames = [
            ImageData::from_f32(1, 1, 1, &[1.0]),
            ImageData::from_f32(1, 1, 1, &[f32::NAN]),
            ImageData::from_f32(1, 1, 1, &[3.0]),
        ];

        let got = combine_master_frames(
            &frames,
            MasterFrameKind::Dark,
            CombineMethod::Mean,
            MasterOutputType::F32,
        )
        .expect("combine");
        assert_eq!(
            f32::from_le_bytes(got.image.bytes()[..4].try_into().unwrap()),
            2.0
        );

        let (reference, _, _) = reference_combine(
            &frames,
            MasterFrameKind::Dark,
            CombineMethod::Mean,
            MasterOutputType::F32,
        );
        assert!(
            f32::from_le_bytes(reference[..4].try_into().unwrap()).is_nan(),
            "the pre-merge combiner propagated the NaN"
        );
    }
}

#[cfg(test)]
mod combine_tests {
    use super::*;

    /// Build a synthetic U16 image filled with a constant value (single channel).
    fn constant_u16_image(width: u32, height: u32, value: u16) -> ImageData {
        let data = vec![value; (width as usize) * (height as usize)];
        ImageData::from_u16(width, height, 1, &data)
    }

    #[test]
    fn master_bias_constant_value_yields_that_constant() {
        // 5 identical bias frames at 1234 ADU. Median (and mean) should
        // produce exactly 1234 — bias is the simplest case and any drift
        // would indicate the combine path is silently corrupting data.
        let frames: Vec<ImageData> = (0..5).map(|_| constant_u16_image(4, 4, 1234)).collect();
        let master = combine_master_frames(
            &frames,
            MasterFrameKind::Bias,
            CombineMethod::Median,
            MasterOutputType::U16,
        )
        .expect("master bias build should succeed");

        assert_eq!(master.kind, MasterFrameKind::Bias);
        assert_eq!(master.frame_count, 5);
        assert_eq!(master.output_type, MasterOutputType::U16);

        let pixels = master.image.as_u16().expect("u16 master should return u16");
        assert_eq!(pixels.len(), 16);
        for &p in &pixels {
            assert_eq!(
                p, 1234,
                "every pixel of the bias master should be the constant input value"
            );
        }
        assert!((master.input_mean - 1234.0).abs() < 1e-9);
        assert!((master.output_mean - 1234.0).abs() < 1e-9);
    }

    #[test]
    fn master_dark_median_rejects_single_cosmic_ray_hit() {
        // 3 dark frames, all at ADU=500 except one frame has a cosmic-ray
        // hit at pixel (1,1) saturating to 65535. Median should reject the
        // outlier and return 500 at that pixel; the mean would return ~21845.
        let w = 4;
        let h = 4;
        let mut f1 = vec![500u16; (w * h) as usize];
        let mut f2 = vec![500u16; (w * h) as usize];
        let f3 = vec![500u16; (w * h) as usize];
        // Cosmic ray on f1 at (1,1); also a different hit on f2 at (2,2)
        // to confirm median rejects each independently per-pixel.
        let cr_idx_1 = (w + 1) as usize;
        let cr_idx_2 = (2 * w + 2) as usize;
        f1[cr_idx_1] = 65535;
        f2[cr_idx_2] = 65535;

        let frames = vec![
            ImageData::from_u16(w, h, 1, &f1),
            ImageData::from_u16(w, h, 1, &f2),
            ImageData::from_u16(w, h, 1, &f3),
        ];

        let master = combine_master_frames(
            &frames,
            MasterFrameKind::Dark,
            CombineMethod::Median,
            MasterOutputType::U16,
        )
        .expect("master dark build should succeed");

        let pixels = master.image.as_u16().expect("u16 master");
        for (i, &p) in pixels.iter().enumerate() {
            assert_eq!(
                p, 500,
                "pixel {} should be 500 after median rejection of cosmic ray",
                i
            );
        }
    }

    #[test]
    fn master_flat_is_normalised_to_unit_mean_f32() {
        // 5 flat frames with mean ~10000 ADU. After normalisation to F32,
        // the master mean must be 1.0 (within floating-point tolerance).
        // Use a gradient so the normalised values are visibly non-uniform
        // — this catches the bug where normalisation accidentally maps
        // everything to a single constant.
        let w: u32 = 8;
        let h: u32 = 8;
        let pixel_count = (w * h) as usize;

        // Build a frame whose mean is 10000 ADU but with per-pixel variation
        // (linear ramp 5000..15000). The mean of this ramp is 10000.
        let mut ramp_pixels = Vec::with_capacity(pixel_count);
        for i in 0..pixel_count {
            // Linear from 5000 to 15000 across the image.
            let v = 5000.0 + 10000.0 * (i as f64) / ((pixel_count - 1) as f64);
            ramp_pixels.push(v.round() as u16);
        }
        // Sanity: confirm the test fixture mean really is 10000.
        let raw_mean =
            ramp_pixels.iter().map(|&p| p as f64).sum::<f64>() / ramp_pixels.len() as f64;
        assert!(
            (raw_mean - 10000.0).abs() < 1.0,
            "test fixture ramp mean should be ~10000, got {}",
            raw_mean
        );

        let frames: Vec<ImageData> = (0..5)
            .map(|_| ImageData::from_u16(w, h, 1, &ramp_pixels))
            .collect();

        let master = combine_master_frames(
            &frames,
            MasterFrameKind::Flat,
            CombineMethod::Median,
            MasterOutputType::F32,
        )
        .expect("master flat build should succeed");

        assert_eq!(master.kind, MasterFrameKind::Flat);
        assert_eq!(master.output_type, MasterOutputType::F32);

        let pixels = master.image.as_f32().expect("f32 master should return f32");
        assert_eq!(pixels.len(), pixel_count);
        let out_mean: f64 = pixels.iter().map(|&v| v as f64).sum::<f64>() / pixels.len() as f64;
        assert!(
            (out_mean - 1.0).abs() < 1e-4,
            "normalised flat mean should be 1.0, got {}",
            out_mean
        );
        // Confirm we preserved relative variation — the smallest normalised
        // pixel should be roughly 0.5 (since 5000/10000=0.5).
        let min_pixel = pixels.iter().cloned().fold(f32::INFINITY, f32::min);
        assert!(
            (min_pixel - 0.5).abs() < 0.01,
            "min normalised pixel should be ~0.5, got {}",
            min_pixel
        );
    }

    #[test]
    fn master_flat_u16_normalised_to_half_scale_32768() {
        // Same as the f32 case but request U16 output. The flat's normalised
        // mean should land on 32768 (half-scale) so the legacy u16
        // calibration code can still divide without saturation.
        let w: u32 = 4;
        let h: u32 = 4;
        let frames: Vec<ImageData> = (0..5).map(|_| constant_u16_image(w, h, 10000)).collect();

        let master = combine_master_frames(
            &frames,
            MasterFrameKind::Flat,
            CombineMethod::Median,
            MasterOutputType::U16,
        )
        .expect("u16 master flat build should succeed");

        let pixels = master.image.as_u16().expect("u16 master");
        for &p in &pixels {
            assert_eq!(
                p, 32768,
                "constant flat normalised to U16 should be exactly 32768"
            );
        }
        assert!((master.output_mean - 32768.0).abs() < 1e-9);
        assert!((master.input_mean - 10000.0).abs() < 1e-9);
    }

    #[test]
    fn empty_input_returns_err() {
        let frames: Vec<ImageData> = Vec::new();
        let result = combine_master_frames(
            &frames,
            MasterFrameKind::Bias,
            CombineMethod::Median,
            MasterOutputType::U16,
        );
        assert!(
            result.is_err(),
            "empty input must return Err, not silently produce a master"
        );
        let err = result.unwrap_err();
        assert!(
            err.contains("zero frames") || err.contains("empty"),
            "error should mention empty/zero frames, got: {}",
            err
        );
    }
    #[test]
    fn mixed_dimensions_returns_err() {
        let f1 = constant_u16_image(4, 4, 1000);
        let f2 = constant_u16_image(8, 4, 1000); // different width
        let result = combine_master_frames(
            &[f1, f2],
            MasterFrameKind::Dark,
            CombineMethod::Median,
            MasterOutputType::U16,
        );
        assert!(result.is_err(), "mixed dimensions must return Err");
        assert!(
            result.unwrap_err().contains("dimensions"),
            "error should mention dimensions"
        );
    }

    #[test]
    fn mixed_pixel_types_returns_err() {
        let f1 = constant_u16_image(4, 4, 1000);
        let f2 = ImageData::from_f32(4, 4, 1, &[1000.0f32; 16]);
        let result = combine_master_frames(
            &[f1, f2],
            MasterFrameKind::Dark,
            CombineMethod::Median,
            MasterOutputType::U16,
        );
        assert!(result.is_err(), "mixed pixel types must return Err");
    }

    #[test]
    fn sigma_clip_rejects_outliers_in_dark_master() {
        // 11 dark frames: 10 at 500 ADU and one outlier at 65000.
        // Sigma clipping at k=2 should reject the outlier; the resulting
        // mean should be ~500, not the mean-with-outlier (~6363).
        let w: u32 = 2;
        let h: u32 = 2;
        let mut frames: Vec<ImageData> = (0..10).map(|_| constant_u16_image(w, h, 500)).collect();
        frames.push(constant_u16_image(w, h, 65000));

        let master = combine_master_frames(
            &frames,
            MasterFrameKind::Dark,
            CombineMethod::SigmaClip {
                kappa: 2.0,
                iterations: 3,
            },
            MasterOutputType::U16,
        )
        .expect("sigma-clip master should succeed");

        let pixels = master.image.as_u16().unwrap();
        for &p in &pixels {
            assert!(
                (p as i32 - 500).abs() < 5,
                "sigma-clipped dark pixel should be ~500, got {}",
                p
            );
        }
    }

    #[test]
    fn invalid_sigma_clip_params_return_err() {
        let frames: Vec<ImageData> = (0..5).map(|_| constant_u16_image(2, 2, 1000)).collect();
        // Zero iterations
        let r1 = combine_master_frames(
            &frames,
            MasterFrameKind::Dark,
            CombineMethod::SigmaClip {
                kappa: 2.0,
                iterations: 0,
            },
            MasterOutputType::U16,
        );
        assert!(r1.is_err(), "sigma-clip iterations=0 must fail");
        // Negative kappa
        let r2 = combine_master_frames(
            &frames,
            MasterFrameKind::Dark,
            CombineMethod::SigmaClip {
                kappa: -1.0,
                iterations: 3,
            },
            MasterOutputType::U16,
        );
        assert!(r2.is_err(), "sigma-clip kappa<=0 must fail");
    }
}
