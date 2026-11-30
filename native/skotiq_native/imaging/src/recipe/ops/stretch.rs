//! The linear → stretched boundary: a generalised hyperbolic stretch (GHS)
//! evaluated natively in `f32`.
//!
//! # The transfer function
//!
//! GHS is defined by its slope. With `t = |x − SP|` the one-sided slope is
//! `(1 + b·D·t)^(−(b+1)/b)`, whose integral — the *arm* of the curve — is
//!
//! ```text
//! arm(t) = (1 − (1 + b·D·t)^(−1/b)) / D        b ≠ 0
//! arm(t) = (1 − exp(−D·t)) / D                 b = 0   (the b → 0 limit)
//! ```
//!
//! The curve is that arm reflected about the symmetry point,
//! `S(x) = sign(x − SP)·arm(|x − SP|)`, then mapped onto the unit interval:
//!
//! ```text
//! Y(x) = (S(x) − S(0)) / (S(1) − S(0))
//! ```
//!
//! The normalisation is what makes it a *stretch*: the raw arm has its steepest
//! slope at `SP` and flattens away from it, so rescaling the whole curve back to
//! `[0, 1]` amplifies the neighbourhood of `SP` and compresses the rest. `b`
//! selects the family — `b > 0` hyperbolic, `b = 0` exponential, `b < 0` the
//! integral family, which saturates at `t = 1/(|b|·D)` and is clamped there —
//! and `D` sets how hard the amplification bites. `D = 0` is the identity
//! transfer.
//!
//! Two closed forms fall out and are what the tests assert against: at `b = 1`,
//! `SP = 0` the curve is `Y(x) = x·(1 + D)/(1 + D·x)`; at `b = 0`, `SP = 0` it is
//! `Y(x) = (1 − e^{−D·x})/(1 − e^{−D})`.
//!
//! # Domain
//!
//! Input is linear ADU on no assumed scale, so the operation takes its own
//! normalisation: `blackPoint` and `whitePoint` are in ADU and map to `0` and
//! `1`. Both are required — an ADU scale has no defensible default, and guessing
//! one is how a float master gets read as if it were 16-bit. Output is the
//! display domain `[0, 1]`, which is why this operation emits
//! [`OpStage::Stretched`] and is the one place the stack leaves the linear
//! stage.
//!
//! Every parameter is in value units. None of them is measured in pixels, so
//! none scales with the preview level.
//!
//! # Channels
//!
//! By default one transfer for every channel (a *linked* stretch): the
//! channels keep their order, but a non-linear curve compresses the brighter
//! channel more than the dimmer one, so color washes toward white as it
//! brightens.
//!
//! `colorMode: "luminance"` stretches color without that loss. Each pixel's
//! channel mean `I` is mapped through the curve and all three channels are
//! scaled by the same factor `Y(I) / I`, so the channel ratios — hue and
//! saturation — are exactly those of the linear image. A pixel the common
//! factor would push past `1` in its brightest channel is scaled back until that
//! channel is `1`, which keeps its hue rather than clipping it white. Pixels
//! whose channel mean approaches the white point fade to white: they are the
//! clipped cores of bright stars, where one master saturated before another and
//! the channel ratio is an artifact rather than a color. A mono image is
//! stretched the same way in either mode.

use rayon::prelude::*;
use serde_json::{json, Value};

use crate::recipe::{
    Choice, DarkroomOp, OpContext, OpError, OpImage, OpStage, ParamSpec, ParamValue, Params,
};
use crate::robust_stats::{mad_sigma, percentile_nearest_rank};

const OP_ID: &str = "stretch";
const OP_VERSION: u32 = 1;

/// Widest ADU magnitude accepted for a black or white point.
const POINT_BOUND: f64 = 1e12;

/// Lowest stretch intensity; `0` is the identity transfer.
const D_MIN: f64 = 0.0;
/// Highest stretch intensity. A deep master's sky sits a few thousandths of
/// its range above black, and lifting that to a viewable level with the
/// midtones-transfer family (`b = 1`) needs `D` in the hundreds or more.
const D_MAX: f64 = 10_000.0;
/// Stretch intensity when the parameter is absent.
const D_DEFAULT: f64 = 1.0;

/// Lowest local intensity. Below `0` the curve saturates at a finite distance
/// from the symmetry point.
const B_MIN: f64 = -5.0;
const B_MAX: f64 = 15.0;
/// Local intensity when the parameter is absent: the exponential family.
const B_DEFAULT: f64 = 0.0;

/// Lowest symmetry point, in normalised units.
const SYMMETRY_MIN: f64 = 0.0;
/// Highest symmetry point, in normalised units.
const SYMMETRY_MAX: f64 = 1.0;
/// Symmetry point when the parameter is absent: the black end, which is the
/// classic shadow-lifting stretch.
const SYMMETRY_DEFAULT: f64 = 0.0;

/// `|b|` below this is evaluated as the `b → 0` exponential limit. The two forms
/// agree to well under one `f32` step there, and the power form loses the whole
/// `b·D·t` term to rounding once it underflows against `1`.
const B_EXPONENTIAL_EPSILON: f64 = 1e-8;

/// Sigmas below the measured background [`auto_params`] places the black point:
/// PixInsight's ScreenTransferFunction default shadows clipping.
const AUTO_SHADOW_CLIP: f64 = 2.8;
/// Display level [`auto_params`] lifts the background to. PixInsight's screen
/// transfer uses 0.25, which suits inspecting a linear image; a finished deep-sky
/// image keeps its sky darker, around 0.1 to 0.15.
const AUTO_TARGET_BACKGROUND: f64 = 0.12;
/// The `b` [`auto_params`] drafts: at `b = 1` and `SP = 0` the curve is
/// PixInsight's midtones transfer function, whose highlights stay below white
/// instead of saturating the way the exponential family's do.
const AUTO_B: f64 = 1.0;
/// Samples [`auto_params`] measures the median and noise from. The stride
/// follows from the sample count, so it never depends on how the work is
/// scheduled.
const AUTO_SAMPLE_BUDGET: usize = 262_144;
/// Bisection steps [`solve_intensity`] spends solving for `D`. A fixed count,
/// never an elapsed-time bound.
const AUTO_BISECTION_STEPS: u32 = 64;

/// Channel mean, in black-to-white units, at which `luminance` mode starts
/// fading a pixel's color to white; it is white at the white point.
const HIGHLIGHT_FADE_START: f64 = 0.85;

const SUMMARY: &str = "Applies a generalised hyperbolic stretch, leaving the linear stage.";

const BLACK_POINT: ParamSpec =
    ParamSpec::number("blackPoint", "Black point (ADU)", -POINT_BOUND, POINT_BOUND)
        .required(ParamValue::Number(0.0))
        .joint()
        .about("ADU mapped to 0. Must sit below whitePoint.");
const WHITE_POINT: ParamSpec =
    ParamSpec::number("whitePoint", "White point (ADU)", -POINT_BOUND, POINT_BOUND)
        .required(ParamValue::Number(1.0))
        .joint()
        .about("ADU mapped to 1. Must sit above blackPoint.");
const D: ParamSpec = ParamSpec::number("d", "Stretch intensity", D_MIN, D_MAX)
    .or(ParamValue::Number(D_DEFAULT))
    .about("Stretch intensity; 0 is the identity ramp.");
const B: ParamSpec = ParamSpec::number("b", "Local intensity", B_MIN, B_MAX)
    .or(ParamValue::Number(B_DEFAULT))
    .about("Local intensity: the generalised-hyperbolic family selector.");
const SYMMETRY_POINT: ParamSpec = ParamSpec::number(
    "symmetryPoint",
    "Symmetry point (normalised)",
    SYMMETRY_MIN,
    SYMMETRY_MAX,
)
.or(ParamValue::Number(SYMMETRY_DEFAULT))
.about("Normalised position the curve is symmetric about.");
const COLOR_MODE: ParamSpec = ParamSpec::choice(
    "colorMode",
    "Color handling",
    &[
        Choice::new("linked", "Linked channels"),
        Choice::new(COLOR_MODE_LUMINANCE, "Luminance (keeps color)"),
    ],
)
.or(ParamValue::Text("linked"))
.about("linked applies the curve to each channel, which washes bright color toward white; luminance stretches each pixel's channel mean and keeps its channel ratios, so hue and saturation survive the stretch.");
const PARAMS: &[ParamSpec] = &[BLACK_POINT, WHITE_POINT, D, B, SYMMETRY_POINT, COLOR_MODE];

/// The `colorMode` that stretches a color pixel through its channel mean.
const COLOR_MODE_LUMINANCE: &str = "luminance";

/// Applies a generalised hyperbolic stretch, leaving the linear stage.
pub struct StretchV1;

/// One step's validated parameters.
struct Settings {
    /// ADU mapped to `0`.
    black_point: f64,
    /// ADU mapped to `1`.
    white_point: f64,
    /// Stretch intensity.
    d: f64,
    /// Local intensity: the GHS family selector.
    b: f64,
    /// Normalised position the curve is symmetric about.
    symmetry_point: f64,
    /// Whether a color pixel is stretched through its channel mean.
    luminance_mode: bool,
}

impl DarkroomOp for StretchV1 {
    fn id(&self) -> &'static str {
        OP_ID
    }

    fn version(&self) -> u32 {
        OP_VERSION
    }

    fn stage(&self) -> OpStage {
        OpStage::Stretched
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
        let settings = self.read_settings(params)?;
        ctx.check_cancel()?;

        let curve = Curve::new(settings.d, settings.b, settings.symmetry_point);
        let black = settings.black_point;
        let inverse_range = 1.0 / (settings.white_point - settings.black_point);

        let channels = image.channels() as usize;
        let row_len = image.width() as usize * channels;
        let source = image.data();
        let mut out = vec![0.0_f32; image.len()];
        let by_luminance = settings.luminance_mode && channels == 3;
        out.par_chunks_exact_mut(row_len)
            .enumerate()
            .for_each(|(y, row)| {
                if ctx.cancel_requested() {
                    return;
                }
                let source_row = &source[y * row_len..y * row_len + row_len];
                if by_luminance {
                    for (pixel, sample) in row
                        .as_chunks_mut::<3>()
                        .0
                        .iter_mut()
                        .zip(source_row.as_chunks::<3>().0)
                    {
                        let x = [0, 1, 2]
                            .map(|c| ((sample[c] as f64 - black) * inverse_range).max(0.0));
                        let mean = (x[0] + x[1] + x[2]) / 3.0;
                        if mean <= 0.0 {
                            pixel.fill(0.0);
                            continue;
                        }
                        let factor = curve.eval(mean.min(1.0)) / mean;
                        let peak = x[0].max(x[1]).max(x[2]) * factor;
                        let factor = if peak > 1.0 { factor / peak } else { factor };
                        // Above the white point the masters are clipped, so the
                        // channel ratio there is no color: fade it to white.
                        let white = ((mean - HIGHLIGHT_FADE_START) / (1.0 - HIGHLIGHT_FADE_START))
                            .clamp(0.0, 1.0);
                        for c in 0..3 {
                            let colored = (x[c] * factor).clamp(0.0, 1.0);
                            pixel[c] = (colored + white * (1.0 - colored)) as f32;
                        }
                    }
                } else {
                    for (slot, sample) in row.iter_mut().zip(source_row.iter()) {
                        let x = ((*sample as f64 - black) * inverse_range).clamp(0.0, 1.0);
                        *slot = curve.eval(x) as f32;
                    }
                }
            });
        ctx.check_cancel()?;

        image.with_data(out)
    }
}

impl StretchV1 {
    /// Read and range-check one step's payload. `validate_params` and `apply`
    /// share this, so the two can never disagree about a default.
    fn read_settings(&self, params: &Value) -> Result<Settings, OpError> {
        let p = Params::new(self, params)?;
        p.allow_only(PARAMS)?;
        let black_point = p.number(&BLACK_POINT)?;
        let white_point = p.number(&WHITE_POINT)?;
        if white_point <= black_point {
            return Err(OpError::ParamRange {
                op_id: self.id(),
                op_version: self.version(),
                key: "whitePoint".to_string(),
                value: white_point.to_string(),
                range: format!("({black_point}, {POINT_BOUND}]"),
            });
        }
        Ok(Settings {
            black_point,
            white_point,
            d: p.number(&D)?,
            b: p.number(&B)?,
            symmetry_point: p.number(&SYMMETRY_POINT)?,
            luminance_mode: p.choice(&COLOR_MODE)? == COLOR_MODE_LUMINANCE,
        })
    }
}

/// The GHS transfer, with its normalisation solved once per render.
struct Curve {
    /// Stretch intensity.
    d: f64,
    /// Local intensity.
    b: f64,
    /// Symmetry point in normalised units.
    symmetry: f64,
    /// `S(0)`, the raw curve's value at the black end.
    offset: f64,
    /// `1 / (S(1) − S(0))`.
    inverse_span: f64,
    /// Whether the parameters reduce the transfer to `Y(x) = x`.
    identity: bool,
}

impl Curve {
    /// Solve the normalisation for one parameter set.
    ///
    /// `D = 0` is the identity transfer by definition. A parameter set whose
    /// `b·D` product underflows against `1` has the same limit — its arm is
    /// linear to every bit the double can hold — and is evaluated as the
    /// identity rather than divided by a zero span.
    fn new(d: f64, b: f64, symmetry: f64) -> Self {
        let mut curve = Self {
            d,
            b,
            symmetry,
            offset: 0.0,
            inverse_span: 1.0,
            identity: d <= 0.0,
        };
        if curve.identity {
            return curve;
        }
        let low = curve.raw(0.0);
        let high = curve.raw(1.0);
        let span = high - low;
        if !span.is_finite() || span <= 0.0 {
            curve.identity = true;
            return curve;
        }
        curve.offset = low;
        curve.inverse_span = 1.0 / span;
        curve
    }

    /// `S(x)`: the arm reflected about the symmetry point.
    fn raw(&self, x: f64) -> f64 {
        if x >= self.symmetry {
            arm(x - self.symmetry, self.d, self.b)
        } else {
            -arm(self.symmetry - x, self.d, self.b)
        }
    }

    /// `Y(x)`, the normalised transfer on `[0, 1]`.
    fn eval(&self, x: f64) -> f64 {
        if self.identity {
            return x;
        }
        (self.raw(x) - self.offset) * self.inverse_span
    }
}

/// The one-sided GHS arm for a distance `t ≥ 0` from the symmetry point.
fn arm(t: f64, d: f64, b: f64) -> f64 {
    if d <= 0.0 {
        return t;
    }
    if b.abs() < B_EXPONENTIAL_EPSILON {
        return (1.0 - (-d * t).exp()) / d;
    }
    let base = 1.0 + b * d * t;
    if base <= 0.0 {
        // Only reachable for b < 0, where the arm saturates at t = 1/(|b|·D)
        // and stays there.
        return 1.0 / d;
    }
    (1.0 - base.powf(-1.0 / b)) / d
}

/// Initial GHS parameters computed from an image's own histogram.
///
/// Held in the units `stretch@1` reads, so [`StretchAutoParams::to_params`] is
/// the payload of an autopilot-authored step.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct StretchAutoParams {
    /// ADU mapped to `0`.
    pub black_point: f64,
    /// ADU mapped to `1`.
    pub white_point: f64,
    /// Stretch intensity.
    pub d: f64,
    /// Local intensity.
    pub b: f64,
    /// Normalised position the curve is symmetric about.
    pub symmetry_point: f64,
}

impl StretchAutoParams {
    /// The step parameter object these values describe.
    pub fn to_params(&self) -> Value {
        json!({
            "blackPoint": self.black_point,
            "whitePoint": self.white_point,
            "d": self.d,
            "b": self.b,
            "symmetryPoint": self.symmetry_point,
        })
    }
}

/// Compute a first-draft parameter set from `image`'s histogram, the way
/// PixInsight's automatic screen transfer function does.
///
/// The formula, in order:
///
/// 1. The measured plane is the image itself for one channel and each pixel's
///    channel mean for three, the quantity a `luminance` color stretch maps.
/// 2. Sample the plane on a fixed stride (at most [`AUTO_SAMPLE_BUDGET`]
///    samples), drop non-finite samples; `median` is the sample median and
///    `sigma` the sample MAD scaled by the Gaussian consistency constant.
/// 3. `blackPoint = max(min sample, median − `[`AUTO_SHADOW_CLIP`]`·sigma)`.
/// 4. `whitePoint` is the plane's brightest finite value, read over every
///    pixel: the top of the data, as PixInsight maps the top of the range, so
///    no star core is clipped by the stretch itself.
/// 5. `b = `[`AUTO_B`] and `symmetryPoint = 0`: the midtones transfer function.
/// 6. `D` lifts the normalised background `(median − blackPoint)/(whitePoint −
///    blackPoint)` to [`AUTO_TARGET_BACKGROUND`]. A background already at or
///    above the target needs no lift and yields `D = 0`.
///
/// The noise, the median and the brightest value all depend on resolution: a
/// coarse preview level has averaged the noise down and the star cores with it.
/// Measure over the resolution the stretch will be rendered at.
///
/// Reports [`OpError::Failed`] rather than inventing a parameter when the image
/// carries no finite samples, no measurable background spread, or no dynamic
/// range above its black point.
pub fn auto_params(image: &OpImage) -> Result<StretchAutoParams, OpError> {
    let data = image.data();
    let channels = image.channels() as usize;
    let plane: Vec<f32> = if channels == 3 {
        data.par_chunks_exact(3)
            .map(|p| ((p[0] as f64 + p[1] as f64 + p[2] as f64) / 3.0) as f32)
            .collect()
    } else {
        data.to_vec()
    };
    let stride = (plane.len() / AUTO_SAMPLE_BUDGET).max(1);
    let mut samples: Vec<f64> = plane
        .iter()
        .step_by(stride)
        .map(|&value| value as f64)
        .filter(|value| value.is_finite())
        .collect();
    if samples.is_empty() {
        return Err(auto_failure(
            "the image carries no finite sample to measure",
        ));
    }
    samples.sort_unstable_by(f64::total_cmp);

    let median = percentile_nearest_rank(&samples, 0.5);
    let sigma = mad_sigma(&samples, median);
    if sigma <= 0.0 {
        return Err(auto_failure(
            "the background has no measurable spread to place a black point",
        ));
    }

    let black_point = (median - AUTO_SHADOW_CLIP * sigma).max(samples[0]);
    let white_point = plane
        .par_iter()
        .map(|v| *v as f64)
        .filter(|v| v.is_finite())
        .reduce(|| f64::NEG_INFINITY, f64::max);
    if white_point <= black_point {
        return Err(auto_failure(
            "the image has no dynamic range above its black point",
        ));
    }

    let background = (median - black_point) / (white_point - black_point);
    if background <= 0.0 || background >= 1.0 {
        return Err(auto_failure(
            "the measured background falls outside the black-to-white range",
        ));
    }

    Ok(StretchAutoParams {
        black_point,
        white_point,
        d: solve_intensity(background, AUTO_TARGET_BACKGROUND, AUTO_B),
        b: AUTO_B,
        symmetry_point: SYMMETRY_DEFAULT,
    })
}

/// The `D` that lifts a normalised `background` to `target` under `b`,
/// `SP = 0`.
///
/// `Y(x)` is monotone increasing in `D` for a fixed `x ∈ (0, 1)`, so bisection
/// converges; it runs over `log D`, because the answer spans seven decades, for a
/// fixed step count, never a wall-clock bound. A background already at or above
/// the target needs no lift.
fn solve_intensity(background: f64, target: f64, b: f64) -> f64 {
    if background >= target {
        return 0.0;
    }
    if Curve::new(D_MAX, b, SYMMETRY_DEFAULT).eval(background) < target {
        return D_MAX;
    }
    let mut low = (1e-6_f64).ln();
    let mut high = D_MAX.ln();
    for _ in 0..AUTO_BISECTION_STEPS {
        let mid = 0.5 * (low + high);
        if Curve::new(mid.exp(), b, SYMMETRY_DEFAULT).eval(background) < target {
            low = mid;
        } else {
            high = mid;
        }
    }
    (0.5 * (low + high)).exp()
}

/// An [`auto_params`] failure attributed to this operation.
fn auto_failure(reason: &str) -> OpError {
    OpError::Failed {
        op_id: OP_ID,
        op_version: OP_VERSION,
        reason: reason.to_string(),
    }
}

#[cfg(test)]
#[path = "stretch_tests.rs"]
mod stretch_tests;
