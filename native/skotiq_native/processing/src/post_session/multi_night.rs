//! One filter's master from every night of a target, in one call.
//!
//! [`master_build`] calibrates and registers one sub at a time, then spools
//! normalized pixels for row-band batch rejection and weighted integration.
//! Large stacks spill to disk; source images and final master/coverage buffers
//! remain in memory. Each night (a "group") supplies its own calibration masters.
//! Unreadable, incompatible or unregistered subs are skipped with a reason.
//!
//! Registration and normalization use separate references. Every filter of a
//! target can register onto one grid reference (typically the best L sub), so
//! the finished masters share a pixel grid. Normalization must stay within a
//! filter, so each master scales its subs to a reference sub of its own filter,
//! itself registered onto the grid.

use super::{
    emit_integration_progress, FRACTION_DONE, FRACTION_INTEGRATE, FRACTION_INTEGRATE_DONE,
    FRACTION_WRITE,
};
use crate::output::{ensure_parent_dir, write_preview_png};
use crate::post_session::args::{CalibrationArgs, IntegrationSettingsArgs};
use crate::post_session::calibration_report::{build_calibration_report, CalibrationReport};
use crate::post_session::cancel::{check_stage, RUNS};
use crate::post_session::helpers::{
    aligned_quality, build_normalization_config, build_registration_config, build_weight_formula,
    extract_channel, image_to_f64, pedestal_free_quality, reject_label, write_channel,
};
use crate::post_session::light_calibration::{
    sixteen_bit_levels, CalibratedLight, LightCalibration, MasterCache, FLOAT_CALIBRATION_HISTORY,
};
use crate::post_session::master_cards::{attach_wcs, fits_header_of};
use crate::post_session::telemetry::file_name;
use crate::run_cancel::CancelToken;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use skotiq_imaging::drizzle::{drizzle_frame_rows, DrizzleConfig, DrizzleFrame, DrizzleKernel};
use skotiq_imaging::frame_weighting::{
    accumulation_weights, FrameQuality, FrameQualityConfig, WeightFormula,
};
use skotiq_imaging::integration::{
    integrate_frames_with_spatial_weights, Combine, IntegrationConfig, IntegrationFrame, Reject,
    RejectBounds, RejectChoice,
};
use skotiq_imaging::normalization::{
    apply_normalization, estimate_normalization_with, plane_dispersion, CoverageMask,
    NormalizationCoeffs, NormalizationConfig, ScaleSource,
};
use skotiq_imaging::registration::{
    min_registration_stars, Interpolator, ReferenceStars, RegistrationConfig, RegistrationStats,
    TransformModel,
};
use skotiq_imaging::robust_stats::median_and_sigma_upper;
use skotiq_imaging::{read_image, write_fits, FitsHeader, ImageData, PixelType};
use skotiq_imaging::{MasterFrameKind, MasterHeader, ProductCards};
use std::path::Path;

use rayon::prelude::*;
use std::collections::HashMap;

/// One night (or any set of subs sharing calibration masters).
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct BuildGroupArgs {
    pub(crate) temporal_flats: Option<bool>,
    /// Shown in the report and the master's `HISTORY` (e.g. the night's date).
    pub(crate) label: String,
    pub(crate) calibration: CalibrationArgs,
    pub(crate) lights: Vec<BuildLightArgs>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct BuildLightArgs {
    pub(crate) path: String,
    pub(crate) exposure_sec: f64,
}

/// A frame used as a reference, with the calibration its night applies.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct BuildReferenceArgs {
    pub(crate) path: String,
    pub(crate) calibration: CalibrationArgs,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct BuildDrizzleArgs {
    pub(crate) scale: u32,
    pub(crate) pixfrac: f64,
}

impl BuildDrizzleArgs {
    fn config(&self) -> Result<DrizzleConfig, String> {
        if !(1..=4).contains(&self.scale)
            || !self.pixfrac.is_finite()
            || !(0.5..=1.0).contains(&self.pixfrac)
        {
            return Err("Drizzle requires scale 1, 2, 3 or 4 and pixfrac from 0.5 to 1".into());
        }
        Ok(DrizzleConfig {
            scale: self.scale as f64,
            pixfrac: self.pixfrac,
            kernel: DrizzleKernel::Square,
        })
    }
}

/// Request for `api_master_build`.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct MasterBuildArgs {
    /// Cancellation id ([`post_session_cancel`]); empty ⇒ not cancelable.
    pub(crate) run_id: String,
    /// The frame whose pixel grid every sub is registered onto.
    pub(crate) grid_reference: BuildReferenceArgs,
    /// A sub of this master's filter that sets its photometric scale. Absent ⇒
    /// the grid reference, which must then be of this filter.
    pub(crate) normalization_reference: Option<BuildReferenceArgs>,
    pub(crate) groups: Vec<BuildGroupArgs>,
    pub(crate) filter: Option<String>,
    pub(crate) target: Option<String>,
    pub(crate) settings: IntegrationSettingsArgs,
    pub(crate) drizzle: Option<BuildDrizzleArgs>,
    pub(crate) master_fits_path: String,
    pub(crate) preview_png_path: Option<String>,
    /// Geometric support count, including sigma-rejected samples.
    pub(crate) coverage_fits_path: Option<String>,
    pub(crate) min_overlap: f64,
    pub(crate) max_eccentricity: Option<f64>,
    pub(crate) validate_flats: bool,
    pub(crate) temporal_flats: bool,
    /// `auto` (default: PixInsight's choice for the number of subs),
    /// `percentile`, `winsorized`, `linearFit`, `esd` or `none`.
    pub(crate) rejection: Option<String>,
    /// Folder for the registered subs while they are integrated; removed
    /// afterwards. Default: `<masterFitsPath>.subs` beside the master.
    pub(crate) spool_dir: Option<String>,
    /// Memory for registered subs and one band of integration, in MiB
    /// (default 1024). Subs that do not fit are written to `spoolDir`.
    pub(crate) memory_budget_mb: Option<u64>,
}

/// One sub that went into the master.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct FoldedSub {
    pub(crate) path: String,
    pub(crate) group: String,
    pub(crate) weight: f64,
    /// Median flux of its stars over the same stars in the reference.
    pub(crate) transparency: Option<f64>,
    /// Its noise over the reference's.
    pub(crate) noise_ratio: Option<f64>,
    pub(crate) normalization_warning: Option<String>,
    pub(crate) stars_matched: usize,
    pub(crate) rms_px: f64,
    pub(crate) rotation_deg: f64,
    pub(crate) shift_px: [f64; 2],
}

/// One sub that did not, and why.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SkippedSub {
    pub(crate) path: String,
    pub(crate) group: String,
    /// `read` | `geometry` | `calibration` | `registration` | `normalization` | `quality`.
    pub(crate) stage: String,
    pub(crate) reason: String,
}

/// What one group contributed.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct GroupSummary {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) temporal_flats_applied: Option<usize>,
    pub(crate) label: String,
    pub(crate) offered: usize,
    pub(crate) folded: usize,
    pub(crate) skipped: usize,
    pub(crate) integration_sec: f64,
    pub(crate) calibration: CalibrationReport,
    /// The exposure ratio the group's dark was scaled by, when it was.
    pub(crate) dark_scale: Option<f64>,
}

/// Response for `api_master_build`.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct MasterBuildResult {
    pub(crate) master_path: String,
    pub(crate) preview_path: Option<String>,
    pub(crate) filter: Option<String>,
    pub(crate) frame_count: usize,
    pub(crate) total_integration_sec: f64,
    pub(crate) width: u32,
    pub(crate) height: u32,
    pub(crate) rejected: u64,
    pub(crate) coverage_path: Option<String>,
    pub(crate) median_rms_px: Option<f64>,
    pub(crate) groups: Vec<GroupSummary>,
    pub(crate) folded: Vec<FoldedSub>,
    pub(crate) skipped: Vec<SkippedSub>,
    /// The rejection that ran, with its parameters.
    pub(crate) rejection: String,
    /// The sub the master's photometric scale comes from.
    pub(crate) normalization_reference: String,
    /// Set when the requested normalization reference could not be used.
    pub(crate) normalization_fallback: Option<ReferenceFallback>,
    /// Where the master's WCS came from, when it has one.
    pub(crate) wcs_source: Option<String>,
    pub(crate) drizzle_scale: u32,
    pub(crate) normalization_mode: String,
}

/// The weighting formula that weighs each sub by its star signal over its noise.
pub(crate) const STAR_SIGNAL_FORMULA: &str = "starSignal";

/// Matched stars a sub needs before its signal is trusted.
pub(crate) const MIN_SIGNAL_PAIRS: usize = 8;

/// Brightest stars of a sub compared with the reference.
const SIGNAL_MAX_STARS: usize = 400;

/// Largest distance, in grid pixels, between a sub's star and the reference
/// star it is matched to.
const SIGNAL_MATCH_PX: f64 = 1.5;

/// A sub's weight from its stars, and the two measurements behind it.
#[derive(Debug, Clone, Copy)]
pub(crate) struct SignalWeight {
    pub(crate) weight: f64,
    pub(crate) transparency: f64,
    pub(crate) noise_ratio: f64,
}

/// The reference's unsaturated stars on the grid, and its noise.
///
/// A sub's weight is `(t / n)²`, where `t` is the median ratio of its stars'
/// flux to the same stars in the reference and `n` its noise over the
/// reference's: the square of its star signal-to-noise relative to the
/// reference. Unlike the frame-statistics SNR, a background gradient (trees
/// rising into the field, a brightening sky) cannot raise it, and cloud lowers
/// it as it dims the stars.
pub(crate) struct ReferenceSignal {
    stars: Vec<(f64, f64, f64)>,
    noise: f64,
    cell: f64,
    index: HashMap<(i64, i64), Vec<usize>>,
}

fn unsaturated_stars(image: &ImageData) -> Vec<skotiq_imaging::DetectedStar> {
    let mut stars =
        skotiq_imaging::detect_stars(image, &skotiq_imaging::StarDetectionConfig::default());
    stars.truncate(SIGNAL_MAX_STARS);
    stars
}

/// Tiles per side of the grid the noise is measured on.
const NOISE_TILES: usize = 8;

/// The sky noise of a frame: per tile, the MAD of neighboring-pixel
/// differences; over the frame, the upper quartile of the tiles. A part of the
/// field blocked by trees or a dome holds little more than read noise, so a
/// whole-frame estimate would fall and inflate the frame's weight; the upper
/// quartile stays on open sky while three quarters of the field is blocked.
fn noise_of(image: &ImageData) -> Option<f64> {
    let pixels = image.as_u16()?;
    let (w, h) = (image.width as usize, image.height as usize);
    let c = image.channels as usize;
    if w < 2 * NOISE_TILES || h < NOISE_TILES {
        return None;
    }
    let mut tiles = Vec::with_capacity(NOISE_TILES * NOISE_TILES);
    for ty in 0..NOISE_TILES {
        for tx in 0..NOISE_TILES {
            let (x0, x1) = (tx * w / NOISE_TILES, (tx + 1) * w / NOISE_TILES);
            let (y0, y1) = (ty * h / NOISE_TILES, (ty + 1) * h / NOISE_TILES);
            let mut diffs: Vec<f64> = Vec::with_capacity((x1 - x0) * (y1 - y0) / 2);
            for y in (y0..y1).step_by(2) {
                let row = &pixels[y * w * c..(y + 1) * w * c];
                for x in (x0 + 1)..x1 {
                    diffs.push(row[x * c] as f64 - row[(x - 1) * c] as f64);
                }
            }
            if diffs.is_empty() {
                continue;
            }
            let (_, sigma) = median_and_sigma_upper(&mut diffs);
            tiles.push(sigma / std::f64::consts::SQRT_2);
        }
    }
    tiles.sort_by(f64::total_cmp);
    let noise = *tiles.get(tiles.len() * 3 / 4)?;
    (noise.is_finite() && noise > 0.0).then_some(noise)
}

impl ReferenceSignal {
    /// Measure the reference: its noise on the calibrated frame, its stars on
    /// the grid.
    pub(crate) fn measure(calibrated: &ImageData, on_grid: &ImageData) -> Option<Self> {
        let noise = noise_of(calibrated)?;
        let stars: Vec<(f64, f64, f64)> = unsaturated_stars(on_grid)
            .into_iter()
            .map(|s| (s.x, s.y, s.flux))
            .filter(|s| s.2 > 0.0)
            .collect();
        if stars.len() < MIN_SIGNAL_PAIRS {
            return None;
        }
        let cell = 2.0 * SIGNAL_MATCH_PX;
        let mut index: HashMap<(i64, i64), Vec<usize>> = HashMap::new();
        for (i, (x, y, _)) in stars.iter().enumerate() {
            index
                .entry(((x / cell).floor() as i64, (y / cell).floor() as i64))
                .or_default()
                .push(i);
        }
        Some(Self {
            stars,
            noise,
            cell,
            index,
        })
    }

    fn nearest(&self, x: f64, y: f64) -> Option<usize> {
        let (cx, cy) = (
            (x / self.cell).floor() as i64,
            (y / self.cell).floor() as i64,
        );
        let mut best: Option<(usize, f64)> = None;
        for dx in -1..=1 {
            for dy in -1..=1 {
                for &i in self.index.get(&(cx + dx, cy + dy)).into_iter().flatten() {
                    let (rx, ry, _) = self.stars[i];
                    let d = (rx - x).hypot(ry - y);
                    if d <= SIGNAL_MATCH_PX && best.is_none_or(|(_, bd)| d < bd) {
                        best = Some((i, d));
                    }
                }
            }
        }
        best.map(|(i, _)| i)
    }

    /// Weigh a calibrated sub whose pixels map onto the grid by `transform`.
    /// `None` when too few of its stars match the reference's.
    pub(crate) fn weigh(
        &self,
        calibrated: &ImageData,
        transform: &TransformModel,
    ) -> Option<SignalWeight> {
        let noise = noise_of(calibrated)?;
        let mut ratios: Vec<f64> = unsaturated_stars(calibrated)
            .into_iter()
            .filter_map(|s| {
                let (x, y) = transform.apply(s.x, s.y);
                let i = self.nearest(x, y)?;
                let ratio = s.flux / self.stars[i].2;
                ratio.is_finite().then_some(ratio)
            })
            .collect();
        if ratios.len() < MIN_SIGNAL_PAIRS {
            return None;
        }
        ratios.sort_by(f64::total_cmp);
        let transparency = ratios[ratios.len() / 2].max(0.0);
        let noise_ratio = noise / self.noise;
        Some(SignalWeight {
            weight: (transparency / noise_ratio).powi(2),
            transparency,
            noise_ratio,
        })
    }
}

/// Memory, in bytes, the batch integration may hold for one band of rows
/// across every sub. Registered subs that do not fit are kept on disk.
pub(crate) const DEFAULT_MEMORY_BUDGET: usize = 1 << 30;

/// Read a light and apply its night's calibration; a color sensor's mosaic is
/// demosaiced after it.
pub(crate) fn calibrated_light(
    path: &str,
    exposure: Option<f64>,
    calibration: &LightCalibration,
) -> Result<CalibratedLight, (&'static str, String)> {
    read_calibrated(path, exposure, calibration, Mosaic::Demosaic).map(|(light, _)| light)
}

/// What a build does with a color sensor's single-channel mosaic.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Mosaic {
    /// Calibrated in the mosaic, then demosaiced ([`CalibratedLight::demosaiced`]).
    Demosaic,
    /// Kept as the mosaic, for an accumulating master that holds one.
    Keep,
}

/// [`calibrated_light`], with the light's own header. A light that cannot be
/// read, is neither mono nor RGB, or cannot be calibrated is refused with the
/// stage and the reason.
pub(crate) fn read_calibrated(
    path: &str,
    exposure: Option<f64>,
    calibration: &LightCalibration,
    mosaic: Mosaic,
) -> Result<(CalibratedLight, FitsHeader), (&'static str, String)> {
    read_with_temporal(path, exposure, calibration, mosaic, None)
}

fn read_with_temporal(
    path: &str,
    exposure: Option<f64>,
    calibration: &LightCalibration,
    mosaic: Mosaic,
    temporal: Option<&skotiq_imaging::temporal_flats::TemporalFlats>,
) -> Result<(CalibratedLight, FitsHeader), (&'static str, String)> {
    let read = read_image(Path::new(path)).map_err(|e| ("read", format!("cannot be read: {e}")))?;
    if !matches!(read.image.channels, 1 | 3) {
        return Err((
            "read",
            format!(
                "has {} channels; only mono and RGB lights are integrated",
                read.image.channels
            ),
        ));
    }
    let light = calibration
        .apply(&read.image, &read.header, exposure)
        .map_err(|e| ("calibration", e))?;
    let light = if let Some(model) =
        temporal.filter(|m| m.has_temporal_correction() && !light.already_calibrated)
    {
        let corrected = model
            .apply_residual(&light.image)
            .map_err(|e| ("calibration", e))?;
        CalibratedLight::new(corrected, light.dark_scale, false)
    } else {
        light
    };
    let light = match (&read.cfa, mosaic) {
        (Some(cfa), Mosaic::Demosaic) if read.image.channels == 1 => light
            .demosaiced(cfa)
            .map_err(|e| ("calibration", format!("demosaic failed: {e}")))?,
        _ => light,
    };
    Ok((light, read.header))
}

/// A sub resampled onto the grid: samples with `NaN` where it has no
/// coverage, and the covered locations.
pub(crate) struct OnGrid {
    pub(crate) pixels: Vec<f64>,
    pub(crate) covered: Vec<bool>,
}

impl OnGrid {
    pub(crate) fn new(
        calibrated: &ImageData,
        grid: (u32, u32),
        transform: &TransformModel,
        interp: Interpolator,
    ) -> Self {
        let warped = skotiq_imaging::registration::warp_to_grid(
            calibrated, grid.0, grid.1, transform, interp,
        );
        let channels = calibrated.channels as usize;
        let pixels = warped
            .pixels
            .iter()
            .enumerate()
            .map(|(i, &v)| {
                if warped.covered[i / channels] {
                    f64::from(v)
                } else {
                    f64::NAN
                }
            })
            .collect();
        Self {
            pixels,
            covered: warped.covered,
        }
    }

    fn overlap(&self) -> f64 {
        self.covered.iter().filter(|&&c| c).count() as f64 / self.covered.len().max(1) as f64
    }

    /// The 16-bit copy quality measurement and star matching run on, lifted
    /// by the sub's output `pedestal` so sky below zero is not clipped.
    pub(crate) fn detection(
        &self,
        width: u32,
        height: u32,
        channels: u32,
        pedestal: f32,
    ) -> ImageData {
        sixteen_bit_levels(&self.pixels, (width, height, channels), pedestal)
    }
}

/// The planes every sub of a build is normalized to: the normalization
/// reference placed on the grid, with each channel's dispersion measured
/// before it was placed.
pub(crate) struct NormalizationReference {
    config: NormalizationConfig,
    planes: Vec<Vec<f64>>,
    dispersions: Vec<Option<f64>>,
    covered: Vec<bool>,
    width: usize,
    height: usize,
}

/// Each channel's robust dispersion of a calibrated sub as it was read, before
/// registration resamples it.
pub(crate) fn channel_dispersions(
    image: &ImageData,
    config: &NormalizationConfig,
) -> Vec<Option<f64>> {
    let (width, height) = (image.width as usize, image.height as usize);
    let chan = image.channels as usize;
    let mut row = Vec::new();
    (0..chan)
        .map(|ch| {
            let mut plane = Vec::with_capacity(width * height);
            for y in 0..height {
                image.samples_f64_into(y * width * chan, width * chan, &mut row);
                plane.extend(row.iter().skip(ch).step_by(chan));
            }
            plane_dispersion(&plane, width, height, config)
        })
        .collect()
}

/// The dispersions a channel's scale ratio is taken from: both measured
/// before placement when both could be. Registration resamples a shifted sub
/// and smooths its noise (PixInsight evaluates noise before alignment for the
/// same reason), so dispersions measured on the grid would scale its signal.
pub(crate) fn scale_source(frame: Option<f64>, reference: Option<f64>) -> ScaleSource {
    match (frame, reference) {
        (Some(frame), Some(reference)) => ScaleSource::Measured { frame, reference },
        _ => ScaleSource::Planes,
    }
}

/// What normalizing one sub found: the scale of its last channel, every
/// channel's coefficients and any warnings.
pub(crate) struct Normalized {
    pub(crate) scale: f64,
    pub(crate) coefficients: Vec<NormalizationCoeffs>,
    pub(crate) warning: Option<String>,
}

impl NormalizationReference {
    pub(crate) fn new(
        config: NormalizationConfig,
        reference: &OnGrid,
        dispersions: Vec<Option<f64>>,
        width: u32,
        height: u32,
        channels: u32,
    ) -> Self {
        let (width, height, chan) = (width as usize, height as usize, channels as usize);
        let locations = width * height;
        Self {
            config,
            planes: (0..chan)
                .map(|ch| extract_channel(&reference.pixels, locations, chan, ch))
                .collect(),
            dispersions,
            covered: reference.covered.clone(),
            width,
            height,
        }
    }

    /// [`channel_dispersions`] under this reference's configuration.
    pub(crate) fn dispersions_of(&self, image: &ImageData) -> Vec<Option<f64>> {
        channel_dispersions(image, &self.config)
    }

    /// Normalize `on_grid` in place, channel by channel, over the pixels both
    /// it and the reference cover; `dispersions` are the sub's own from
    /// [`channel_dispersions`]. A channel whose fit fails fails the sub.
    pub(crate) fn normalize(
        &self,
        on_grid: &mut OnGrid,
        dispersions: &[Option<f64>],
    ) -> Result<Normalized, String> {
        let (width, height) = (self.width, self.height);
        let locations = width * height;
        let chan = self.planes.len();
        let shared = CoverageMask::new(
            width,
            height,
            (0..locations)
                .map(|i| self.covered[i] && on_grid.covered[i])
                .collect(),
        )
        .expect("the mask has one entry per pixel");
        let mut normalized = Normalized {
            scale: 1.0,
            coefficients: vec![NormalizationCoeffs::identity(); chan],
            warning: None,
        };
        let mut failed = None;
        for (ch, ref_plane) in self.planes.iter().enumerate() {
            let mut plane = extract_channel(&on_grid.pixels, locations, chan, ch);
            let source = scale_source(
                dispersions.get(ch).copied().flatten(),
                self.dispersions.get(ch).copied().flatten(),
            );
            match estimate_normalization_with(
                &plane,
                ref_plane,
                &shared,
                width,
                height,
                &self.config,
                source,
            ) {
                Ok(coeffs) => {
                    normalized.scale = coeffs.scale;
                    if let Some(warning) = &coeffs.warning {
                        let message = format!("Channel {}: {}", ch + 1, warning.as_str());
                        normalized
                            .warning
                            .get_or_insert_with(String::new)
                            .push_str(&format!("{message}; "));
                    }
                    normalized.coefficients[ch] = coeffs.clone();
                    apply_normalization(&mut plane, &coeffs, width, height);
                    write_channel(&mut on_grid.pixels, locations, chan, ch, &plane);
                }
                Err(e) => failed = Some(e.to_string()),
            }
        }
        match failed {
            Some(reason) => Err(reason),
            None => Ok(normalized),
        }
    }
}

/// Where a build spools its registered subs: the folder asked for, else a
/// `.subs` folder beside the master.
pub(crate) fn spool_dir_for(spool_dir: Option<&str>, master_fits_path: &str) -> std::path::PathBuf {
    spool_dir
        .map(str::trim)
        .filter(|d| !d.is_empty())
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            let mut dir = std::ffi::OsString::from(master_fits_path.trim());
            dir.push(".subs");
            std::path::PathBuf::from(dir)
        })
}

/// A light calibrated as a build calibrates it, for one accumulating fold
/// into a master of `channels`: a single-channel master made from a color
/// sensor's mosaic keeps folding mosaics.
pub(crate) fn calibrate_for_fold(
    path: &str,
    exposure: Option<f64>,
    calibration: &LightCalibration,
    channels: u32,
) -> Result<CalibratedLight, String> {
    let mosaic = if channels == 1 {
        Mosaic::Keep
    } else {
        Mosaic::Demosaic
    };
    read_calibrated(path, exposure, calibration, mosaic)
        .map(|(light, _)| light)
        .map_err(|(_, e)| format!("'{path}' {e}"))
}

/// The rejection the build applies, from the request token, with
/// PixInsight's default bounds.
pub(crate) fn build_rejection(token: Option<&str>, frames: usize) -> Result<Reject, String> {
    let token = token.unwrap_or("");
    RejectChoice::from_token(token)
        .map(|choice| choice.resolve(frames, RejectBounds::default()))
        .ok_or_else(|| format!("unknown rejection '{}'", token.trim().to_ascii_lowercase()))
}

/// The weighting formula that weighs a sub by the inverse variance of its
/// noise on the reference's scale (PixInsight's noise evaluation weight).
pub(crate) const NOISE_FORMULA: &str = "noiseEvaluation";

/// How each sub is weighted in the build.
pub(crate) enum Weighting {
    None,
    StarSignal(ReferenceSignal),
    Noise,
    Quality(WeightFormula),
}

/// The pixel grid every sub of a master is placed on, and the limits a placed
/// sub must meet.
pub(crate) struct Grid<'a> {
    pub(crate) stars: &'a ReferenceStars,
    pub(crate) size: (u32, u32, u32),
    pub(crate) registration: &'a RegistrationConfig,
    /// The sub that defines the grid, placed as it is rather than registered
    /// onto its own stars. `None` registers every sub.
    pub(crate) defined_by: Option<&'a str>,
    /// Skip a sub of another size instead of resampling it onto the grid.
    pub(crate) same_size_only: bool,
    pub(crate) min_overlap: f64,
    pub(crate) max_eccentricity: Option<f64>,
}

/// A calibrated sub on the grid.
pub(crate) struct Placement {
    pub(crate) on_grid: OnGrid,
    pub(crate) transform: TransformModel,
    /// `None` for the sub that defines the grid.
    pub(crate) registration: Option<RegistrationStats>,
    /// Measured on the calibrated sub before it is placed; `None` when it
    /// cannot be measured.
    pub(crate) quality: Option<FrameQuality>,
    pub(crate) signal: Option<SignalWeight>,
    pub(crate) noise: Option<f64>,
}

impl Placement {
    pub(crate) fn rms_px(&self) -> f64 {
        self.registration
            .as_ref()
            .map_or(0.0, |r| r.rms_residual_px)
    }
}

/// Place one calibrated sub on the grid: register it onto the grid's stars,
/// resample it, and measure it there. A sub that fails a check is refused
/// with the stage and the reason.
pub(crate) fn place(
    path: &str,
    calibrated: &CalibratedLight,
    grid: &Grid<'_>,
    weighting: &Weighting,
) -> Result<Placement, (&'static str, String)> {
    let (gw, gh, gc) = grid.size;
    let image = &calibrated.image;
    if grid.same_size_only && (image.width != gw || image.height != gh || image.channels != gc) {
        return Err((
            "geometry",
            format!(
                "is {}×{}×{}, the grid is {gw}×{gh}×{gc}",
                image.width, image.height, image.channels
            ),
        ));
    }
    let (transform, registration) = if grid.defined_by == Some(path) {
        (TransformModel::identity(), None)
    } else {
        let (transform, stats) = skotiq_imaging::registration::solve_registration_against(
            grid.stars,
            &calibrated.sixteen_bit,
            grid.registration,
        )
        .map_err(|e| ("registration", e.to_string()))?;
        (transform, Some(stats))
    };
    let signal = match weighting {
        Weighting::StarSignal(reference) => Some(
            reference
                .weigh(&calibrated.sixteen_bit, &transform)
                .ok_or_else(|| {
                    (
                        "quality",
                        format!(
                            "fewer than {MIN_SIGNAL_PAIRS} of its stars match the reference's, so its signal cannot be measured"
                        ),
                    )
                })?,
        ),
        _ => None,
    };
    let noise = match weighting {
        Weighting::Noise => noise_of(&calibrated.sixteen_bit),
        _ => None,
    };
    let on_grid = if registration.is_none() {
        OnGrid {
            pixels: image.samples_f64(),
            covered: vec![true; (gw as usize) * (gh as usize)],
        }
    } else {
        OnGrid::new(image, (gw, gh), &transform, grid.registration.interpolator)
    };
    let overlap = on_grid.overlap();
    if overlap < grid.min_overlap {
        return Err((
            "framing",
            format!(
                "{:.1}% field overlap; need at least {:.1}%",
                overlap * 100.0,
                grid.min_overlap * 100.0
            ),
        ));
    }
    // Measured before registration resamples the sub, as PixInsight weights
    // by the noise its calibration measured.
    let quality = pedestal_free_quality(
        &calibrated.sixteen_bit,
        f64::from(calibrated.pedestal),
        &FrameQualityConfig::default(),
    );
    if let (Some(limit), Some(q)) = (grid.max_eccentricity, quality) {
        if q.eccentricity.is_none_or(|e| e > limit) {
            return Err((
                "quality",
                format!(
                    "star eccentricity {:?} exceeds {limit:.2} or could not be measured",
                    q.eccentricity
                ),
            ));
        }
    }
    Ok(Placement {
        on_grid,
        transform,
        registration,
        quality,
        signal,
        noise,
    })
}

/// Why the normalization reference the caller asked for was not used.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ReferenceFallback {
    pub(crate) requested: String,
    pub(crate) used: String,
    pub(crate) reason: String,
}

/// One sub that passed every check, waiting for integration.
struct Accepted {
    temporal_corrected: bool,
    sub: FoldedSub,
    exposure_sec: f64,
    group: usize,
}

/// Fold every group's subs into one master and write it.
///
/// Each sub is calibrated in floating point, registered onto the grid with
/// coverage taken from the warp geometry, normalized to the filter's reference
/// and weighted. The registered subs are then integrated in one batch with
/// PixInsight's rejection for the number of subs, a band of rows at a time, so
/// the result does not depend on the order of the subs. The batch workspace is
/// bounded; source images and output buffers still scale with image dimensions.
pub(crate) fn master_build(args_json: &str) -> Result<MasterBuildResult, String> {
    let args: MasterBuildArgs =
        serde_json::from_str(args_json).map_err(|e| format!("invalid build args: {e}"))?;
    let result = master_build_inner(&args);
    match &result {
        Ok(r) => tracing::info!(
            "master build {:?}: {} of {} subs integrated, {} skipped, {:.0} s",
            args.filter,
            r.frame_count,
            r.frame_count + r.skipped.len(),
            r.skipped.len(),
            r.total_integration_sec
        ),
        Err(e) => tracing::warn!("master build {:?} failed: {e}", args.filter),
    }
    result
}

fn master_build_inner(args: &MasterBuildArgs) -> Result<MasterBuildResult, String> {
    let drizzle = args
        .drizzle
        .as_ref()
        .map(BuildDrizzleArgs::config)
        .transpose()?;
    let scale = args.drizzle.as_ref().map_or(1, |d| d.scale);
    if args.grid_reference.path.trim().is_empty() || args.master_fits_path.trim().is_empty() {
        return Err("build requires gridReference.path and masterFitsPath".to_string());
    }
    if !(0.0..=1.0).contains(&args.min_overlap)
        || args
            .max_eccentricity
            .is_some_and(|v| !v.is_finite() || !(0.0..=1.0).contains(&v))
    {
        return Err("overlap and eccentricity limits must be between 0 and 1".into());
    }
    let total: usize = args.groups.iter().map(|g| g.lights.len()).sum();
    if total == 0 {
        return Err("build requires at least one light".to_string());
    }
    for group in &args.groups {
        for light in &group.lights {
            if !light.exposure_sec.is_finite() || light.exposure_sec < 0.0 {
                return Err(format!(
                    "light '{}' has exposure {} s; an exposure is a non-negative number of seconds",
                    light.path, light.exposure_sec
                ));
            }
        }
    }

    let cancel = RUNS.register(&args.run_id)?;
    check_stage(&cancel, "calibrating", None, None)?;
    let mut cache = MasterCache::default();

    if args.validate_flats {
        for calibration in args
            .groups
            .iter()
            .map(|g| &g.calibration)
            .chain(std::iter::once(&args.grid_reference.calibration))
            .chain(args.normalization_reference.iter().map(|r| &r.calibration))
        {
            if let Some(flat) = cache.flat(&calibration.flat)? {
                validate_flat_response(&flat.image).map_err(|e| {
                    format!(
                        "Flat '{}': {e}. Select another flat or explicitly choose no flat.",
                        calibration.flat.as_deref().unwrap_or_default()
                    )
                })?;
            }
        }
    }
    let reg_cfg = build_registration_config(&args.settings.align)?;
    let interp = reg_cfg.interpolator;
    let grid_masters = cache.calibration(&args.grid_reference.calibration)?;
    let grid = calibrated_light(&args.grid_reference.path, None, &grid_masters).map_err(
        |(_, reason)| format!("the grid reference '{}' {reason}", args.grid_reference.path),
    )?;
    let grid_stars =
        skotiq_imaging::registration::ReferenceStars::detect(&grid.sixteen_bit, &reg_cfg)
            .map_err(|e| format!("the grid reference '{}': {e}", args.grid_reference.path))?;
    let min_stars = min_registration_stars(reg_cfg.transform_kind);
    if grid_stars.len() < min_stars {
        return Err(format!(
            "the grid reference '{}' has only {} detectable stars (need >= {min_stars})",
            args.grid_reference.path,
            grid_stars.len()
        ));
    }
    let grid_id = format!(
        "{:x}",
        Sha256::digest(args.grid_reference.path.trim().as_bytes())
    );
    let (gw, gh, gc) = (grid.image.width, grid.image.height, grid.image.channels);
    let (width, height, chan) = (gw as usize, gh as usize, gc as usize);
    let (ow, oh) = (
        gw.checked_mul(scale).ok_or("Drizzle width overflows")?,
        gh.checked_mul(scale).ok_or("Drizzle height overflows")?,
    );
    drop(grid);

    // The normalization reference: a sub of this master's own filter, placed
    // on the grid. When the requested one cannot serve, the next sub that can
    // is used and the substitution is logged and reported.
    let norm_cfg = if args.settings.normalization.enabled {
        Some(build_normalization_config(&args.settings.normalization)?)
    } else {
        None
    };
    let requested = args
        .normalization_reference
        .clone()
        .unwrap_or_else(|| args.grid_reference.clone());
    let mut candidates = vec![requested.clone()];
    for group in &args.groups {
        for light in &group.lights {
            if !candidates.iter().any(|r| r.path == light.path) {
                candidates.push(BuildReferenceArgs {
                    path: light.path.clone(),
                    calibration: group.calibration.clone(),
                });
            }
        }
    }
    // Keep only the normalization reference's fitted group in memory; other
    // groups are fitted and released as their lights are spooled.
    let mut reference_fit = None;
    let mut reference_group = None;
    let mut chosen = None;
    let mut first_refusal: Option<String> = None;
    for reference in candidates {
        check_stage(&cancel, "reference", None, None)?;
        let member = args.groups.iter().enumerate().find_map(|(group, g)| {
            g.lights
                .iter()
                .position(|l| l.path == reference.path)
                .map(|index| (group, index))
        });
        if args.temporal_flats && member.map(|(g, _)| g) != reference_group {
            reference_group = member.map(|(g, _)| g);
            reference_fit = if let Some((g, _)) = member {
                let group = &args.groups[g];
                let masters = cache.calibration(&group.calibration)?;
                super::temporal::TemporalBatch::fit(
                    group,
                    &masters,
                    &grid_stars,
                    &reg_cfg,
                    &cancel,
                )?
            } else {
                None
            };
        }
        let refusal = (|| -> Result<_, String> {
            let masters = cache.calibration(&reference.calibration)?;
            let model =
                member.and_then(|(_, index)| reference_fit.as_ref().map(|f| f.for_light(index)));
            let (light, _) =
                read_with_temporal(&reference.path, None, &masters, Mosaic::Demosaic, model)
                    .map_err(|(_, e)| e)?;
            let (transform, _) = skotiq_imaging::registration::solve_registration_against(
                &grid_stars,
                &light.sixteen_bit,
                &reg_cfg,
            )
            .map_err(|e| format!("does not register: {e}"))?;
            let on_grid = OnGrid::new(&light.image, (gw, gh), &transform, interp);
            let detection = on_grid.detection(gw, gh, gc, light.pedestal);
            let quality = aligned_quality(&detection, &FrameQualityConfig::default())
                .ok_or("its star shapes cannot be measured")?;
            if let Some(limit) = args.max_eccentricity {
                if quality.eccentricity.is_none_or(|e| e > limit) {
                    return Err(format!(
                        "star eccentricity {:?} exceeds {limit:.2}",
                        quality.eccentricity
                    ));
                }
            }
            if on_grid.overlap() < args.min_overlap {
                return Err(format!(
                    "{:.1}% field overlap; need at least {:.1}%",
                    on_grid.overlap() * 100.0,
                    args.min_overlap * 100.0
                ));
            }
            Ok((light, on_grid, detection))
        })();
        match refusal {
            Ok(found) => {
                chosen = Some((found, reference.path));
                break;
            }
            Err(reason) => {
                let reason = format!("'{}' {reason}", reference.path);
                tracing::warn!("normalization reference refused: {reason}");
                first_refusal.get_or_insert(reason);
            }
        }
    }
    let ((reference_light, reference_on_grid, reference_detection), normalization_path) =
        chosen.ok_or_else(|| {
            format!(
                "No normalization reference passes registration, overlap and star-shape limits ({}). Review the reference and excluded frames.",
                first_refusal.clone().unwrap_or_default()
            )
        })?;
    let normalization_fallback = (normalization_path != requested.path).then(|| {
        let fallback = ReferenceFallback {
            requested: requested.path.clone(),
            used: normalization_path.clone(),
            reason: first_refusal.clone().unwrap_or_default(),
        };
        tracing::warn!(
            "normalizing {:?} to '{}' instead of the requested '{}': {}",
            args.filter,
            fallback.used,
            fallback.requested,
            fallback.reason
        );
        fallback
    });
    let normalization = norm_cfg.map(|cfg| {
        let dispersions = channel_dispersions(&reference_light.image, &cfg);
        NormalizationReference::new(cfg, &reference_on_grid, dispersions, gw, gh, gc)
    });
    let formula = args.settings.weighting.formula.trim();
    let weighting = if !args.settings.weighting.enabled {
        Weighting::None
    } else if formula.eq_ignore_ascii_case(STAR_SIGNAL_FORMULA) {
        Weighting::StarSignal(
            ReferenceSignal::measure(&reference_light.sixteen_bit, &reference_detection)
                .ok_or_else(|| {
                    "the normalization reference has too few unsaturated stars to weight by"
                        .to_string()
                })?,
        )
    } else if formula.eq_ignore_ascii_case(NOISE_FORMULA) {
        Weighting::Noise
    } else {
        Weighting::Quality(build_weight_formula(&args.settings.weighting)?)
    };
    drop((reference_light, reference_on_grid, reference_detection));
    drop(grid_masters);

    let budget = args
        .memory_budget_mb
        .map(|mb| (mb as usize) << 20)
        .unwrap_or(DEFAULT_MEMORY_BUDGET);
    let spool_dir = spool_dir_for(args.spool_dir.as_deref(), &args.master_fits_path);
    let spool_budget = if drizzle.is_some() {
        budget / 2
    } else {
        budget
    };
    let mut spool = super::spool::FrameSpool::new(
        ow as usize,
        oh as usize,
        chan,
        total,
        spool_budget,
        &spool_dir,
    )?;
    let mut overlap_spool = if drizzle.is_some() {
        Some(super::spool::FrameSpool::new(
            ow as usize,
            oh as usize,
            1,
            total,
            budget / 2,
            &spool_dir.with_extension("overlap"),
        )?)
    } else {
        None
    };

    let grid_placement = Grid {
        stars: &grid_stars,
        size: (gw, gh, gc),
        registration: &reg_cfg,
        defined_by: None,
        same_size_only: true,
        min_overlap: args.min_overlap,
        max_eccentricity: args.max_eccentricity,
    };
    let mut accepted: Vec<Accepted> = Vec::new();
    let mut weights = Vec::new();
    let mut skipped = Vec::new();
    let mut groups = Vec::new();
    let mut done = 0u32;
    for (group_index, group) in args.groups.iter().enumerate() {
        let label = if group.label.trim().is_empty() {
            "group".to_string()
        } else {
            group.label.trim().to_string()
        };
        let calibration = group
            .lights
            .first()
            .map(|l| build_calibration_report(&l.path, &group.calibration))
            .unwrap_or_else(|| build_calibration_report("", &group.calibration));
        let masters = cache.calibration(&group.calibration)?;
        let temporal = if reference_group == Some(group_index) {
            reference_fit.take()
        } else if args.temporal_flats {
            super::temporal::TemporalBatch::fit(group, &masters, &grid_stars, &reg_cfg, &cancel)?
        } else {
            None
        };
        let skipped_before = skipped.len();
        let mut summary = GroupSummary {
            label: label.clone(),
            offered: group.lights.len(),
            folded: 0,
            skipped: 0,
            integration_sec: 0.0,
            calibration,
            dark_scale: None,
            temporal_flats_applied: args.temporal_flats.then_some(0),
        };
        for (index, light) in group.lights.iter().enumerate() {
            check_stage(&cancel, "registering", Some(done), Some(total as u32))?;
            emit_integration_progress(
                "registering",
                FRACTION_INTEGRATE * done as f32 / total as f32,
                Some(done),
                Some(total as u32),
            );
            done += 1;
            let mut skip = |stage: &str, reason: String| {
                skipped.push(SkippedSub {
                    path: light.path.clone(),
                    group: label.clone(),
                    stage: stage.to_string(),
                    reason,
                });
            };
            let exposure = (light.exposure_sec > 0.0).then_some(light.exposure_sec);
            let model = temporal.as_ref().map(|f| f.for_light(index));
            let calibrated = match read_with_temporal(
                &light.path,
                exposure,
                &masters,
                Mosaic::Demosaic,
                model,
            ) {
                Ok((image, _)) => image,
                Err((stage, reason)) => {
                    skip(stage, reason);
                    continue;
                }
            };
            let temporal_corrected = !calibrated.already_calibrated
                && model.is_some_and(|m| m.has_temporal_correction());
            if (calibrated.dark_scale - 1.0).abs() > 1e-9 {
                summary.dark_scale = Some(calibrated.dark_scale);
            }
            let Placement {
                mut on_grid,
                transform,
                registration,
                quality,
                signal,
                noise,
            } = match place(&light.path, &calibrated, &grid_placement, &weighting) {
                Ok(placed) => placed,
                Err((stage, reason)) => {
                    skip(stage, reason);
                    continue;
                }
            };
            let stats = registration.expect("every sub of a build is registered");
            let Some(quality) = quality else {
                skip("quality", "its quality could not be measured".to_string());
                continue;
            };
            let Normalized {
                scale,
                coefficients,
                warning: normalization_warning,
            } = match normalization
                .as_ref()
                .map(|n| n.normalize(&mut on_grid, &n.dispersions_of(&calibrated.image)))
            {
                None => Normalized {
                    scale: 1.0,
                    coefficients: vec![NormalizationCoeffs::identity(); chan],
                    warning: None,
                },
                Some(Ok(normalized)) => normalized,
                Some(Err(reason)) => {
                    skip("normalization", reason);
                    continue;
                }
            };
            let weight = match &weighting {
                Weighting::StarSignal(_) => signal.map(|s| s.weight).unwrap_or(0.0),
                Weighting::Noise => match noise {
                    Some(n) if n * scale > 0.0 => 1.0 / (n * scale).powi(2),
                    _ => 0.0,
                },
                Weighting::Quality(formula) => {
                    accumulation_weights(std::slice::from_ref(&quality), formula)[0]
                }
                Weighting::None => 1.0,
            };
            if !(weight.is_finite() && weight > 0.0) {
                skip("quality", "its integration weight is zero".to_string());
                continue;
            }
            if let Some(config) = &drizzle {
                drop(on_grid);
                let mut pixels = image_to_f64(&calibrated.image);
                for y in 0..height {
                    for x in 0..width {
                        let (rx, ry) = transform.apply(x as f64, y as f64);
                        for (ch, coefficient) in coefficients.iter().enumerate().take(chan) {
                            let index = (y * width + x) * chan + ch;
                            pixels[index] =
                                coefficient.apply_at(pixels[index], rx, ry, width, height);
                        }
                    }
                }
                drop(calibrated);
                let frame = DrizzleFrame {
                    pixels: &pixels,
                    width: gw,
                    height: gh,
                    channels: gc,
                    transform: &transform,
                    weight: 1.0,
                };
                // Flux, overlap and returned f32 bands share at most a quarter
                // of the working budget. Source and final-master buffers are separate.
                let band_rows =
                    (budget / 4 / (ow as usize * (chan + 1) * 16)).clamp(1, oh as usize);
                for y0 in (0..oh as usize).step_by(band_rows) {
                    check_stage(&cancel, "drizzling", Some(done), Some(total as u32))?;
                    let band = drizzle_frame_rows(
                        &frame,
                        gw,
                        gh,
                        config,
                        y0,
                        band_rows.min(oh as usize - y0),
                    )
                    .map_err(|e| format!("drizzle failed: {e}"))?;
                    spool.push_rows(&band.pixels)?;
                    overlap_spool.as_mut().unwrap().push_rows(&band.weights)?;
                }
            } else {
                let samples: Vec<f32> = on_grid.pixels.iter().map(|&v| v as f32).collect();
                spool.push(&samples)?;
            }
            weights.push(weight);
            let m = transform.matrix;
            accepted.push(Accepted {
                temporal_corrected,
                sub: FoldedSub {
                    path: light.path.clone(),
                    group: label.clone(),
                    weight,
                    transparency: signal.map(|s| s.transparency),
                    noise_ratio: signal.map(|s| s.noise_ratio),
                    normalization_warning,
                    stars_matched: stats.inlier_count,
                    rms_px: stats.rms_residual_px,
                    rotation_deg: m[1][0].atan2(m[0][0]).to_degrees(),
                    shift_px: [m[0][2], m[1][2]],
                },
                exposure_sec: light.exposure_sec,
                group: group_index,
            });
        }
        summary.skipped = skipped.len() - skipped_before;
        groups.push(summary);
    }
    check_stage(&cancel, "integrating", Some(done), Some(total as u32))?;

    if accepted.is_empty() {
        let outcome = NoSubsIntegrated {
            kind: NO_SUBS_KIND.to_string(),
            filter: args.filter.clone(),
            offered: total,
            skipped: skipped.clone(),
        };
        tracing::warn!(
            "no sub of {:?} could be integrated; first reasons: {:?}",
            args.filter,
            skipped
                .iter()
                .take(3)
                .map(|s| &s.reason)
                .collect::<Vec<_>>()
        );
        return Err(serde_json::to_string(&outcome)
            .unwrap_or_else(|_| format!("none of the {total} subs could be integrated")));
    }

    let reject = build_rejection(args.rejection.as_deref(), spool.len())?;
    let config = IntegrationConfig {
        combine: Combine::Mean,
        reject,
        output_type: PixelType::F32,
        generate_rejection_map: false,
        generate_weight_map: false,
        min_coverage: 1,
    };
    let integrated = integrate_spool(
        &spool,
        overlap_spool.as_ref(),
        &weights,
        &config,
        budget,
        &cancel,
        (done, total),
    )?;
    drop(spool);
    drop(overlap_spool);
    for a in &accepted {
        groups[a.group].folded += 1;
        if a.temporal_corrected {
            if let Some(count) = &mut groups[a.group].temporal_flats_applied {
                *count += 1;
            }
        }
        groups[a.group].integration_sec += a.exposure_sec;
    }
    let folded: Vec<FoldedSub> = accepted.into_iter().map(|a| a.sub).collect();

    emit_integration_progress("writing", FRACTION_WRITE, Some(done), Some(total as u32));
    if let Some(path) = &args.coverage_fits_path {
        let mut header = FitsHeader::new();
        header.set_int("NFRAMES", folded.len() as i64);
        header.set_string("GRIDREF", &grid_id);
        header.add_history("Subs whose warp covers each pixel, rejected samples included");
        ensure_parent_dir(Path::new(path))?;
        write_fits(
            Path::new(path),
            &ImageData::from_f32(ow, oh, gc, &integrated.coverage),
            &header,
        )
        .map_err(|e| format!("failed to write coverage: {e:?}"))?;
    }
    let image = ImageData::from_f32(ow, oh, gc, &integrated.master);
    let master_path = Path::new(&args.master_fits_path);
    ensure_parent_dir(master_path)?;
    let seconds: f64 = groups.iter().map(|g| g.integration_sec).sum();
    let optics = fits_header_of(&normalization_path);
    let rejection = reject_label(&reject);
    let mut header = MasterHeader {
        cards: ProductCards::master(MasterFrameKind::Light)
            .with_calstat("Skotiq multi-night master")
            .with_frames(folded.len() as i64)
            .with_combined(folded.len() as i64),
        optics: optics.as_ref(),
        integration_s: Some(seconds),
        filter: args.filter.as_deref(),
        object: args.target.as_deref(),
        instrument: None,
        date_obs: None,
        sub_exposure_s: None,
        rejection: Some(&rejection),
        calibration_warns: None,
    }
    .header();
    header.set_string("GRIDREF", &grid_id);
    header.set_float("TOTALEXP", seconds);
    header.set_int("DRIZSCAL", scale as i64);
    header.set_string("NORMMODE", &args.settings.normalization.mode);
    if let Some(d) = &drizzle {
        header.set_float("PIXFRAC", d.pixfrac);
        header.add_history("Drizzled calibrated source pixels; geometric overlap and quality weighted, batch rejection on the output grid");
    }
    header.add_history(&format!(
        "Registered onto {}",
        file_name(args.grid_reference.path.trim())
    ));
    header.add_history(&format!("Normalized to {}", file_name(&normalization_path)));
    if let Some(fallback) = &normalization_fallback {
        header.add_history(&format!(
            "Requested normalization reference {} not used: {}",
            file_name(&fallback.requested),
            fallback.reason
        ));
    }
    header.add_history(FLOAT_CALIBRATION_HISTORY);
    header.add_history(&format!(
        "Batch integration: weighted mean, rejection {}, {} of {} samples rejected",
        reject_label(&reject),
        integrated.rejected,
        integrated.samples
    ));
    header.add_history(&format!(
        "Weights: {}",
        if args.settings.weighting.enabled {
            formula
        } else {
            "none"
        }
    ));
    for group in &groups {
        header.add_history(&format!(
            "Group '{}': {} of {} subs integrated, {:.0} s",
            group.label, group.folded, group.offered, group.integration_sec
        ));
        if let Some(k) = group.dark_scale {
            header.add_history(&format!("  dark scaled by the exposure ratio {k:.4}"));
        }
        if let Some(n) = group.temporal_flats_applied {
            header.add_history(&format!(
                "  Temporal Flats: correction on {n} of {} folded lights",
                group.folded
            ));
        }
        for applied in &group.calibration.masters {
            header.add_history(&format!(
                "  {}: {}",
                applied.kind,
                applied.path.as_deref().unwrap_or("none")
            ));
        }
    }
    write_fits(master_path, &image, &header)
        .map_err(|e| format!("failed to write master: {e:?}"))?;
    let wcs_source = attach_wcs(
        &mut header,
        &args.grid_reference.path,
        master_path,
        (ow, oh),
    );
    // A copied reference WCS describes the original grid; a fresh ASTAP solve
    // already describes the output dimensions.
    if scale != 1 && wcs_source.as_ref().is_some_and(|s| s.inherited) {
        skotiq_imaging::wcs_sip::rescale_header_wcs(
            &mut header,
            skotiq_imaging::wcs_sip::GridScale::Finer(scale),
        );
    }
    let wcs_source = wcs_source.map(|s| s.description);
    if let Some(source) = &wcs_source {
        header.add_history(&format!("WCS: {source}"));
        write_fits(master_path, &image, &header)
            .map_err(|e| format!("failed to write master: {e:?}"))?;
    }
    let preview_path = match args.preview_png_path.as_deref().map(str::trim) {
        Some(p) if !p.is_empty() => {
            write_preview_png(&image, Path::new(p))?;
            Some(p.to_string())
        }
        _ => None,
    };
    emit_integration_progress("done", FRACTION_DONE, Some(done), Some(total as u32));

    let mut rms: Vec<f64> = folded.iter().map(|f| f.rms_px).collect();
    rms.sort_by(f64::total_cmp);
    Ok(MasterBuildResult {
        master_path: args.master_fits_path.clone(),
        preview_path,
        filter: args.filter.clone(),
        frame_count: folded.len(),
        total_integration_sec: seconds,
        width: ow,
        height: oh,
        rejected: integrated.rejected,
        coverage_path: args.coverage_fits_path.clone(),
        median_rms_px: rms.get(rms.len() / 2).copied(),
        groups,
        folded,
        skipped,
        rejection: reject_label(&reject),
        normalization_reference: normalization_path,
        normalization_fallback,
        wcs_source,
        drizzle_scale: args.drizzle.as_ref().map_or(0, |d| d.scale),
        normalization_mode: args.settings.normalization.mode.clone(),
    })
}

/// The `kind` of the error a build returns when no sub could be integrated.
pub(crate) const NO_SUBS_KIND: &str = "noSubsIntegrated";

/// The error payload of a build in which no sub could be integrated, so the
/// caller can report the filter and carry on with the others.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct NoSubsIntegrated {
    pub(crate) kind: String,
    pub(crate) filter: Option<String>,
    pub(crate) offered: usize,
    pub(crate) skipped: Vec<SkippedSub>,
}

/// The integrated master on the grid, its per-pixel coverage, the rejection
/// map when asked for and the totals.
pub(crate) struct Integrated {
    pub(crate) master: Vec<f32>,
    pub(crate) coverage: Vec<f32>,
    pub(crate) rejection_map: Option<Vec<f32>>,
    pub(crate) rejected: u64,
    pub(crate) samples: u64,
    pub(crate) uncovered: u64,
    pub(crate) frames_integrated: usize,
}

/// Integrate every spooled sub by `config`, reading the same band of rows
/// from each, into a float master. Pixels no sub covers are 0.
pub(crate) fn integrate_spool(
    spool: &super::spool::FrameSpool,
    overlap_spool: Option<&super::spool::FrameSpool>,
    weights: &[f64],
    config: &IntegrationConfig,
    budget: usize,
    cancel: &CancelToken,
    progress: (u32, usize),
) -> Result<Integrated, String> {
    let (width, height, channels) = spool.geometry();
    let n = spool.len();
    let row_bytes = width * (channels + usize::from(overlap_spool.is_some())) * 8 * n;
    let rows = (budget / row_bytes.max(1)).clamp(1, height);
    let config = IntegrationConfig {
        output_type: PixelType::F32,
        generate_weight_map: false,
        ..config.clone()
    };
    let mut master = Vec::with_capacity(width * height * channels);
    let mut coverage = Vec::with_capacity(width * height * channels);
    let mut rejection_map = config
        .generate_rejection_map
        .then(|| Vec::with_capacity(width * height * channels));
    let (mut rejected, mut samples, mut uncovered) = (0u64, 0u64, 0u64);
    let mut frames_integrated = 0;
    let mut buffers: Vec<Vec<f64>> = vec![Vec::new(); n];
    let mut overlaps: Vec<Vec<f64>> = if overlap_spool.is_some() {
        vec![Vec::new(); n]
    } else {
        Vec::new()
    };
    let mut y0 = 0;
    while y0 < height {
        let band = rows.min(height - y0);
        check_stage(
            cancel,
            "integrating",
            Some(progress.0),
            Some(progress.1 as u32),
        )?;
        emit_integration_progress(
            "integrating",
            FRACTION_INTEGRATE
                + (FRACTION_INTEGRATE_DONE - FRACTION_INTEGRATE) * y0 as f32 / height as f32,
            Some(progress.0),
            Some(progress.1 as u32),
        );
        for (i, buffer) in buffers.iter_mut().enumerate() {
            spool.read_rows(i, y0, band, buffer)?;
        }
        if let Some(spool) = overlap_spool {
            for (i, buffer) in overlaps.iter_mut().enumerate() {
                spool.read_rows(i, y0, band, buffer)?;
            }
        }
        let spatial: Vec<&[f64]> = overlaps.iter().map(|v| v.as_slice()).collect();
        let frames: Vec<IntegrationFrame<'_>> = buffers
            .iter()
            .zip(weights)
            .map(|(pixels, &weight)| IntegrationFrame {
                pixels,
                weight,
                coverage: None,
            })
            .collect();
        let out = integrate_frames_with_spatial_weights(
            &frames,
            &spatial,
            width as u32,
            band as u32,
            channels as u32,
            &config,
        )
        .map_err(|e| format!("integration failed: {e}"))?;
        rejected += out.stats.total_rejected;
        samples += out.stats.total_samples;
        uncovered += out.stats.uncovered_pixels;
        frames_integrated = out.stats.frames_integrated;
        if let Some(map) = rejection_map.as_mut() {
            map.extend(
                out.rejection_map
                    .as_ref()
                    .and_then(ImageData::as_f32)
                    .ok_or("integration returned no rejection map")?,
            );
        }
        let values = out
            .master
            .as_f32()
            .ok_or("integration returned no float master")?;
        let mut counts = vec![0u32; values.len()];
        counts
            .par_chunks_mut(4096)
            .enumerate()
            .for_each(|(chunk, counts)| {
                let start = chunk * 4096;
                let len = counts.len();
                for buffer in &buffers {
                    for (count, v) in counts.iter_mut().zip(&buffer[start..start + len]) {
                        *count += u32::from(v.is_finite());
                    }
                }
            });
        for (v, &count) in values.iter().zip(&counts) {
            coverage.push(count as f32);
            master.push(if count == 0 { 0.0 } else { *v });
        }
        y0 += band;
    }
    Ok(Integrated {
        master,
        coverage,
        rejection_map,
        rejected,
        samples,
        uncovered,
        frames_integrated,
    })
}

/// A broad near-black region or a banded readout cannot calibrate light
/// reaching the sensor.
fn validate_flat_response(image: &ImageData) -> Result<(), String> {
    let pixels = image_to_f64(image);
    let mut sampled: Vec<f64> = pixels
        .iter()
        .step_by((pixels.len() / 100_000).max(1))
        .copied()
        .collect();
    if sampled.is_empty() || sampled.iter().any(|v| !v.is_finite()) {
        return Err("contains missing or non-finite response".into());
    }
    sampled.sort_by(f64::total_cmp);
    let median = sampled[sampled.len() / 2];
    if median <= 0.0 {
        return Err("has no positive median response".into());
    }
    let dark = sampled.iter().filter(|&&v| v < median * 0.1).count();
    if dark as f64 / sampled.len() as f64 > 0.005 {
        return Err(format!("{:.1}% of the flat has less than 10% of its median response (possible obstruction or shutter band)", 100.0 * dark as f64 / sampled.len() as f64));
    }
    if let Some(bands) = skotiq_imaging::calibration_masters::flat_bands(image) {
        return Err(format!("is banded: {bands}"));
    }
    Ok(())
}

pub(crate) fn check_build_calibration(json: &str) -> Result<serde_json::Value, String> {
    let reference: BuildReferenceArgs = serde_json::from_str(json).map_err(|e| e.to_string())?;
    let mut cache = MasterCache::default();
    let masters = cache.calibration(&reference.calibration)?;
    if let Some(flat) = &masters.flat {
        validate_flat_response(&flat.image)?;
    }
    let _ = calibrated_light(&reference.path, None, &masters).map_err(|(_, e)| e)?;
    let report = build_calibration_report(&reference.path, &reference.calibration);
    // A build scales a dark of another exposure when a bias is present, so
    // that difference does not block it.
    let scales_darks = masters.has_bias();
    for master in &report.masters {
        if master.mismatches.iter().any(|m| {
            !m.within_tolerance
                && !(scales_darks && master.kind == "dark" && m.dimension == "EXPTIME")
        }) {
            return Err(format!(
                "{} calibration mismatch: {:?}",
                master.kind, master.mismatches
            ));
        }
    }
    serde_json::to_value(report).map_err(|e| e.to_string())
}

/// The request keys this module reads (see [`skotiq_wire_fixtures::pin_args`]).
#[cfg(test)]
mod args_fixture_tests {
    #[test]
    fn args_fixture() {
        skotiq_wire_fixtures::pin_args::<super::MasterBuildArgs>("master_accumulate_build");
        skotiq_wire_fixtures::pin_args::<super::BuildReferenceArgs>(
            "master_accumulate_check_calibration",
        );
    }
}
