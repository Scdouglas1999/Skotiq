//! The operation catalogue the editor and the autopilot read, and the
//! autopilot's first draft.
//!
//! Each operation describes its own parameters
//! ([`DarkroomOp::params`](skotiq_imaging::recipe::DarkroomOp::params)); the
//! catalogue publishes those descriptions once, so neither the editor nor the
//! draft carries a second copy of a range or a default.

use std::sync::Arc;

use serde_json::{json, Map, Value};
use skotiq_imaging::recipe::composite::Palette;
use skotiq_imaging::recipe::ops::background_extract::{choose_degree, BackgroundExtractV1};
use skotiq_imaging::recipe::ops::chroma_denoise::ChromaDenoiseV1;
use skotiq_imaging::recipe::ops::color_calibrate::ColorCalibrateV1;
use skotiq_imaging::recipe::ops::crop::{auto_rect, CropV1};
use skotiq_imaging::recipe::ops::denoise::DenoiseV1;
use skotiq_imaging::recipe::ops::saturation::SaturationV1;
use skotiq_imaging::recipe::ops::scnr::ScnrV1;
use skotiq_imaging::recipe::ops::stretch::{auto_params, StretchV1};
use skotiq_imaging::recipe::{
    builtin_ops, default_params, example_params, render, DarkroomOp, MasterSource, OpContext,
    OpImage, ParamSpec, Recipe, RecipeAuthor, RecipeError, RecipeStep, RenderOptions,
};

use crate::darkroom::state::{registry, render_cache, LoadedMaster};

/// The narrowband palettes as the weights each one is, so an editor can show
/// what SHO or HOO does and offer either as the start of a custom mix.
pub(crate) fn channel_mixes_json() -> Value {
    [Palette::Sho, Palette::Hoo]
        .iter()
        .filter_map(|palette| {
            palette.mix().map(|mix| {
                json!({
                    "palette": palette.as_wire(),
                    "name": palette.display_name(),
                    "mix": mix.to_json(),
                })
            })
        })
        .collect()
}

/// A JSON constant from an operation's parameter table. One that does not
/// parse is a mistake in the operation's declaration, and the catalogue reports
/// it rather than publishing a null the editor would draw a control from.
fn spec_json(
    op: &dyn DarkroomOp,
    param: &str,
    slot: &str,
    value: Result<Value, serde_json::Error>,
) -> Result<Value, String> {
    value.map_err(|e| format!("the {slot} of {}.{param} is not valid JSON: {e}", op.id()))
}

/// One parameter as wire JSON.
fn param_json(op: &dyn DarkroomOp, param: &ParamSpec) -> Result<Value, String> {
    let mut entry = json!({
        "name": param.name,
        "displayName": param.display_name,
        "kind": param.kind.as_wire(),
        "required": param.required,
        "example": spec_json(op, param.name, "example", param.example.to_json())?,
        "independent": param.independent,
        "summary": param.summary,
    });
    if let Some(min) = param.min {
        entry["min"] = json!(min);
    }
    if let Some(max) = param.max {
        entry["max"] = json!(max);
    }
    if let Some(length) = param.length {
        entry["length"] = json!(length);
    }
    if let Some((min_length, max_length)) = param.length_range {
        entry["minLength"] = json!(min_length);
        entry["maxLength"] = json!(max_length);
    }
    if !param.allowed.is_empty() {
        entry["allowed"] = json!(param.allowed.iter().map(|c| c.wire).collect::<Vec<_>>());
        entry["allowedLabels"] = json!(param.allowed.iter().map(|c| c.label).collect::<Vec<_>>());
    }
    if let Some(default) = param.default {
        entry["default"] = spec_json(op, param.name, "default", default.to_json())?;
    }
    Ok(entry)
}

/// The catalogue as wire JSON: every operation this build registers, in
/// registration order.
pub(crate) fn ops_json() -> Result<Value, String> {
    let mut ops = Vec::new();
    for op in builtin_ops() {
        let op = op.as_ref();
        let params = op
            .params()
            .iter()
            .map(|param| param_json(op, param))
            .collect::<Result<Vec<_>, _>>()?;
        let mut entry = json!({
            "id": op.id(),
            "version": op.version(),
            "stage": op.stage().as_wire(),
            "summary": op.summary(),
            "params": params,
            "defaults": spec_json(op, "*", "defaults", default_params(op.params()))?,
            "example": spec_json(op, "*", "example", example_params(op.params()))?,
        });
        if let Some(expected) = op.three_channels_expected() {
            entry["threeChannels"] = json!(expected);
        }
        ops.push(entry);
    }
    Ok(Value::Array(ops))
}

/// Longest edge the draft's linear prefix is measured at.
///
/// The stretch parameters are value-domain, so measuring them at a coarse level
/// costs a fraction of a full render and reads the same background and the same
/// dynamic range the full render will.
const DRAFT_MEASURE_MAX_DIMENSION: u32 = 1024;

/// A first-draft recipe for `master`, plus the measurements behind it.
///
/// The draft is the autopilot's opening interpretation: trim the registration
/// edge, flatten the background, shrink the noise, calibrate colour when the
/// master has colour to calibrate, and lift the background to a viewable level.
/// Every step that cannot be drafted is left out and the reason is recorded —
/// a draft never carries a step whose parameters were guessed.
pub(crate) fn draft_for_master(
    master: &LoadedMaster,
    recipe_id: &str,
    base_master_ref: &str,
) -> Result<Value, String> {
    draft(master, recipe_id, base_master_ref, None)
}

/// A colour composite's first step and the masters it reads beyond the base.
pub(crate) struct CompositePrefix {
    pub(crate) step: RecipeStep,
    pub(crate) sources: Arc<dyn MasterSource>,
}

/// A first-draft recipe whose first step combines a target's per-filter
/// masters over `master`, the reference they were registered onto.
///
/// The combination's flux fits are measured at full resolution here and pinned
/// into the step, so every preview level renders the same balance.
pub(crate) fn draft_for_composite(
    master: &LoadedMaster,
    recipe_id: &str,
    base_master_ref: &str,
    composite: CompositePrefix,
) -> Result<Value, String> {
    draft(master, recipe_id, base_master_ref, Some(composite))
}

/// Pyramid level the draft's stretch is measured at: full resolution.
const STRETCH_MEASURE_LEVEL: u32 = 0;

/// Saturation boost a color draft carries after its stretch. The stretch keeps
/// the linear color ratios, which on a galaxy's faint arms read as gray; a
/// gentle boost, protected at both ends of the range, brings out the color the
/// data measured without pushing star cores apart.
const DRAFT_SATURATION: f64 = 0.25;

/// Polynomial degrees the draft considers for the background surface, lowest
/// first. The operation's own default is the first.
const BACKGROUND_ORDERS: [u32; 3] = [2, 3, 4];
/// Fewest sky samples per polynomial term a degree's residual is trusted from.
const BACKGROUND_SAMPLES_PER_TERM: usize = 2;
/// The lowest degree whose sky residual is within this factor of the best
/// degree's is drafted: a surface that bends more must earn it.
const BACKGROUND_ORDER_GAIN: f64 = 0.7;

fn draft(
    master: &LoadedMaster,
    recipe_id: &str,
    base_master_ref: &str,
    composite: Option<CompositePrefix>,
) -> Result<Value, String> {
    let base = master.pyramid.base();
    let mut notes: Vec<Value> = Vec::new();
    let mut steps: Vec<RecipeStep> = Vec::new();
    let mut sources: Option<Arc<dyn MasterSource>> = None;
    let mut crop_params = None;
    let channels;

    if let Some(composite) = composite {
        let pinned = pin_combine_fits(
            master,
            recipe_id,
            base_master_ref,
            composite.step,
            &composite.sources,
        )?;
        steps.push(pinned);
        sources = Some(composite.sources);
        channels = 3;
        notes.push(json!({
            "opId": CropV1.id(),
            "outcome": "omitted",
            "reason": "the channel combination already crops to the area every master covers",
        }));
        notes.push(json!({
            "opId": BackgroundExtractV1.id(),
            "outcome": "omitted",
            "reason": "the channel combination already flattened each master's sky before combining them, and a second surface over the combined color would only refit what is left of the noise",
        }));
    } else {
        channels = base.channels();
        match auto_rect(base) {
            Some(rect) => {
                steps.push(RecipeStep::of(&CropV1).with_params(rect.to_params()));
                crop_params = Some(rect.to_params());
            }
            None => {
                notes.push(json!({
                    "opId": CropV1.id(),
                    "outcome": "omitted",
                    "reason": "no fully covered rectangle survives in this master, so no crop is proposed",
                }));
            }
        }
    }

    let measure_level = master
        .pyramid
        .level_for_max_dimension(DRAFT_MEASURE_MAX_DIMENSION);

    // The stored step carries an empty payload unless a measurement says
    // otherwise: a documented default lives in the operation for the life of
    // its version, and writing one into the recipe would freeze today's value
    // into a recipe that should follow it.
    if sources.is_none() {
        let background = choose_background_order(
            master,
            measure_level,
            recipe_id,
            base_master_ref,
            &steps,
            sources.as_ref(),
        );
        match background {
            Some((order, reason)) => {
                let step = if order == BACKGROUND_ORDERS[0] {
                    RecipeStep::of(&BackgroundExtractV1)
                } else {
                    RecipeStep::of(&BackgroundExtractV1).with_params(json!({"modelOrder": order}))
                };
                steps.push(step);
                notes.push(
                    json!({"opId": BackgroundExtractV1.id(), "outcome": "included", "reason": reason}),
                );
            }
            None => steps.push(RecipeStep::of(&BackgroundExtractV1)),
        }
    }
    if channels == 3 {
        // The PixInsight order: balance and neutralize, smooth the background's
        // color, remove green, then reduce noise. Colour is calibrated before
        // any smoothing, which would pull every star's measured colour toward
        // the sky's; green is removed after the color smoothing, because SCNR's
        // minimum over a noisy neutral sky takes green below it and tints the
        // sky magenta. The denoiser leaves chroma to the color smoothing, which
        // protects stars and the target instead of blurring their color too.
        // Catalog stars are placed through the plate solve; a master without
        // one is balanced on its own field's stars instead of left unbalanced.
        let white_reference = if base.wcs().is_some() {
            json!({"neutralizeBackground": true})
        } else {
            notes.push(json!({
                "opId": ColorCalibrateV1.id(),
                "outcome": "included",
                "reason": "this master carries no plate solve, so catalog stars cannot be placed on it; the balance renders the median color of the field's own isolated, unsaturated stars neutral",
            }));
            json!({"neutralizeBackground": true, "whiteReference": "averageStar"})
        };
        steps.push(RecipeStep::of(&ColorCalibrateV1).with_params(white_reference));
        steps.push(RecipeStep::of(&ChromaDenoiseV1).with_params(json!({"amount": 0.35})));
        steps.push(RecipeStep::of(&ScnrV1));
        // A first draft should retain faint star wings. Full-strength shrinkage
        // over four scales made rings conspicuous after the automatic stretch.
        steps.push(RecipeStep::of(&DenoiseV1).with_params(json!({
            "chromaStrength": 0.0, "scaleCount": 2,
            "thresholdSigma": 2.0, "strength": 0.35,
        })));
        notes.push(json!({
            "opId": DenoiseV1.id(), "outcome": "included",
            "reason": "the automatic edit uses gentle reduction on the two finest noise scales to preserve star wings and faint detail; stronger smoothing remains available in the editor",
        }));
        notes.push(json!({
            "opId": ScnrV1.id(),
            "outcome": "included",
            "reason": "nothing in a broadband deep-sky field is green, so green is limited to the average of red and blue at PixInsight's default amount",
        }));
    } else {
        steps.push(RecipeStep::of(&DenoiseV1));
        let (count, coverage) = if channels == 1 {
            ("1 channel".to_string(), "the one channel it was given")
        } else {
            (format!("{channels} channels"), "the channels it was given")
        };
        notes.push(json!({
            "opId": ColorCalibrateV1.id(),
            "outcome": "omitted",
            "reason": format!(
                "this master has {count} and the color fit needs three, so this draft covers {coverage}; the color composite of this target's per-filter masters is drafted separately",
            ),
        }));
    }

    // The stretch is measured at full resolution: its black point sits a
    // number of noise sigmas under the sky and its white point at the brightest
    // star core, and a coarse level has averaged both down.
    let (measured, mut steps, measurements) = measure_linear_prefix(
        master,
        STRETCH_MEASURE_LEVEL,
        recipe_id,
        base_master_ref,
        steps,
        &mut notes,
        sources.as_ref(),
    )?;
    pin_star_balance(&mut steps, &measurements);
    let measured = match stretch_measure_stop(&steps) {
        Some(stop) if stop + 1 < steps.len() => render_prefix(
            master,
            STRETCH_MEASURE_LEVEL,
            recipe_id,
            base_master_ref,
            &steps[..=stop],
            sources.as_ref(),
        )?,
        _ => measured,
    };
    let stretch_params = match auto_params(&measured) {
        Ok(params) => {
            let mut payload = params.to_params();
            if measured.channels() == 3 {
                // Colour is stretched through each pixel's channel mean, so the
                // stretch keeps the hue and saturation the linear image has.
                payload["colorMode"] = json!("luminance");
            }
            steps.push(RecipeStep::of(&StretchV1).with_params(payload.clone()));
            if measured.channels() == 3 {
                steps.push(
                    RecipeStep::of(&SaturationV1).with_params(json!({"amount": DRAFT_SATURATION})),
                );
            }
            Some(payload)
        }
        Err(reason) => {
            notes.push(json!({
                "opId": StretchV1.id(),
                "outcome": "omitted",
                "reason": reason.to_string(),
            }));
            None
        }
    };

    let mut draft = Recipe::new(
        if recipe_id.is_empty() {
            "draft"
        } else {
            recipe_id
        },
        base_master_ref,
        RecipeAuthor::Autopilot,
    );
    draft.steps = steps;
    let ops = registry()?;
    skotiq_imaging::recipe::validate(&draft, ops).map_err(|e| {
        format!("the drafted recipe does not validate against this build's operations: {e}")
    })?;

    let mut defaults = Map::new();
    for op in [&BackgroundExtractV1 as &dyn DarkroomOp, &DenoiseV1] {
        defaults.insert(
            op.id().to_string(),
            spec_json(op, "*", "defaults", default_params(op.params()))?,
        );
    }

    Ok(json!({
        "recipe": serde_json::to_value(&draft)
            .map_err(|e| format!("cannot encode the drafted recipe: {e}"))?,
        "notes": notes,
        "autoParams": {
            "cropRect": crop_params,
            "stretch": stretch_params,
            "stretchMeasuredAtLevel": STRETCH_MEASURE_LEVEL,
            "defaults": Value::Object(defaults),
        },
    }))
}

/// Render the combination once at full resolution and write the flux fits it
/// measured into the step.
fn pin_combine_fits(
    master: &LoadedMaster,
    recipe_id: &str,
    base_master_ref: &str,
    step: RecipeStep,
    sources: &Arc<dyn MasterSource>,
) -> Result<RecipeStep, String> {
    let mut probe = Recipe::new(
        format!("{recipe_id}:combine-measure"),
        base_master_ref,
        RecipeAuthor::Autopilot,
    );
    probe.steps = vec![step.clone()];
    let ctx = OpContext::new().with_sources(Arc::clone(sources));
    let output = {
        let mut cache = render_cache();
        render(
            &probe,
            master.pyramid.base(),
            registry()?,
            &mut cache,
            &ctx,
            RenderOptions::full().over_master(master.identity.as_str()),
        )
        .map_err(|e| format!("the per-filter masters could not be combined: {e}"))?
    };
    let fits = output
        .report
        .steps
        .first()
        .and_then(|s| s.measurement.as_ref())
        .and_then(|m| m.get("fits"))
        .cloned()
        .ok_or_else(|| "the channel combination reported no flux fits to pin".to_string())?;
    let mut params = step.params.clone();
    params["fits"] = fits;
    if params.get("flatten").is_some() {
        let measured = output
            .report
            .steps
            .first()
            .and_then(|s| s.measurement.as_ref())
            .and_then(|m| m.get("flatten"))
            .ok_or_else(|| "the channel combination reported no flattening to pin".to_string())?;
        params["flatten"] = pinned_flatten(measured);
    }
    Ok(step.with_params(params))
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

/// The polynomial degree the background surface is drafted at, and why.
///
/// Every degree in [`BACKGROUND_ORDERS`] is rendered over the draft's prefix
/// at the measurement level, reading the operation's own sky residual, and the
/// lowest degree within [`BACKGROUND_ORDER_GAIN`] of the best residual is kept.
/// Every degree is tried, not only the next: symmetric vignetting gains
/// nothing from the odd terms of degree 3 and everything from degree 4. A master with no flat
/// field carries vignetting a quadratic cannot follow; a gentle gradient stays
/// at the quadratic default. `None` when the default cannot be measured, which
/// leaves the step at its defaults for the prefix measurement to judge.
fn choose_background_order(
    master: &LoadedMaster,
    level: u32,
    recipe_id: &str,
    base_master_ref: &str,
    prefix: &[RecipeStep],
    sources: Option<&Arc<dyn MasterSource>>,
) -> Option<(u32, String)> {
    let base = master.pyramid.level(level)?;
    let ops = registry().ok()?;
    let mut ctx = OpContext::new().at_level(level);
    if let Some(sources) = sources {
        ctx = ctx.with_sources(Arc::clone(sources));
    }
    let mut residuals: Vec<(u32, f64)> = Vec::new();
    for order in BACKGROUND_ORDERS {
        let mut probe = Recipe::new(
            format!("{recipe_id}:background-order"),
            base_master_ref,
            RecipeAuthor::Autopilot,
        );
        probe.steps = prefix.to_vec();
        probe
            .steps
            .push(RecipeStep::of(&BackgroundExtractV1).with_params(json!({"modelOrder": order})));
        let output = {
            let mut cache = render_cache();
            render(
                &probe,
                base,
                ops,
                &mut cache,
                &ctx,
                RenderOptions::full()
                    .at_level(level)
                    .over_master(master.identity.as_str()),
            )
        };
        let Ok(output) = output else { continue };
        let sigma = output
            .report
            .steps
            .last()
            .and_then(|s| s.measurement.as_ref())
            .and_then(|m| m.get("residualSigma"))
            .and_then(Value::as_array)
            .map(|values| {
                values
                    .iter()
                    .filter_map(Value::as_f64)
                    .fold(0.0_f64, f64::max)
            });
        let Some(sigma) = sigma else { continue };
        // A surface with barely more samples than terms passes through them,
        // and its residual says nothing about the sky between them.
        let terms = (order as usize + 1) * (order as usize + 2) / 2;
        let fewest = output
            .report
            .steps
            .last()
            .and_then(|s| s.measurement.as_ref())
            .and_then(|m| m.get("samplesUsed"))
            .and_then(Value::as_array)
            .and_then(|values| values.iter().filter_map(Value::as_u64).min());
        if fewest.is_some_and(|n| (n as usize) < BACKGROUND_SAMPLES_PER_TERM * terms) {
            continue;
        }
        residuals.push((order, sigma));
    }
    let chosen = choose_degree(&residuals, BACKGROUND_ORDER_GAIN, f64::NEG_INFINITY)?;
    let listing = residuals
        .iter()
        .map(|(order, sigma)| format!("degree {order}: {sigma:.3}"))
        .collect::<Vec<_>>()
        .join(", ");
    let reason = if chosen == BACKGROUND_ORDERS[0] {
        format!(
            "the background surface stays at its default degree {chosen}: no higher degree removed enough of the sky residual to earn the extra bend (sky residual by degree: {listing})"
        )
    } else {
        format!(
            "the background surface is fitted at degree {chosen}, not the default {}: it is the lowest degree whose sky residual comes within {:.0}% of the best, and the default left far more, the shape vignetting leaves on a master with no flat field (sky residual by degree: {listing})",
            BACKGROUND_ORDERS[0],
            (1.0 / BACKGROUND_ORDER_GAIN - 1.0) * 100.0
        )
    };
    Some((chosen, reason))
}

/// Pin the balance a `color_calibrate` step read from the field's own stars at
/// full resolution, so a preview at a coarse level, which holds too few stars to
/// measure it again, replays it.
fn pin_star_balance(steps: &mut [RecipeStep], measurements: &[Option<Value>]) {
    for (step, measured) in steps.iter_mut().zip(measurements) {
        if step.op_id != ColorCalibrateV1.id() {
            continue;
        }
        let Some(measured) = measured else { continue };
        if measured.get("source").and_then(Value::as_str) != Some("averageStar") {
            continue;
        }
        let mut params = step.params.clone();
        params["channelScale"] = measured["channelScale"].clone();
        if let Some(offset) = measured.get("channelOffset") {
            params["channelOffset"] = offset.clone();
        }
        *step = step.clone().with_params(params);
    }
}

/// The last step the auto stretch is measured after: the step before noise
/// reduction when the draft has one, so the black point is placed by the sky's
/// noise as integrated. Wavelet noise reduction lowers the pixel-to-pixel noise
/// but not the sky's large-scale mottle, and a black point placed a few of the
/// reduced sigmas under the sky lifts that mottle into view. `None` when the
/// whole linear prefix is measured.
fn stretch_measure_stop(steps: &[RecipeStep]) -> Option<usize> {
    let denoise = steps.iter().position(|s| s.op_id == DenoiseV1.id())?;
    denoise.checked_sub(1)
}

/// Render `steps` over `master` at `level` and return the image.
fn render_prefix(
    master: &LoadedMaster,
    level: u32,
    recipe_id: &str,
    base_master_ref: &str,
    steps: &[RecipeStep],
    sources: Option<&Arc<dyn MasterSource>>,
) -> Result<OpImage, String> {
    let base = master
        .pyramid
        .level(level)
        .ok_or_else(|| format!("resolution level {level} is out of range while drafting"))?;
    let mut ctx = OpContext::new().at_level(level);
    if let Some(sources) = sources {
        ctx = ctx.with_sources(Arc::clone(sources));
    }
    if let Some(wcs) = base.wcs() {
        ctx = ctx.with_wcs(wcs);
    }
    let mut prefix = Recipe::new(
        format!("{recipe_id}:stretch-measure"),
        base_master_ref,
        RecipeAuthor::Autopilot,
    );
    prefix.steps = steps.to_vec();
    let mut cache = render_cache();
    render(
        &prefix,
        base,
        registry()?,
        &mut cache,
        &ctx,
        RenderOptions::full()
            .at_level(level)
            .over_master(master.identity.as_str()),
    )
    .map(|output| output.image.as_ref().clone())
    .map_err(|e| format!("cannot measure the stretch over the draft's linear stack: {e}"))
}

/// Render the draft's linear prefix at `level`, so the stretch is measured
/// against the pixels it will actually see rather than the raw master.
///
/// A step whose own data preconditions this master does not meet — a background
/// lattice too sparse to fit a surface, say — is dropped from the draft and the
/// operation's own reason is recorded. The alternative would be a draft carrying
/// a step that fails the first time the editor renders it. The loop terminates
/// because every pass either returns or removes one step.
#[allow(clippy::type_complexity)]
fn measure_linear_prefix(
    master: &LoadedMaster,
    level: u32,
    recipe_id: &str,
    base_master_ref: &str,
    mut steps: Vec<RecipeStep>,
    notes: &mut Vec<Value>,
    sources: Option<&Arc<dyn MasterSource>>,
) -> Result<(OpImage, Vec<RecipeStep>, Vec<Option<Value>>), String> {
    let base = master
        .pyramid
        .level(level)
        .ok_or_else(|| format!("resolution level {level} is out of range while drafting"))?;
    let ops = registry()?;
    let mut ctx = OpContext::new().at_level(level);
    if let Some(sources) = sources {
        ctx = ctx.with_sources(Arc::clone(sources));
    }
    if let Some(wcs) = base.wcs() {
        ctx = ctx.with_wcs(wcs);
    }

    loop {
        if steps.is_empty() {
            return Ok((base.as_ref().clone(), steps, Vec::new()));
        }
        let mut prefix = Recipe::new(
            format!("{recipe_id}:draft-measure"),
            base_master_ref,
            RecipeAuthor::Autopilot,
        );
        prefix.steps = steps.clone();
        let outcome = {
            let mut cache = render_cache();
            render(
                &prefix,
                base,
                ops,
                &mut cache,
                &ctx,
                RenderOptions::full()
                    .at_level(level)
                    .over_master(master.identity.as_str()),
            )
        };
        match outcome {
            Ok(output) => {
                let measured = output
                    .report
                    .steps
                    .iter()
                    .map(|s| s.measurement.clone())
                    .collect();
                return Ok((output.image.as_ref().clone(), steps, measured));
            }
            Err(RecipeError::Step { index, source }) => {
                if index >= steps.len() {
                    return Err(format!(
                        "the draft's step {index} failed and the draft holds {} step{}: {source}",
                        steps.len(),
                        if steps.len() == 1 { "" } else { "s" }
                    ));
                }
                let removed = steps.remove(index);
                notes.push(json!({
                    "opId": removed.op_id,
                    "outcome": "omitted",
                    "reason": format!("this master's own data does not support it: {source}"),
                }));
            }
            Err(other) => return Err(format!("cannot measure the draft's linear stack: {other}")),
        }
    }
}
