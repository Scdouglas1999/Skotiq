//! Gradient removal on linear data: fit a smooth sky surface, subtract it, keep
//! the pedestal.
//!
//! Light pollution, moonlight, vignetting residual and amp glow leave a
//! low-spatial-frequency ramp across a master. The ramp is additive and slowly
//! varying, so it is separable from signal by fitting the *sky* — everywhere the
//! frame is not an object — and subtracting the fitted surface.
//!
//! # The estimate
//!
//! 1. A `grid × grid` lattice of square sample boxes covers the frame. Each box
//!    contributes one **sigma-clipped median**: the median of the window, then
//!    the median of what survives a ±[`BOX_CLIP_SIGMA`]·σ cut around it. A star
//!    covering a minority of a box cannot move that number.
//! 2. Boxes reached by a detected star's disk drop out. Stars are found by
//!    [`detect_stars`] over a peak-across-channels luminance plane, which keeps a
//!    star bright in one channel only.
//! 3. A preliminary surface is fitted to what is left, and boxes whose
//!    **residual** against it sits above the `exclusionPercentile` quantile drop
//!    out as object-dominated. The cut is on the residual, not the raw level:
//!    the gradient is the thing being fitted, so a raw-level cut would throw
//!    away the genuinely brighter end of a steep ramp and pull the surface with
//!    it.
//! 4. The survivors feed the crate's iterative residual-clipped least-squares
//!    polynomial fit ([`iterative_residual_fit`]), the same surface solver the
//!    post-session background extractor uses.
//!
//! # Why a polynomial and not an RBF
//!
//! The crate's surface machinery is a 2-D polynomial least-squares solve over
//! normalized coordinates, capped at degree 6 because the normal equations lose
//! conditioning beyond that. There is no radial-basis or thin-plate solver in
//! the tree, and inventing a second surface family would leave two fits that
//! disagree about the same sky. `modelOrder` therefore selects a polynomial
//! degree: 1 is a tilted plane, 2 a bowl (vignetting residual), 4 a rich
//! light-pollution ramp. Sharp localized glow is not representable by any of
//! them and is out of this operation's scope.
//!
//! # Flux scale
//!
//! The surface is subtracted **relative to its own median over the frame**,
//! never to zero: the output keeps the sky pedestal the master was integrated
//! at, so faint extended signal riding on that pedestal survives and downstream
//! photometry still sees a sky level. The median is taken over a regular lattice
//! spanning the whole frame rather than over the surviving samples, because
//! rejection concentrates the survivors wherever the sky was cleanest and a
//! pedestal read from them would inherit that bias. At `modelOrder = 0` the
//! surface is a constant, its median equals it, and the operation is an exact
//! clone of its input.

use rayon::prelude::*;
use serde_json::{json, Value};

use crate::background_extraction::{
    eval_poly, iterative_residual_fit, normalise_xy, poly_terms, solve_poly_fit, Sample,
};
use crate::detection_plane::{collapse_channels, ChannelCollapse, DetectionPlane, Quantize};
use crate::recipe::{
    DarkroomOp, OpApplied, OpContext, OpError, OpImage, OpStage, ParamSpec, ParamValue, Params,
};
use crate::robust_stats::{median_and_sigma, median_in_place, percentile_nearest_rank};
use crate::{detect_stars_in_plane, StarDetectionConfig};
use crate::{FitsHeader, ImageData};

/// Tightest sample spacing the fit accepts, in pixels.
const SAMPLE_SPACING_MIN: f64 = 8.0;
/// Widest sample spacing the fit accepts, in pixels.
const SAMPLE_SPACING_MAX: f64 = 1024.0;
/// Sample spacing when the parameter is absent, in pixels.
const SAMPLE_SPACING_DEFAULT: f64 = 64.0;

/// Lowest exclusion quantile: keeping under 5% of the boxes cannot determine a
/// surface on any realistic frame.
const EXCLUSION_PERCENTILE_MIN: f64 = 0.05;
/// Highest exclusion quantile; `1.0` keeps every box.
const EXCLUSION_PERCENTILE_MAX: f64 = 1.0;
/// Exclusion quantile when the parameter is absent: the top quarter of the
/// residual distribution is treated as object contamination.
const EXCLUSION_PERCENTILE_DEFAULT: f64 = 0.75;

/// Lowest polynomial degree; `0` is a constant surface and an exact clone.
const MODEL_ORDER_MIN: u32 = 0;
/// Highest polynomial degree the normal equations stay conditioned for.
const MODEL_ORDER_MAX: u32 = 6;
/// Polynomial degree when the parameter is absent.
const MODEL_ORDER_DEFAULT: u32 = 2;

/// Fewest sample boxes per axis. Six per axis is 36 boxes, one more than the 28
/// terms of the highest supported degree.
const GRID_MIN: usize = 6;
/// Most sample boxes per axis.
const GRID_MAX: usize = 256;

/// Sample box side as a fraction of the sample spacing, so boxes sample the sky
/// without tiling over it.
const SAMPLE_BOX_FRACTION: f64 = 0.25;
/// Narrowest sample box, in pixels.
const SAMPLE_BOX_MIN: usize = 3;
/// Widest sample box, in pixels.
const SAMPLE_BOX_MAX: usize = 63;

/// Sigma cut applied inside one sample box before its median is taken.
const BOX_CLIP_SIGMA: f64 = 3.0;
/// Low-side residual clip of the surface fit. Looser than the high side: a real
/// background dip is not a contaminant.
const RESIDUAL_CLIP_SIGMA_LOW: f64 = 3.0;
/// High-side residual clip of the surface fit. Tighter than the low side: star
/// wings and faint nebulosity are the outliers that bias a sky fit.
const RESIDUAL_CLIP_SIGMA_HIGH: f64 = 2.0;

/// Mask radius as a multiple of a detected star's HFR; three HFR covers the
/// visible disk plus its wings for a Gaussian PSF.
const STAR_MASK_RADIUS_FACTOR: f64 = 3.0;
/// Smallest mask radius, in pixels, so even a marginal detection protects a few
/// pixels.
const STAR_MASK_RADIUS_MIN: f64 = 3.0;
/// Largest mask radius as a fraction of the shortest side, so a bloated
/// detection cannot mask out the frame.
const STAR_MASK_RADIUS_FRACTION: f64 = 0.1;

/// Quantile of the luminance plane mapped to zero.
const LUMINANCE_LOW_QUANTILE: f64 = 0.001;
/// Quantile of the luminance plane mapped to the detector's saturation limit
/// ([`crate::detection_plane::RESCALED_FULL_SCALE`]).
const LUMINANCE_HIGH_QUANTILE: f64 = 0.999;

/// Pixels sampled when estimating the luminance quantiles. The stride follows
/// from the pixel count, so it never depends on how the work is scheduled.
const LUMINANCE_SAMPLE_BUDGET: usize = 262_144;

/// Lattice points per axis used to read the fitted surface's median level. Odd,
/// so the frame center is one of them.
const PEDESTAL_LATTICE: usize = 65;

const SUMMARY: &str = "Fits a smooth background model from a star-rejected sample lattice and subtracts it, keeping the frame's pedestal.";

const SAMPLE_SPACING: ParamSpec = ParamSpec::number(
    "sampleSpacing",
    "Sample spacing (master pixels)",
    SAMPLE_SPACING_MIN,
    SAMPLE_SPACING_MAX,
)
.or(ParamValue::Number(SAMPLE_SPACING_DEFAULT))
.about("Spacing in master pixels between background sample boxes.");
const EXCLUSION_PERCENTILE: ParamSpec = ParamSpec::number(
    "exclusionPercentile",
    "Darkest-sample fraction kept",
    EXCLUSION_PERCENTILE_MIN,
    EXCLUSION_PERCENTILE_MAX,
)
.or(ParamValue::Number(EXCLUSION_PERCENTILE_DEFAULT))
.about("Fraction of the darkest samples kept, so nebulosity does not become background.");
const MODEL_ORDER: ParamSpec = ParamSpec::integer(
    "modelOrder",
    "Background polynomial degree",
    MODEL_ORDER_MIN,
    MODEL_ORDER_MAX,
)
.or(ParamValue::Integer(MODEL_ORDER_DEFAULT))
.about("Polynomial degree of the background surface.");
const PARAMS: &[ParamSpec] = &[SAMPLE_SPACING, EXCLUSION_PERCENTILE, MODEL_ORDER];

/// Removes a smooth background gradient from linear data while preserving the
/// sky pedestal.
pub struct BackgroundExtractV1;

/// One step's validated parameters.
pub(crate) struct Settings {
    /// Distance between sample-box centers, in full-resolution pixels.
    pub(crate) sample_spacing: f64,
    /// Quantile of the preliminary-fit residual distribution above which a box
    /// is dropped as object-contaminated.
    pub(crate) exclusion_percentile: f64,
    /// Degree of the fitted polynomial surface.
    pub(crate) model_order: usize,
}

/// A detected star's masked disk, in pixels at the render level.
pub(crate) struct StarDisk {
    /// Center, x.
    pub(crate) x: f64,
    /// Center, y.
    pub(crate) y: f64,
    /// Masked radius.
    pub(crate) radius: f64,
}

impl DarkroomOp for BackgroundExtractV1 {
    fn id(&self) -> &'static str {
        "background_extract"
    }

    fn version(&self) -> u32 {
        1
    }

    fn stage(&self) -> OpStage {
        OpStage::Linear
    }

    fn summary(&self) -> &'static str {
        SUMMARY
    }

    fn params(&self) -> &'static [ParamSpec] {
        PARAMS
    }

    fn validate_params(&self, params: &Value) -> Result<(), OpError> {
        self.read_settings(params).map(|_| ())
    }

    fn apply(&self, image: &OpImage, params: &Value, ctx: &OpContext) -> Result<OpImage, OpError> {
        Ok(self.apply_measured(image, params, ctx)?.image)
    }

    fn apply_measured(
        &self,
        image: &OpImage,
        params: &Value,
        ctx: &OpContext,
    ) -> Result<OpApplied, OpError> {
        let settings = self.read_settings(params)?;
        let Subtracted {
            data: out,
            pedestals: _,
            residual_sigmas,
            sample_counts,
        } = self.subtract(image, &settings, ctx)?;

        let measurement = json!({
            "modelOrder": settings.model_order,
            RESIDUAL_SIGMA: residual_sigmas,
            SAMPLES_USED: sample_counts,
        });
        Ok(OpApplied::measured(image.with_data(out)?, measurement))
    }
}

/// Measurement key: each channel's sky residual after the fit, in ADU.
const RESIDUAL_SIGMA: &str = "residualSigma";
/// Measurement key: how many sample boxes each channel's fit used.
const SAMPLES_USED: &str = "samplesUsed";

/// The largest per-channel sky residual a step reported, or `None` when its
/// measurement carries none.
pub fn measured_residual(measurement: &Value) -> Option<f64> {
    measurement
        .get(RESIDUAL_SIGMA)
        .and_then(Value::as_array)
        .map(|values| {
            values
                .iter()
                .filter_map(Value::as_f64)
                .fold(0.0_f64, f64::max)
        })
}

/// The fewest sample boxes any channel's fit used, or `None` when the
/// measurement carries none.
pub fn measured_fewest_samples(measurement: &Value) -> Option<u64> {
    measurement
        .get(SAMPLES_USED)
        .and_then(Value::as_array)
        .and_then(|values| values.iter().filter_map(Value::as_u64).min())
}

/// One channel-interleaved frame with its fitted surfaces subtracted.
struct Subtracted {
    data: Vec<f32>,
    /// Per channel: the surface's median level, which the output keeps.
    pedestals: Vec<f64>,
    residual_sigmas: Vec<f64>,
    sample_counts: Vec<usize>,
}

/// The step at its default spacing and exclusion with a `model_order`
/// surface, on a whole frame outside a recipe. With `keep_pedestal` false the
/// surface's median level is subtracted as well, so the sky sits at zero.
/// Returns the frame as `F32` and each channel's median surface level.
pub fn extract_background_in_frame(
    image: &ImageData,
    model_order: usize,
    keep_pedestal: bool,
) -> Result<(ImageData, Vec<f64>), OpError> {
    let input = OpImage::from_image_data(image, FitsHeader::new())?;
    let op = BackgroundExtractV1;
    let settings = op.read_settings(&json!({ "modelOrder": model_order }))?;
    let mut subtracted = op.subtract(&input, &settings, &OpContext::new())?;
    if !keep_pedestal {
        let channels = subtracted.pedestals.len();
        for (i, v) in subtracted.data.iter_mut().enumerate() {
            *v = (f64::from(*v) - subtracted.pedestals[i % channels]) as f32;
        }
    }
    Ok((
        input.with_data(subtracted.data)?.to_image_data(),
        subtracted.pedestals,
    ))
}

impl BackgroundExtractV1 {
    /// Fit each channel's sky surface and subtract it, keeping the surface's
    /// median level.
    fn subtract(
        &self,
        image: &OpImage,
        settings: &Settings,
        ctx: &OpContext,
    ) -> Result<Subtracted, OpError> {
        ctx.check_cancel()?;

        let width = image.width() as usize;
        let height = image.height() as usize;
        let channels = image.channels() as usize;

        let terms = poly_terms(settings.model_order);
        let stars = star_disks(image, ctx)?;

        let mut coefficients = Vec::with_capacity(channels);
        let mut pedestals = Vec::with_capacity(channels);
        let mut residual_sigmas = Vec::with_capacity(channels);
        let mut sample_counts = Vec::with_capacity(channels);
        for channel in 0..channels {
            ctx.check_cancel()?;
            let plane = channel_plane(image, channel);
            let fit = fit_plane(
                &plane,
                width,
                height,
                settings,
                &stars,
                &format!("channel {channel}"),
                ctx,
            )?
            .map_err(|reason| OpError::Failed {
                op_id: self.id(),
                op_version: self.version(),
                reason,
            })?;
            pedestals.push(fit.pedestal);
            residual_sigmas.push(fit.residual_sigma);
            sample_counts.push(fit.samples_used);
            coefficients.push(fit.coefficients);
        }

        let row_len = width * channels;
        let source = image.data();
        let mut out = vec![0.0_f32; image.len()];
        out.par_chunks_exact_mut(row_len)
            .enumerate()
            .for_each(|(y, row)| {
                if ctx.cancel_requested() {
                    return;
                }
                let source_row = &source[y * row_len..y * row_len + row_len];
                for x in 0..width {
                    let (nx, ny) = normalise_xy(x as f64, y as f64, width as u32, height as u32);
                    for channel in 0..channels {
                        let correction =
                            eval_poly(&coefficients[channel], &terms, nx, ny) - pedestals[channel];
                        let index = x * channels + channel;
                        row[index] = (source_row[index] as f64 - correction) as f32;
                    }
                }
            });
        ctx.check_cancel()?;
        Ok(Subtracted {
            data: out,
            pedestals,
            residual_sigmas,
            sample_counts,
        })
    }

    /// Read and range-check one step's payload. `validate_params` and `apply`
    /// share this, so the two can never disagree about a default.
    fn read_settings(&self, params: &Value) -> Result<Settings, OpError> {
        let p = Params::new(self, params)?;
        p.allow_only(PARAMS)?;
        Ok(Settings {
            sample_spacing: p.number(&SAMPLE_SPACING)?,
            exclusion_percentile: p.number(&EXCLUSION_PERCENTILE)?,
            model_order: p.integer(&MODEL_ORDER)? as usize,
        })
    }
}

/// Detected stars in `image` as masked disks, in pixels at the render level.
///
/// Detection runs over a peak-across-channels luminance plane rescaled
/// between the plane's own [`LUMINANCE_LOW_QUANTILE`] and
/// [`LUMINANCE_HIGH_QUANTILE`] levels, because a linear master's ADU scale is
/// not known in advance.
pub(crate) fn star_disks(image: &OpImage, ctx: &OpContext) -> Result<Vec<StarDisk>, OpError> {
    let width = image.width() as usize;
    let height = image.height() as usize;
    let pixels = width * height;

    ctx.check_cancel()?;
    let luminance = collapse_channels(
        image.data(),
        image.channels() as usize,
        ChannelCollapse::Max,
    );
    ctx.check_cancel()?;

    let stride = (pixels / LUMINANCE_SAMPLE_BUDGET).max(1);
    let mut quantile_samples: Vec<f64> = luminance.iter().step_by(stride).copied().collect();
    quantile_samples.sort_unstable_by(f64::total_cmp);
    let low = percentile_nearest_rank(&quantile_samples, LUMINANCE_LOW_QUANTILE);
    let high = percentile_nearest_rank(&quantile_samples, LUMINANCE_HIGH_QUANTILE);
    let Some(plane) =
        DetectionPlane::from_range(width, height, &luminance, low, high, Quantize::Truncate)
    else {
        // A luminance plane with no measurable range carries no detectable
        // star, so nothing is masked and every box stays in the fit.
        return Ok(Vec::new());
    };
    ctx.check_cancel()?;

    // Masking, not photometry: a compact star must still be masked, so the
    // sharpness ceiling is open and the area/HFR floors are low; the SNR
    // floor stays high enough that faint nebulosity is not called a star,
    // because nebulosity is signal the fit must step around, not mask.
    let config = StarDetectionConfig {
        max_sharpness: 1.0,
        min_area: 3,
        min_hfr: 0.5,
        min_snr: 3.0,
        ..StarDetectionConfig::default()
    };
    let radius_ceiling = width.min(height) as f64 * STAR_MASK_RADIUS_FRACTION;
    Ok(detect_stars_in_plane(plane, &config)
        .into_iter()
        .map(|star| StarDisk {
            x: star.x,
            y: star.y,
            radius: (STAR_MASK_RADIUS_FACTOR * star.hfr).clamp(
                STAR_MASK_RADIUS_MIN,
                STAR_MASK_RADIUS_MIN.max(radius_ceiling),
            ),
        })
        .collect())
}

/// A smooth surface fitted to one plane's sky.
pub(crate) struct PlaneFit {
    /// Polynomial coefficients over normalized coordinates, in
    /// [`poly_terms`] order.
    pub(crate) coefficients: Vec<f64>,
    /// The surface's median over the frame, which the subtraction keeps.
    pub(crate) pedestal: f64,
    /// Robust spread of every star-free sample about the surface.
    pub(crate) residual_sigma: f64,
    /// Samples the final fit used.
    pub(crate) samples_used: usize,
}

/// Fit the sky surface of one `width x height` plane: the sample lattice,
/// star masking, the residual exclusion cut and the clipped least-squares fit
/// described in the module documentation.
///
/// The outer `Result` is cancellation; the inner one is a sample set that cannot
/// determine the surface, with the reason naming `label`.
pub(crate) fn fit_plane(
    plane: &[f64],
    width: usize,
    height: usize,
    settings: &Settings,
    stars: &[StarDisk],
    label: &str,
    ctx: &OpContext,
) -> Result<Result<PlaneFit, String>, OpError> {
    let terms = poly_terms(settings.model_order);
    let n_terms = terms.len();
    let spacing = (settings.sample_spacing * ctx.scale()).max(1.0);
    let grid = grid_for(width, height, spacing);
    let half_box = sample_box_half(spacing);

    let mut samples = collect_samples(plane, width, height, grid, half_box, ctx)?;
    retain_unmasked_samples(&mut samples, stars, half_box);
    let star_free = samples.clone();
    if let Err(reason) = require_enough(
        &samples,
        n_terms,
        settings.model_order,
        label,
        "star masking",
    ) {
        return Ok(Err(reason));
    }
    let Some(preliminary) = solve_poly_fit(&samples, width, height, settings.model_order, n_terms)
    else {
        return Ok(Err(format!(
            "{label} background samples are degenerate, so no degree-{} surface is determined",
            settings.model_order
        )));
    };
    retain_low_residual_samples(
        &mut samples,
        &preliminary,
        &terms,
        width,
        height,
        settings.exclusion_percentile,
    );
    if let Err(reason) = require_enough(
        &samples,
        n_terms,
        settings.model_order,
        label,
        "the exclusion cut",
    ) {
        return Ok(Err(reason));
    }
    let coefficients = match iterative_residual_fit(
        &mut samples,
        width,
        height,
        settings.model_order,
        n_terms,
        RESIDUAL_CLIP_SIGMA_LOW,
        RESIDUAL_CLIP_SIGMA_HIGH,
        0,
    ) {
        Ok(coefficients) => coefficients,
        Err(source) => return Ok(Err(source.to_string())),
    };
    Ok(Ok(PlaneFit {
        pedestal: surface_median(&coefficients, &terms, width, height),
        residual_sigma: residual_sigma(&star_free, &coefficients, &terms, width, height),
        samples_used: samples.len(),
        coefficients,
    }))
}

/// Reject a sample set too small to determine the surface, rather than
/// fitting one the data does not support.
///
/// `after` names the rejection stage that emptied the set, and the message
/// names the two parameters that widen it: a denser lattice puts more boxes
/// between the stars, and a lower degree needs fewer of them.
fn require_enough(
    samples: &[Sample],
    n_terms: usize,
    model_order: usize,
    label: &str,
    after: &str,
) -> Result<(), String> {
    if samples.len() >= n_terms {
        return Ok(());
    }
    Err(format!(
        "{label} kept {} clean background sample{} after {after} but a degree-{model_order} surface needs {n_terms}; lower modelOrder or sampleSpacing",
        samples.len(),
        if samples.len() == 1 { "" } else { "s" }
    ))
}

/// The robust spread of `samples` about the fitted surface: `1.4826 · MAD` of
/// their residuals, in the image's own units.
///
/// It is read over every star-free sample, the ones the exclusion cut and the
/// residual clip removed included, so a surface too stiff to follow the sky
/// shows up as a wider spread instead of being clipped out of its own measure.
fn residual_sigma(
    samples: &[Sample],
    coeffs: &[f64],
    terms: &[(u32, u32)],
    width: usize,
    height: usize,
) -> f64 {
    let mut residuals: Vec<f64> = samples
        .iter()
        .map(|sample| {
            let (nx, ny) = normalise_xy(sample.x, sample.y, width as u32, height as u32);
            sample.value - eval_poly(coeffs, terms, nx, ny)
        })
        .filter(|r| r.is_finite())
        .collect();
    if residuals.is_empty() {
        return 0.0;
    }
    median_and_sigma(&mut residuals).1
}

/// Sample boxes per axis for a spacing in render-level pixels.
///
/// The count is `shortest side / spacing`, so a preview at level `n` — where
/// both the side and the spacing have shrunk by the same factor — lays the same
/// lattice over the same sky as the full render.
fn grid_for(width: usize, height: usize, spacing: f64) -> usize {
    let shortest = width.min(height).max(1);
    let count = (shortest as f64 / spacing).round() as i64;
    (count.clamp(GRID_MIN as i64, GRID_MAX as i64) as usize).min(shortest)
}

/// The lowest surface degree that earns its bend: the first of `fits`
/// (degree and sky residual, lowest degree first) whose residual times `gain`
/// is within the best residual, or is at or below `floor`, the residual a
/// surface that follows the sky exactly still shows. `None` when `fits` is
/// empty.
pub fn choose_degree<D: Copy>(fits: &[(D, f64)], gain: f64, floor: f64) -> Option<D> {
    let best = fits
        .iter()
        .map(|(_, sigma)| *sigma)
        .fold(f64::INFINITY, f64::min);
    fits.iter()
        .find(|(_, sigma)| gain * sigma <= best || *sigma <= floor)
        .map(|(degree, _)| *degree)
}

/// Side of a sample box, in pixels, for a spacing in render-level pixels.
pub(crate) fn sample_box_side(spacing: f64) -> usize {
    sample_box_half(spacing) * 2 + 1
}

/// Half-width of a sample box for a spacing in render-level pixels.
fn sample_box_half(spacing: f64) -> usize {
    let side = ((spacing * SAMPLE_BOX_FRACTION).round() as i64)
        .clamp(SAMPLE_BOX_MIN as i64, SAMPLE_BOX_MAX as i64) as usize;
    (side / 2).max(1)
}

/// One channel of an interleaved image as an `f64` plane.
fn channel_plane(image: &OpImage, channel: usize) -> Vec<f64> {
    let channels = image.channels() as usize;
    image
        .data()
        .iter()
        .skip(channel)
        .step_by(channels)
        .map(|&value| value as f64)
        .collect()
}

/// Lay the sample lattice and take every box's sigma-clipped median.
///
/// Box centers sit at the `(i + 0.5) / grid` fractional positions of each axis,
/// so the lattice is symmetric about the frame and a `grid` of 1 would be one
/// centered box.
fn collect_samples(
    plane: &[f64],
    width: usize,
    height: usize,
    grid: usize,
    half_box: usize,
    ctx: &OpContext,
) -> Result<Vec<Sample>, OpError> {
    let rows: Vec<Vec<Sample>> = (0..grid)
        .into_par_iter()
        .map(|gy| {
            if ctx.cancel_requested() {
                return Vec::new();
            }
            let cy = ((gy as f64 + 0.5) / grid as f64) * (height as f64 - 1.0);
            let mut row = Vec::with_capacity(grid);
            for gx in 0..grid {
                let cx = ((gx as f64 + 0.5) / grid as f64) * (width as f64 - 1.0);
                if let Some(value) = clipped_box_median(plane, width, height, cx, cy, half_box) {
                    row.push(Sample {
                        x: cx,
                        y: cy,
                        value,
                    });
                }
            }
            row
        })
        .collect();
    ctx.check_cancel()?;
    Ok(rows.into_iter().flatten().collect())
}

/// Median of the window around `(cx, cy)` after a ±[`BOX_CLIP_SIGMA`]·σ cut
/// about the window's own median. `None` when the window is empty.
fn clipped_box_median(
    plane: &[f64],
    width: usize,
    height: usize,
    cx: f64,
    cy: f64,
    half: usize,
) -> Option<f64> {
    let half = half as isize;
    let centre_x = cx.round() as isize;
    let centre_y = cy.round() as isize;
    let x0 = (centre_x - half).max(0) as usize;
    let x1 = ((centre_x + half).max(0) as usize).min(width - 1);
    let y0 = (centre_y - half).max(0) as usize;
    let y1 = ((centre_y + half).max(0) as usize).min(height - 1);
    if x1 < x0 || y1 < y0 {
        return None;
    }

    let mut window = Vec::with_capacity((x1 - x0 + 1) * (y1 - y0 + 1));
    for y in y0..=y1 {
        let base = y * width;
        for x in x0..=x1 {
            window.push(plane[base + x]);
        }
    }
    let (centre, sigma) = median_and_sigma(&mut window);
    if sigma <= 0.0 {
        return Some(centre);
    }
    let low = centre - BOX_CLIP_SIGMA * sigma;
    let high = centre + BOX_CLIP_SIGMA * sigma;
    window.retain(|value| *value >= low && *value <= high);
    if window.is_empty() {
        return Some(centre);
    }
    Some(median_in_place(&mut window))
}

/// Drop boxes a detected star's disk reaches into, and boxes holding no
/// measurable level.
fn retain_unmasked_samples(samples: &mut Vec<Sample>, stars: &[StarDisk], half_box: usize) {
    let reach_of_box = half_box as f64;
    samples.retain(|sample| {
        if !sample.value.is_finite() {
            return false;
        }
        !stars.iter().any(|star| {
            let dx = sample.x - star.x;
            let dy = sample.y - star.y;
            let reach = star.radius + reach_of_box;
            dx * dx + dy * dy <= reach * reach
        })
    });
}

/// Drop boxes whose residual against a preliminary surface sits above the
/// `exclusion_percentile` quantile of the residual distribution.
///
/// The quantile is taken over every surviving box before any is removed, so the
/// threshold describes the field rather than the subset it produces. At
/// `exclusion_percentile = 1.0` the ceiling is the largest residual and nothing
/// is dropped.
fn retain_low_residual_samples(
    samples: &mut Vec<Sample>,
    coeffs: &[f64],
    terms: &[(u32, u32)],
    width: usize,
    height: usize,
    exclusion_percentile: f64,
) {
    if samples.is_empty() {
        return;
    }
    let residual_of = |sample: &Sample| {
        let (nx, ny) = normalise_xy(sample.x, sample.y, width as u32, height as u32);
        sample.value - eval_poly(coeffs, terms, nx, ny)
    };
    let mut residuals: Vec<f64> = samples.iter().map(residual_of).collect();
    residuals.sort_unstable_by(f64::total_cmp);
    let ceiling = percentile_nearest_rank(&residuals, exclusion_percentile);
    samples.retain(|sample| {
        let residual = residual_of(sample);
        !residual.is_nan() && residual <= ceiling
    });
}

/// Median level of the fitted surface over the frame — the pedestal the
/// subtraction leaves behind.
///
/// Read from a regular [`PEDESTAL_LATTICE`]-per-axis lattice spanning the whole
/// frame, so it describes the sky the frame covers rather than wherever the
/// surviving samples happened to concentrate.
pub(crate) fn surface_median(
    coeffs: &[f64],
    terms: &[(u32, u32)],
    width: usize,
    height: usize,
) -> f64 {
    let last = PEDESTAL_LATTICE as f64 - 1.0;
    let mut levels = Vec::with_capacity(PEDESTAL_LATTICE * PEDESTAL_LATTICE);
    for row in 0..PEDESTAL_LATTICE {
        let y = (row as f64 / last) * (height as f64 - 1.0);
        for column in 0..PEDESTAL_LATTICE {
            let x = (column as f64 / last) * (width as f64 - 1.0);
            let (nx, ny) = normalise_xy(x, y, width as u32, height as u32);
            levels.push(eval_poly(coeffs, terms, nx, ny));
        }
    }
    median_in_place(&mut levels)
}

#[cfg(test)]
#[path = "background_extract_tests.rs"]
mod background_extract_tests;
