//! A target's per-filter masters combined into one color image, as a recipe
//! step.
//!
//! The base master is the reference the other masters were registered onto
//! (the luminance master for LRGB); the rest are named in the parameters by path
//! and read through the render's [`MasterSource`](crate::recipe::MasterSource).
//! Their geometry is stored, not re-solved: each input carries the master →
//! reference transform the draft measured, and `crop` is the rectangle every
//! master covers. Nothing about the masters changes on disk, so the step can be
//! edited, disabled or re-run like any other.
//!
//! # What it computes
//!
//! 1. Every input is resampled onto the reference grid inside `crop` with
//!    clamped Lanczos-3 (see [`crate::recipe::composite::align`]).
//! 2. Several masters of one filter (several sessions) are scaled onto the
//!    first of them and averaged by inverse noise variance.
//! 3. With `flatten`, every plane is flattened before any channel meets
//!    another (see [`crate::recipe::composite::flatten`]): its throughput across
//!    the field, read from the stars against the luminance plane, is divided
//!    out; its sky surface is subtracted; and after the palette has made red,
//!    green and blue, their sky's color is flattened on a box lattice. This is
//!    the per-channel background extraction a PixInsight user runs on each
//!    linear master before ChannelCombination.
//! 4. The palette maps the filters onto red, green and blue, in linear space and
//!    without any normalization of its own — the channel balance is
//!    `color_calibrate`'s job, after each channel has been flattened, as
//!    PixInsight's ChannelCombination leaves it.
//!    * `rgb` / `lrgb`: R, G and B as recorded.
//!    * `haRgb` / `haLrgb`: Ha, scaled onto red so stars match, blended into red
//!      by `haRedWeight` (and into the luminance by `haLuminanceWeight`).
//!    * `sho`: SII → red, Ha → green, OIII → blue; `hoo`: Ha → red, OIII → green
//!      and blue. OIII and SII are scaled onto Ha so stars come out neutral.
//!    * `custom`: the same matched Ha, OIII and SII planes, each channel the
//!      weighted sum `mix` states: `R = a·Ha + b·OIII + c·SII`, as a PixelMath
//!      expression over LinearFit-matched masters computes it. The weights are
//!      applied as given and a row is not rescaled to sum to one. The one
//!      thing added is a constant per channel, `P · (1 − a − b − c)` with `P`
//!      the sky level the matched planes share: a linear master sits on a sky
//!      pedestal far larger than its nebula, so a row summing to 1.5 would
//!      otherwise lift that channel's whole background by half the pedestal
//!      and every later step, measured for a neutral sky, would render a flat
//!      color cast. With the constant a weight scales a master's signal above
//!      the sky and the sky stays where the palettes leave it; for a row
//!      summing to one it is zero and the result is the PixelMath sum exactly.
//!      `sho` and `hoo` are this with fixed weights of one.
//!    * `osc`: one-shot-color masters averaged.
//! 5. For `lrgb` and `haLrgb` the luminance master, fitted onto the RGB's own
//!    luminance, sets each pixel's lightness and the RGB its chromaticity
//!    ([`crate::recipe::composite::mix::apply_luminance`]).
//!
//! # Deviation from PixInsight, and why
//!
//! PixInsight applies the luminance after both images are stretched
//! (LRGBCombination replaces CIE L* of the stretched RGB). A recipe carries one
//! image through its steps, so here the luminance is applied in linear space and
//! the color image is then stretched with `stretch@1`'s color-preserving
//! `luminance` mode. Lightness from L and chromaticity from RGB is the same
//! split; the luminance also receives the background extraction and the noise
//! reduction the rest of the recipe applies, which is what a PixInsight user
//! does to L by hand.
//!
//! # Pinned measurements
//!
//! The throughput and sky surfaces are measured when `flatten` carries none,
//! and a draft pins them the way it pins the fits; the chroma lattice is
//! measured at every render, at the scale the render sees.
//!
//! The flux fits are value-domain measurements. A step without `fits` measures
//! them from the image it is handed and reports them; a draft measures at full
//! resolution and pins the answer, so every preview level renders the same
//! balance.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};

use crate::recipe::composite::align::{warp_window, Affine2, Rect};
use crate::recipe::composite::filters::{ChannelMix, FilterRole, Palette, NARROWBAND_ROLES};
use crate::recipe::composite::flatten::{
    apply_background, apply_throughput, flatten_chroma, measure_background, measure_throughput,
    FieldStars, Surface, CHROMA_BOX_DEFAULT,
};
use crate::recipe::composite::mix::{
    apply_luminance, background_and_noise, blend, psf_match_sigmas, robust_fit, weighted_mean,
    LinearFit,
};
use crate::recipe::{
    Choice, DarkroomOp, ImagePyramid, OpApplied, OpContext, OpError, OpImage, OpStage, ParamSpec,
    ParamValue,
};

const OP_ID: &str = "channel_combine";
const OP_VERSION: u32 = 1;

/// Default blur of the chromaticity in [`apply_luminance`], in full-resolution
/// pixels.
const CHROMA_SMOOTHING_DEFAULT: f64 = 1.0;
/// Largest chromaticity blur accepted.
const CHROMA_SMOOTHING_MAX: f64 = 8.0;
/// Default share of Ha in the red channel.
const HA_RED_WEIGHT_DEFAULT: f64 = 0.5;
/// Default share of Ha in the luminance.
const HA_LUMINANCE_WEIGHT_DEFAULT: f64 = 0.3;

const SUMMARY: &str = "Combines a target's per-filter masters, registered onto the base master, into one color image: RGB, LRGB (luminance over RGB color), HaRGB, SHO, HOO, a custom mix of the narrowband masters, or one-shot color.";

const PARAMS: &[ParamSpec] = &[
    ParamSpec::choice(
        "palette",
        "Combination",
        &[
            Choice::palette(Palette::Lrgb),
            Choice::palette(Palette::Rgb),
            Choice::palette(Palette::HaRgb),
            Choice::palette(Palette::HaLrgb),
            Choice::palette(Palette::Sho),
            Choice::palette(Palette::Hoo),
            Choice::palette(Palette::Osc),
            Choice::palette(Palette::Custom),
        ],
    )
    .required(ParamValue::Text("rgb"))
    .joint()
    .about("Which filters go to which color channel."),
    ParamSpec::channel_mix(
        "mix",
        "Channel mix",
        ChannelMix::WEIGHT_RANGE.0,
        ChannelMix::WEIGHT_RANGE.1,
    )
    .example(ParamValue::Json(
        r#"{"red": {"sii": 1.0}, "green": {"hAlpha": 1.0}, "blue": {"oiii": 1.0}}"#,
    ))
    .joint()
    .about("How much of each narrowband master goes into red, green and blue. The masters are matched on their stars first; a weight then scales that master's signal above the sky."),
    ParamSpec::object("inputs", "Masters and registration")
        .required(ParamValue::Json(
            r#"[{"role": "red", "path": "r.fits", "width": 16, "height": 16, "reference": true}, {"role": "green", "path": "g.fits", "width": 16, "height": 16, "transform": [1, 0, 0, 0, 1, 0]}, {"role": "blue", "path": "b.fits", "width": 16, "height": 16, "transform": [1, 0, 0, 0, 1, 0]}]"#,
        ))
        .joint()
        .about("Each master's filter role, path, size and its measured registration onto the base master."),
    ParamSpec::object("crop", "Common area (master pixels)")
        .required(ParamValue::Json(
            r#"{"x": 0, "y": 0, "width": 16, "height": 16}"#,
        ))
        .joint()
        .about("The rectangle every master covers, in base-master pixels."),
    ParamSpec::object("fits", "Flux matching")
        .example(ParamValue::Json(r#"{}"#))
        .joint()
        .about("Measured scale and offset matching one master onto another. Absent measures them from the image."),
    ParamSpec::number(
        "chromaSmoothing",
        "Color smoothing (master pixels)",
        0.0,
        CHROMA_SMOOTHING_MAX,
    )
    .or(ParamValue::Number(CHROMA_SMOOTHING_DEFAULT))
    .about("Blur applied to the color, not the luminance, when a luminance master is laid over RGB."),
    ParamSpec::object("starSigma", "Star profile per channel (master pixels)")
        .example(ParamValue::Json(
            r#"{"red": 1.2, "green": 1.1, "blue": 1.1}"#,
        ))
        .joint()
        .about("Measured Gaussian sigma of each color master's stars. With a luminance master, the color of the sharper channels is blurred to the widest profile so star cores and wings take one color."),
    ParamSpec::number("haRedWeight", "Ha share of red", 0.0, 1.0)
        .or(ParamValue::Number(HA_RED_WEIGHT_DEFAULT))
        .about("How much of the red channel the matched Ha master replaces in HaRGB."),
    ParamSpec::number("haLuminanceWeight", "Ha share of luminance", 0.0, 1.0)
        .or(ParamValue::Number(HA_LUMINANCE_WEIGHT_DEFAULT))
        .about("How much of the luminance the matched Ha master replaces in HaLRGB."),
    ParamSpec::object("flatten", "Per-master flattening")
        .example(ParamValue::Json(r#"{"chromaBox": 64}"#))
        .joint()
        .about("Flattens each master before the channels are combined: its throughput across the field, measured from the stars, and its sky gradient, each a measured polynomial surface, then the sky's color on a lattice of chromaBox-pixel boxes. Absent leaves the masters as registered; surfaces not given are measured."),
];

/// Combines registered per-filter masters into a color image.
pub struct ChannelCombineV1;

/// One master a combination reads, as the step stores it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct ChannelInput {
    /// The filter role's wire name (`red`, `hAlpha`, `luminance`).
    pub role: String,
    /// The master's own filter name, as its header carries it.
    #[serde(default)]
    pub filter: Option<String>,
    pub path: String,
    pub width: u32,
    pub height: u32,
    /// Whether this is the base master every other master was registered onto.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub reference: bool,
    /// The six coefficients of the master-to-reference map; absent for the
    /// reference.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transform: Option<Vec<f64>>,
}

/// The rectangle every master covers, in reference pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CombineCrop {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

/// A pinned flux match of one master onto another.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct FitParams {
    pub scale: f64,
    pub offset: f64,
}

/// A `channel_combine@1` step's parameters, as recipes store them.
///
/// The key names are part of every saved composite recipe and never change.
/// The draft builds this, the operation reads it, and the render loads the
/// masters it names through [`ChannelCombineParams::sources`].
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct ChannelCombineParams {
    /// The palette's wire token.
    pub palette: String,
    pub inputs: Vec<ChannelInput>,
    pub crop: CombineCrop,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fits: Option<BTreeMap<String, FitParams>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chroma_smoothing: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub star_sigma: Option<BTreeMap<String, f64>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ha_red_weight: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ha_luminance_weight: Option<f64>,
    /// Narrowband weights per output channel, as written: rows `red`, `green`
    /// and `blue`, each mapping a narrowband role to its weight.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mix: Option<Value>,
    /// What flattening is pinned; `{}` measures every surface.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flatten: Option<Value>,
}

impl ChannelCombineParams {
    /// Read a step's parameters. Fails when they do not describe a combination.
    pub fn from_params(params: &Value) -> Result<Self, serde_json::Error> {
        Self::deserialize(params)
    }

    /// The parameters as the step stores them.
    pub fn to_params(&self) -> Value {
        serde_json::to_value(self).expect("combination parameters always encode")
    }

    /// The masters the step reads beyond its base, the reference.
    pub fn sources(&self) -> impl Iterator<Item = &ChannelInput> {
        self.inputs.iter().filter(|input| !input.reference)
    }
}

/// One input, validated.
struct Input {
    role: FilterRole,
    filter: Option<String>,
    path: String,
    width: u32,
    height: u32,
    reference: bool,
    transform: Affine2,
}

/// One step's validated parameters.
struct Settings {
    palette: Palette,
    inputs: Vec<Input>,
    reference: usize,
    crop: Rect,
    fits: Option<std::collections::BTreeMap<String, LinearFit>>,
    chroma_smoothing: f64,
    star_sigma: std::collections::BTreeMap<String, f64>,
    ha_red_weight: f64,
    ha_luminance_weight: f64,
    /// The weights a narrowband palette combines by: the palette's own for
    /// `sho` and `hoo`, the stored `mix` for `custom`, `None` otherwise.
    mix: Option<ChannelMix>,
    flatten: Option<FlattenSpec>,
}

/// Read the `mix` parameter: rows named red, green and blue, each mapping a
/// narrowband role to its weight.
fn read_mix(raw: &BTreeMap<String, BTreeMap<String, f64>>) -> Result<ChannelMix, OpError> {
    if let Some(unknown) = raw
        .keys()
        .find(|k| !ChannelMix::CHANNELS.contains(&k.as_str()))
    {
        return Err(invalid(format!(
            "mix has no channel named '{unknown}'; its rows are red, green and blue"
        )));
    }
    let (lo, hi) = ChannelMix::WEIGHT_RANGE;
    let mut rows: [Vec<(FilterRole, f64)>; 3] = Default::default();
    for (row, channel) in rows.iter_mut().zip(ChannelMix::CHANNELS) {
        for (name, weight) in raw.get(channel).into_iter().flatten() {
            let role = FilterRole::from_wire(name)
                .filter(|role| NARROWBAND_ROLES.contains(role))
                .ok_or_else(|| {
                    invalid(format!(
                        "mix.{channel} names '{name}'; a mix reads hAlpha, oiii and sii"
                    ))
                })?;
            row.push((
                role,
                range(&format!("mix.{channel}.{name}"), *weight, lo, hi)?,
            ));
        }
    }
    Ok(ChannelMix(rows))
}

/// The `flatten` parameter: what is pinned, and the chroma lattice's box.
struct FlattenSpec {
    /// Chroma lattice box side, in full-resolution pixels; `0` turns it off.
    chroma_box: f64,
    /// Pinned throughput surfaces by plane key; `None` measures them.
    throughput: Option<BTreeMap<String, Surface>>,
    /// Pinned sky surfaces by plane key; `None` measures them.
    background: Option<BTreeMap<String, Surface>>,
}

/// Largest chroma lattice box accepted, in full-resolution pixels.
const CHROMA_BOX_MAX: f64 = 1024.0;

fn read_flatten(value: &Value) -> Result<FlattenSpec, OpError> {
    let object = value
        .as_object()
        .ok_or_else(|| invalid("flatten must be an object"))?;
    if let Some(key) = object
        .keys()
        .find(|k| !["chromaBox", "throughput", "background"].contains(&k.as_str()))
    {
        return Err(invalid(format!("flatten has no setting named '{key}'")));
    }
    let surfaces = |name: &str| -> Result<Option<BTreeMap<String, Surface>>, OpError> {
        let Some(map) = object.get(name) else {
            return Ok(None);
        };
        let map = map
            .as_object()
            .ok_or_else(|| invalid(format!("flatten.{name} must map plane names to surfaces")))?;
        let mut out = BTreeMap::new();
        for (key, surface) in map {
            if plane_role(key).is_none() {
                return Err(invalid(format!(
                    "flatten.{name} names an unknown plane '{key}'"
                )));
            }
            let surface = Surface::from_json(surface)
                .map_err(|e| invalid(format!("flatten.{name}.{key}: {e}")))?;
            out.insert(key.clone(), surface);
        }
        Ok(Some(out))
    };
    let chroma_box = match object.get("chromaBox") {
        None => CHROMA_BOX_DEFAULT,
        Some(v) => range(
            "flatten.chromaBox",
            v.as_f64().unwrap_or(f64::NAN),
            0.0,
            CHROMA_BOX_MAX,
        )?,
    };
    Ok(FlattenSpec {
        chroma_box,
        throughput: surfaces("throughput")?,
        background: surfaces("background")?,
    })
}

/// The role a flatten plane key belongs to: a role's wire name, or a
/// multi-channel role's name followed by its channel index.
fn plane_role(key: &str) -> Option<FilterRole> {
    FilterRole::from_wire(key).or_else(|| {
        let digits = key.trim_start_matches(|c: char| !c.is_ascii_digit());
        let name = &key[..key.len() - digits.len()];
        (!digits.is_empty() && digits.parse::<u32>().is_ok())
            .then(|| FilterRole::from_wire(name))
            .flatten()
    })
}

/// The flatten key of channel `channel` of a role with `channels` planes.
fn plane_key(role: &FilterRole, channel: usize, channels: usize) -> String {
    if channels == 1 {
        role.as_wire().to_string()
    } else {
        format!("{}{channel}", role.as_wire())
    }
}

fn invalid(reason: impl Into<String>) -> OpError {
    OpError::Failed {
        op_id: OP_ID,
        op_version: OP_VERSION,
        reason: reason.into(),
    }
}

fn range(key: &str, value: f64, lo: f64, hi: f64) -> Result<f64, OpError> {
    if value.is_finite() && (lo..=hi).contains(&value) {
        Ok(value)
    } else {
        Err(OpError::ParamRange {
            op_id: OP_ID,
            op_version: OP_VERSION,
            key: key.to_string(),
            value: value.to_string(),
            range: format!("[{lo}, {hi}]"),
        })
    }
}

/// The roles each palette reads.
fn palette_roles(palette: Palette, inputs: &[Input]) -> Vec<FilterRole> {
    let rgb_from_color = inputs.iter().any(|i| i.role == FilterRole::Color)
        && !inputs.iter().any(|i| i.role == FilterRole::Red);
    let mut rgb = if rgb_from_color {
        vec![FilterRole::Color]
    } else {
        vec![FilterRole::Red, FilterRole::Green, FilterRole::Blue]
    };
    match palette {
        Palette::Rgb => rgb,
        Palette::Lrgb => {
            rgb.push(FilterRole::Luminance);
            rgb
        }
        Palette::HaRgb => {
            rgb.push(FilterRole::HAlpha);
            rgb
        }
        Palette::HaLrgb => {
            rgb.push(FilterRole::HAlpha);
            rgb.push(FilterRole::Luminance);
            rgb
        }
        Palette::Sho => vec![FilterRole::Sii, FilterRole::HAlpha, FilterRole::Oiii],
        Palette::Hoo => vec![FilterRole::HAlpha, FilterRole::Oiii],
        Palette::Osc => vec![FilterRole::Color],
        Palette::Custom => NARROWBAND_ROLES
            .iter()
            .filter(|role| inputs.iter().any(|i| &i.role == *role))
            .cloned()
            .collect(),
    }
}

/// The mix `palette` combines by, checked against the masters listed.
fn settle_mix(
    palette: Palette,
    stored: Option<ChannelMix>,
    inputs: &[Input],
) -> Result<Option<ChannelMix>, OpError> {
    if palette != Palette::Custom {
        return Ok(palette.mix());
    }
    let mix = stored.ok_or_else(|| {
        invalid("a custom mix needs 'mix': the weight of each master in red, green and blue")
    })?;
    if palette_roles(palette, inputs).len() < 2 {
        return Err(invalid(
            "a custom mix needs at least two of Ha, OIII and SII and fewer are listed",
        ));
    }
    for (row, channel) in mix.0.iter().zip(ChannelMix::CHANNELS) {
        if let Some((role, _)) = row
            .iter()
            .find(|(role, _)| !inputs.iter().any(|i| &i.role == role))
        {
            return Err(invalid(format!(
                "mix.{channel} gives a weight to {} and no {} master is listed",
                role.short_name(),
                role.short_name()
            )));
        }
        if !row.iter().any(|(_, weight)| *weight > 0.0) {
            return Err(invalid(format!(
                "the {channel} channel has no master with a weight above 0, so it would be empty"
            )));
        }
    }
    Ok(Some(mix))
}

fn read_settings(params: &Value) -> Result<Settings, OpError> {
    if !params.is_object() {
        return Err(OpError::ParamsNotObject {
            op_id: OP_ID,
            op_version: OP_VERSION,
            found: match params {
                Value::Null => "null",
                Value::Array(_) => "an array",
                _ => "a scalar",
            },
        });
    }
    let not_a_combination = |e: serde_json::Error| {
        invalid(format!(
            "the parameters do not describe a channel combination: {e}"
        ))
    };
    let raw = ChannelCombineParams::from_params(params).map_err(not_a_combination)?;
    let raw_mix: Option<BTreeMap<String, BTreeMap<String, f64>>> = raw
        .mix
        .as_ref()
        .map(BTreeMap::deserialize)
        .transpose()
        .map_err(not_a_combination)?;
    let palette = Palette::from_wire(&raw.palette).ok_or_else(|| OpError::ParamRange {
        op_id: OP_ID,
        op_version: OP_VERSION,
        key: "palette".to_string(),
        value: raw.palette.clone(),
        range: Palette::WIRE.join(", "),
    })?;
    let mut inputs = Vec::with_capacity(raw.inputs.len());
    for (index, spec) in raw.inputs.iter().enumerate() {
        let role = FilterRole::from_wire(&spec.role).ok_or_else(|| {
            invalid(format!(
                "input {} names an unknown role '{}'",
                index + 1,
                spec.role
            ))
        })?;
        if spec.width == 0 || spec.height == 0 {
            return Err(invalid(format!("input {} has no size", index + 1)));
        }
        if spec.path.trim().is_empty() {
            return Err(invalid(format!("input {} names no master", index + 1)));
        }
        let transform = match (&spec.transform, spec.reference) {
            (None, true) => Affine2::IDENTITY,
            (Some(values), _) => Affine2::from_slice(values).ok_or_else(|| {
                invalid(format!(
                    "input {} carries a transform that is not six finite numbers of a non-singular map",
                    index + 1
                ))
            })?,
            (None, false) => {
                return Err(invalid(format!(
                    "input {} is not the reference and carries no registration transform",
                    index + 1
                )))
            }
        };
        if spec.reference && !transform.is_identity() {
            return Err(invalid(
                "the reference input must carry the identity transform",
            ));
        }
        inputs.push(Input {
            role,
            filter: spec.filter.clone(),
            path: spec.path.clone(),
            width: spec.width,
            height: spec.height,
            reference: spec.reference,
            transform,
        });
    }
    let references: Vec<usize> = inputs
        .iter()
        .enumerate()
        .filter(|(_, i)| i.reference)
        .map(|(n, _)| n)
        .collect();
    let [reference] = references[..] else {
        return Err(invalid(format!(
            "exactly one input must be the reference; {} are",
            references.len()
        )));
    };
    for role in palette_roles(palette, &inputs) {
        if !inputs.iter().any(|i| i.role == role) {
            return Err(invalid(format!(
                "{} needs a {} master and none is listed",
                palette.display_name(),
                role.short_name()
            )));
        }
    }
    let needed = palette_roles(palette, &inputs);
    if let Some(extra) = inputs.iter().find(|i| !needed.contains(&i.role)) {
        return Err(invalid(format!(
            "{} has no place for a {} master",
            palette.display_name(),
            extra.role.short_name()
        )));
    }
    let reference_input = &inputs[reference];
    let crop = Rect {
        x: raw.crop.x,
        y: raw.crop.y,
        width: raw.crop.width,
        height: raw.crop.height,
    };
    if crop.width == 0
        || crop.height == 0
        || crop.x.saturating_add(crop.width) > reference_input.width
        || crop.y.saturating_add(crop.height) > reference_input.height
    {
        return Err(invalid(format!(
            "the crop {}x{} at ({}, {}) does not lie inside the {}x{} reference",
            crop.width, crop.height, crop.x, crop.y, reference_input.width, reference_input.height
        )));
    }
    let fits = match raw.fits {
        None => None,
        Some(map) => {
            let mut out = std::collections::BTreeMap::new();
            for (key, fit) in map {
                if !fit.scale.is_finite() || fit.scale <= 0.0 || !fit.offset.is_finite() {
                    return Err(invalid(format!(
                        "the fit '{key}' must have a positive finite scale and a finite offset"
                    )));
                }
                out.insert(
                    key,
                    LinearFit {
                        scale: fit.scale,
                        offset: fit.offset,
                    },
                );
            }
            Some(out)
        }
    };
    let mix = settle_mix(
        palette,
        raw_mix.as_ref().map(read_mix).transpose()?,
        &inputs,
    )?;
    Ok(Settings {
        palette,
        inputs,
        reference,
        crop,
        fits,
        chroma_smoothing: range(
            "chromaSmoothing",
            raw.chroma_smoothing.unwrap_or(CHROMA_SMOOTHING_DEFAULT),
            0.0,
            CHROMA_SMOOTHING_MAX,
        )?,
        star_sigma: {
            let mut out = std::collections::BTreeMap::new();
            for (role, sigma) in raw.star_sigma.unwrap_or_default() {
                if FilterRole::from_wire(&role).is_none() {
                    return Err(invalid(format!("starSigma names an unknown role '{role}'")));
                }
                out.insert(role, range("starSigma", sigma, 0.0, 50.0)?);
            }
            out
        },
        ha_red_weight: range(
            "haRedWeight",
            raw.ha_red_weight.unwrap_or(HA_RED_WEIGHT_DEFAULT),
            0.0,
            1.0,
        )?,
        ha_luminance_weight: range(
            "haLuminanceWeight",
            raw.ha_luminance_weight
                .unwrap_or(HA_LUMINANCE_WEIGHT_DEFAULT),
            0.0,
            1.0,
        )?,
        mix,
        flatten: raw.flatten.as_ref().map(read_flatten).transpose()?,
    })
}

/// The fits a render used, measured or pinned, keyed as the parameters store
/// them.
struct Fits<'a> {
    pinned: Option<&'a std::collections::BTreeMap<String, LinearFit>>,
    used: std::collections::BTreeMap<String, LinearFit>,
}

impl Fits<'_> {
    /// The pinned fit `key`, or one measured from `x` onto `y`.
    fn get(&mut self, key: &str, x: &[f32], y: &[f32], what: &str) -> Result<LinearFit, OpError> {
        let fit = match self.pinned.and_then(|map| map.get(key)) {
            Some(fit) => *fit,
            None => robust_fit(x, y).ok_or_else(|| {
                invalid(format!(
                    "{what}: the two masters share too few star or object pixels above the sky to match their flux scales"
                ))
            })?,
        };
        self.used.insert(key.to_string(), fit);
        Ok(fit)
    }
}

fn mapped(plane: &[f32], fit: LinearFit) -> Vec<f32> {
    plane.iter().map(|v| fit.apply(*v)).collect()
}

impl DarkroomOp for ChannelCombineV1 {
    fn id(&self) -> &'static str {
        OP_ID
    }

    fn version(&self) -> u32 {
        OP_VERSION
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

    fn output_size(&self, params: &Value, _width: u32, _height: u32) -> Option<(u32, u32)> {
        read_settings(params)
            .ok()
            .map(|settings| (settings.crop.width, settings.crop.height))
    }

    /// The measured flux fits, and with `flatten` every surface the
    /// measurement fitted, written into the step. `None` when the fits were
    /// not measured, when a requested flattening was not reported, or when
    /// the step already carried both.
    fn pinned(&self, params: &Value, measurement: &Value) -> Option<Value> {
        let fits = measurement.get("fits")?;
        let flatten = match params.get("flatten") {
            None => None,
            Some(_) => Some(measurement.get("flatten")?),
        };
        let pinned_already =
            |report: &Value, key: &str| report.get(key).and_then(Value::as_bool) == Some(true);
        let flatten_pinned = flatten.is_none_or(|measured| {
            pinned_already(measured, "throughputPinned")
                && pinned_already(measured, "backgroundPinned")
        });
        if pinned_already(measurement, "fitsPinned") && flatten_pinned {
            return None;
        }
        let mut pinned = params.clone();
        pinned["fits"] = fits.clone();
        if let Some(measured) = flatten {
            pinned["flatten"] = pinned_flatten(measured);
        }
        Some(pinned)
    }

    fn validate_params(&self, params: &Value) -> Result<(), OpError> {
        read_settings(params).map(|_| ())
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
        let settings = read_settings(params)?;
        let level = ctx.level();
        let reference = &settings.inputs[settings.reference];
        let expected = ImagePyramid::dims_at(reference.width, reference.height, level);
        if (image.width(), image.height()) != expected {
            return Err(invalid(format!(
                "the base image is {}x{} at level {level}, but the reference master is {}x{} ({}x{} at this level); render this step over the reference master",
                image.width(),
                image.height(),
                reference.width,
                reference.height,
                expected.0,
                expected.1
            )));
        }
        let crop = settings.crop.at_level(level);
        if crop.x + crop.width > image.width() || crop.y + crop.height > image.height() {
            return Err(invalid(
                "the crop falls outside the base image at this level",
            ));
        }
        let width = crop.width as usize;
        let height = crop.height as usize;

        // Every input resampled onto the crop window, one plane per channel.
        let mut planes: Vec<Vec<Vec<f32>>> = Vec::with_capacity(settings.inputs.len());
        for (index, input) in settings.inputs.iter().enumerate() {
            ctx.check_cancel()?;
            if input.reference {
                planes.push(deinterleave(
                    &crop_window(image, crop),
                    image.channels() as usize,
                ));
                continue;
            }
            let source = {
                let sources = ctx.sources().ok_or_else(|| OpError::Unavailable {
                    op_id: OP_ID,
                    op_version: OP_VERSION,
                    reason: "this render was given no masters beyond the base, so the other filters cannot be read".to_string(),
                })?;
                let loaded = sources.level(&input.path, level).map_err(invalid)?;
                let expected = ImagePyramid::dims_at(input.width, input.height, level);
                if (loaded.width(), loaded.height()) != expected {
                    return Err(invalid(format!(
                        "input {} ('{}') is {}x{} at level {level} but was registered as {}x{} ({}x{} at this level); the master changed since the step was drafted",
                        index + 1,
                        input.path,
                        loaded.width(),
                        loaded.height(),
                        input.width,
                        input.height,
                        expected.0,
                        expected.1
                    )));
                }
                if input.role == FilterRole::Color && loaded.channels() != 3 {
                    return Err(invalid(format!(
                        "input {} is listed as one-shot color but has {} channel(s)",
                        index + 1,
                        loaded.channels()
                    )));
                }
                if input.role != FilterRole::Color && loaded.channels() != 1 {
                    return Err(invalid(format!(
                        "input {} is listed as a {} master but has {} channels",
                        index + 1,
                        input.role.short_name(),
                        loaded.channels()
                    )));
                }
                loaded
            };
            let interleaved = warp_window(&source, &input.transform.at_level(level), crop, ctx)?;
            planes.push(deinterleave(&interleaved, source.channels() as usize));
        }
        ctx.check_cancel()?;

        let mut fits = Fits {
            pinned: settings.fits.as_ref(),
            used: std::collections::BTreeMap::new(),
        };

        // One plane set per role: several sessions scaled onto the first.
        let mut by_role: std::collections::BTreeMap<FilterRole, Vec<Vec<f32>>> =
            std::collections::BTreeMap::new();
        let mut primary: std::collections::BTreeMap<FilterRole, usize> =
            std::collections::BTreeMap::new();
        for (index, input) in settings.inputs.iter().enumerate() {
            let first = *primary.entry(input.role.clone()).or_insert(index);
            if first == index {
                continue;
            }
            let key = format!("session{index}");
            let fit = fits.get(
                &key,
                &mean_plane(&planes[index]),
                &mean_plane(&planes[first]),
                &format!("matching input {} to input {}", index + 1, first + 1),
            )?;
            for channel in planes[index].iter_mut() {
                *channel = mapped(channel, fit);
            }
        }
        for (role, first) in &primary {
            let members: Vec<usize> = settings
                .inputs
                .iter()
                .enumerate()
                .filter(|(_, i)| &i.role == role)
                .map(|(n, _)| n)
                .collect();
            let channels = planes[*first].len();
            let combined: Vec<Vec<f32>> = (0..channels)
                .map(|c| {
                    let set: Vec<Vec<f32>> =
                        members.iter().map(|m| planes[*m][c].clone()).collect();
                    weighted_mean(&set)
                })
                .collect();
            by_role.insert(role.clone(), combined);
        }
        drop(planes);
        ctx.check_cancel()?;

        let mut flatten_report = Map::new();
        if let Some(spec) = &settings.flatten {
            flatten_report = flatten_planes(&mut by_role, spec, image, width, height, ctx)?;
        }

        let take =
            |role: FilterRole| -> Vec<Vec<f32>> { by_role.get(&role).cloned().unwrap_or_default() };
        let rgb_from = |by_role: &std::collections::BTreeMap<FilterRole, Vec<Vec<f32>>>| -> Option<[Vec<f32>; 3]> {
            if let Some(color) = by_role.get(&FilterRole::Color) {
                if let (Some(r), Some(g), Some(b)) = (color.first(), color.get(1), color.get(2)) {
                    return Some([r.clone(), g.clone(), b.clone()]);
                }
            }
            match (
                by_role.get(&FilterRole::Red),
                by_role.get(&FilterRole::Green),
                by_role.get(&FilterRole::Blue),
            ) {
                (Some(r), Some(g), Some(b)) => Some([r[0].clone(), g[0].clone(), b[0].clone()]),
                _ => None,
            }
        };

        let [mut red, mut green, mut blue] = match settings.palette {
            Palette::Rgb | Palette::Lrgb | Palette::HaRgb | Palette::HaLrgb | Palette::Osc => {
                rgb_from(&by_role).ok_or_else(|| {
                    invalid("the palette's red, green and blue masters are missing")
                })?
            }
            Palette::Sho | Palette::Hoo | Palette::Custom => {
                let mix = settings
                    .mix
                    .as_ref()
                    .ok_or_else(|| invalid("the palette carries no channel mix"))?;
                mix_narrowband(&by_role, mix, &mut fits)?
            }
        };

        let mut luminance = by_role.get(&FilterRole::Luminance).map(|l| l[0].clone());
        if matches!(settings.palette, Palette::HaRgb | Palette::HaLrgb) {
            let ha = take(FilterRole::HAlpha).remove(0);
            let fr = fits.get("hAlphaToRed", &ha, &red, "matching Ha to red")?;
            red = blend(&red, &mapped(&ha, fr), settings.ha_red_weight);
            if settings.palette == Palette::HaLrgb {
                if let Some(l) = luminance.take() {
                    let fl =
                        fits.get("hAlphaToLuminance", &ha, &l, "matching Ha to the luminance")?;
                    luminance = Some(blend(&l, &mapped(&ha, fl), settings.ha_luminance_weight));
                }
            }
        }
        ctx.check_cancel()?;

        if let Some(spec) = &settings.flatten {
            let box_px = (spec.chroma_box * ctx.scale()).round() as usize;
            if box_px > 0 {
                let chroma =
                    flatten_chroma([&mut red, &mut green, &mut blue], width, height, box_px);
                flatten_report.insert(
                    "chroma".to_string(),
                    chroma.map_or(Value::Null, |c| c.report()),
                );
            }
            flatten_report.insert("chromaBox".to_string(), json!(spec.chroma_box));
        }

        if settings.palette.uses_luminance() {
            let l =
                luminance.ok_or_else(|| invalid("the palette's luminance master is missing"))?;
            let y: Vec<f32> = (0..l.len())
                .map(|i| ((red[i] as f64 + green[i] as f64 + blue[i] as f64) / 3.0) as f32)
                .collect();
            let fit = fits.get(
                "luminanceToRgb",
                &l,
                &y,
                "matching the luminance to the RGB",
            )?;
            let l = mapped(&l, fit);
            let sigma = chroma_sigmas(&settings).map(|s| s * ctx.scale());
            [red, green, blue] = apply_luminance([&red, &green, &blue], &l, width, height, sigma);
        }
        ctx.check_cancel()?;

        let mut out = vec![0.0_f32; width * height * 3];
        for (i, pixel) in out.as_chunks_mut::<3>().0.iter_mut().enumerate() {
            *pixel = [red[i], green[i], blue[i]];
        }
        let mut combined = image.with_geometry(crop.width, crop.height, 3, out)?;
        combined.translate_reference_pixel(crop.x as f64, crop.y as f64);
        let header = combined.header_mut();
        header.set_string("FILTER", settings.palette.display_name());
        if header.get("NAXIS").is_some() {
            header.set_int("NAXIS", 3);
            header.set_int("NAXIS3", 3);
        }

        let mut fit_json = Map::new();
        for (key, fit) in &fits.used {
            fit_json.insert(
                key.clone(),
                json!({"scale": fit.scale, "offset": fit.offset}),
            );
        }
        let measurement = json!({
            "palette": settings.palette.as_wire(),
            "inputs": settings
                .inputs
                .iter()
                .map(|i| json!({"role": i.role.as_wire(), "filter": i.filter}))
                .collect::<Vec<_>>(),
            "fits": Value::Object(fit_json),
            "fitsPinned": settings.fits.as_ref().is_some_and(|f| !f.is_empty()),
        });
        let mut measurement = measurement;
        if let Some(mix) = &settings.mix {
            measurement["mix"] = mix.to_json();
        }
        if settings.flatten.is_some() {
            measurement["flatten"] = Value::Object(flatten_report);
        }
        Ok(OpApplied::measured(combined, measurement))
    }
}

/// The `flatten` parameter that replays a measured flattening: the chroma box
/// and every surface's degree and coefficients. A plane the measurement could
/// not fit is left out, which is how a pinned step applies no surface to it.
fn pinned_flatten(measured: &Value) -> Value {
    let surfaces = |name: &str| -> Value {
        let mut out = Map::new();
        if let Some(map) = measured.get(name).and_then(Value::as_object) {
            for (key, fit) in map {
                if let (Some(degree), Some(coefficients)) =
                    (fit.get("degree"), fit.get("coefficients"))
                {
                    out.insert(
                        key.clone(),
                        json!({"degree": degree, "coefficients": coefficients}),
                    );
                }
            }
        }
        Value::Object(out)
    };
    let mut pinned = json!({
        "throughput": surfaces("throughput"),
        "background": surfaces("background"),
    });
    if let Some(chroma_box) = measured.get("chromaBox") {
        pinned["chromaBox"] = chroma_box.clone();
    }
    pinned
}

/// Red, green and blue as `mix` weighs the narrowband planes of `by_role`.
///
/// Every line is first matched onto one anchor (Ha when it is there, otherwise
/// the first of SII and OIII) so the stars carry the same flux in each plane and
/// come out neutral under equal weights. The match is what PixInsight's
/// LinearFit does to the masters before a PixelMath mix; the weights then apply
/// to the matched planes exactly as written, and each channel's sky is held at
/// the level the matched planes share (see the module documentation).
fn mix_narrowband(
    by_role: &BTreeMap<FilterRole, Vec<Vec<f32>>>,
    mix: &ChannelMix,
    fits: &mut Fits<'_>,
) -> Result<[Vec<f32>; 3], OpError> {
    let anchor = [FilterRole::HAlpha, FilterRole::Sii, FilterRole::Oiii]
        .into_iter()
        .find(|role| by_role.contains_key(role))
        .ok_or_else(|| invalid("the palette's narrowband masters are missing"))?;
    let anchor_plane = &by_role[&anchor][0];
    let anchor_wire = anchor.as_wire();
    let mut matched: BTreeMap<FilterRole, Vec<f32>> = BTreeMap::new();
    for role in NARROWBAND_ROLES {
        let Some(planes) = by_role.get(&role) else {
            continue;
        };
        if role == anchor {
            continue;
        }
        let key = format!(
            "{}To{}{}",
            role.as_wire(),
            anchor_wire[..1].to_uppercase(),
            &anchor_wire[1..]
        );
        let fit = fits.get(
            &key,
            &planes[0],
            anchor_plane,
            &format!("matching {} to {}", role.short_name(), anchor.short_name()),
        )?;
        matched.insert(role, mapped(&planes[0], fit));
    }
    let plane_of = |role: &FilterRole| -> Result<&Vec<f32>, OpError> {
        if *role == anchor {
            Ok(anchor_plane)
        } else {
            matched.get(role).ok_or_else(|| {
                invalid(format!(
                    "the mix reads a {} master and none is listed",
                    role.short_name()
                ))
            })
        }
    };
    let pedestal = background_and_noise(anchor_plane).0;
    let channel = |row: &[(FilterRole, f64)]| -> Result<Vec<f32>, OpError> {
        let terms: Vec<(&Vec<f32>, f64)> = row
            .iter()
            .filter(|(_, weight)| *weight != 0.0)
            .map(|(role, weight)| Ok((plane_of(role)?, *weight)))
            .collect::<Result<_, OpError>>()?;
        // A lone weight of one is the plane itself, bit for bit.
        if let [(plane, weight)] = terms[..] {
            if weight == 1.0 {
                return Ok(plane.clone());
            }
        }
        let total: f64 = terms.iter().map(|(_, weight)| weight).sum();
        let sky_hold = pedestal * (1.0 - total);
        Ok((0..anchor_plane.len())
            .map(|i| {
                (terms
                    .iter()
                    .map(|(plane, weight)| plane[i] as f64 * weight)
                    .sum::<f64>()
                    + sky_hold) as f32
            })
            .collect())
    };
    Ok([
        channel(&mix.0[0])?,
        channel(&mix.0[1])?,
        channel(&mix.0[2])?,
    ])
}

/// Flatten every registered plane: divide out its throughput relative to the
/// reference plane, then subtract its sky surface. Pinned surfaces apply as
/// given; a surface not pinned is measured from the field, and a plane the
/// measurement cannot support is left as it is and reported so.
///
/// The reference is the luminance plane when there is one, otherwise the mean
/// of every plane; it gets no throughput of its own.
fn flatten_planes(
    by_role: &mut BTreeMap<FilterRole, Vec<Vec<f32>>>,
    spec: &FlattenSpec,
    template: &OpImage,
    width: usize,
    height: usize,
    ctx: &OpContext,
) -> Result<Map<String, Value>, OpError> {
    let reference: Vec<f32> = match by_role.get(&FilterRole::Luminance) {
        Some(l) => l[0].clone(),
        None => {
            let planes: Vec<&Vec<f32>> = by_role.values().flatten().collect();
            let n = planes.len() as f64;
            (0..width * height)
                .map(|i| (planes.iter().map(|p| p[i] as f64).sum::<f64>() / n) as f32)
                .collect()
        }
    };
    let stars = if spec.throughput.is_none() || spec.background.is_none() {
        let image = template.with_geometry(width as u32, height as u32, 1, reference.clone())?;
        Some(FieldStars::detect(&image, ctx)?)
    } else {
        None
    };
    let mut throughput = Map::new();
    let mut background = Map::new();
    for (role, planes) in by_role.iter_mut() {
        let count = planes.len();
        for (channel, plane) in planes.iter_mut().enumerate() {
            ctx.check_cancel()?;
            let key = plane_key(role, channel, count);
            if *role != FilterRole::Luminance {
                let surface = match (&spec.throughput, &stars) {
                    (Some(pinned), _) => pinned.get(&key).cloned(),
                    (None, Some(stars)) => {
                        let fit = measure_throughput(plane, &reference, width, height, stars);
                        throughput.insert(
                            key.clone(),
                            fit.as_ref().map_or(Value::Null, |f| f.report()),
                        );
                        fit.map(|f| f.surface)
                    }
                    (None, None) => None,
                };
                if let Some(surface) = &surface {
                    apply_throughput(plane, width, height, surface);
                }
            }
            let surface = match (&spec.background, &stars) {
                (Some(pinned), _) => pinned.get(&key).cloned(),
                (None, Some(stars)) => {
                    let fit = measure_background(plane, width, height, stars, ctx)?;
                    background.insert(
                        key.clone(),
                        fit.as_ref().map_or(Value::Null, |f| f.report()),
                    );
                    fit.map(|f| f.surface)
                }
                (None, None) => None,
            };
            if let Some(surface) = &surface {
                apply_background(plane, width, height, surface);
            }
        }
    }
    let mut report = Map::new();
    report.insert(
        "throughputPinned".to_string(),
        json!(spec.throughput.is_some()),
    );
    report.insert(
        "backgroundPinned".to_string(),
        json!(spec.background.is_some()),
    );
    if spec.throughput.is_none() {
        report.insert("throughput".to_string(), Value::Object(throughput));
    }
    if spec.background.is_none() {
        report.insert("background".to_string(), Value::Object(background));
    }
    if let Some(stars) = &stars {
        report.insert(
            "photometryStars".to_string(),
            json!(stars.photometry_count()),
        );
    }
    Ok(report)
}

/// The chromaticity blur of each color channel, in full-resolution pixels:
/// the PSF match that brings the three channels' stars to one profile, then
/// `chromaSmoothing` on top, added in quadrature.
///
/// A channel whose stars are narrower than another's would otherwise color
/// every star's core with its own channel and its wings with the other, since
/// each pixel's color is the ratio of the channels there.
fn chroma_sigmas(settings: &Settings) -> [f64; 3] {
    let sigma_of = |roles: &[FilterRole]| {
        roles
            .iter()
            .find_map(|r| settings.star_sigma.get(r.as_wire()).copied())
    };
    let color = sigma_of(&[FilterRole::Color]);
    let measured = [
        sigma_of(&[FilterRole::Red]).or(color),
        sigma_of(&[FilterRole::Green]).or(color),
        sigma_of(&[FilterRole::Blue]).or(color),
    ];
    let matched = match measured {
        [Some(r), Some(g), Some(b)] => psf_match_sigmas([r, g, b]),
        _ => [0.0; 3],
    };
    matched.map(|m| (m * m + settings.chroma_smoothing * settings.chroma_smoothing).sqrt())
}

fn crop_window(image: &OpImage, crop: Rect) -> Vec<f32> {
    let channels = image.channels() as usize;
    let width = image.width() as usize;
    let data = image.data();
    let mut out = Vec::with_capacity(crop.width as usize * crop.height as usize * channels);
    for y in crop.y as usize..(crop.y + crop.height) as usize {
        let start = (y * width + crop.x as usize) * channels;
        out.extend_from_slice(&data[start..start + crop.width as usize * channels]);
    }
    out
}

fn deinterleave(data: &[f32], channels: usize) -> Vec<Vec<f32>> {
    if channels == 1 {
        return vec![data.to_vec()];
    }
    (0..channels)
        .map(|c| data.iter().skip(c).step_by(channels).copied().collect())
        .collect()
}

fn mean_plane(channels: &[Vec<f32>]) -> Vec<f32> {
    if channels.len() == 1 {
        return channels[0].clone();
    }
    let n = channels.len() as f64;
    (0..channels[0].len())
        .map(|i| (channels.iter().map(|c| c[i] as f64).sum::<f64>() / n) as f32)
        .collect()
}

#[cfg(test)]
#[path = "channel_combine_tests.rs"]
mod channel_combine_tests;
