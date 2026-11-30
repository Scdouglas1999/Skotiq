//! The Darkroom FFI entry points.

use crate::json_call::{self, JsonCallError};
use serde_json::{json, Value};

use skotiq_imaging::recipe::ops::crop::{crop_fit, CropRect, CropV1};
use skotiq_imaging::recipe::{
    DarkroomOp, OpRegistry, Recipe, RenderOptions, RenderReport, RECIPE_SCHEMA_VERSION,
};

use crate::darkroom::args::{
    report_json, DarkroomCancelArgs, DarkroomCancelResult, DarkroomContextArgs, DarkroomExportArgs,
    DarkroomRegistryArgs,
};
use crate::darkroom::export::run_export;
use crate::darkroom::render::{
    build_context, encode_preview, level_json, load_pyramid, parse_recipe, resolve_level,
    run_render, MasterSource, PreviewEncoding,
};
use crate::darkroom::schema::{draft_for_master, ops_json};
use crate::darkroom::state::{
    registry, render_cache, BASE_CACHE_CAPACITY_BYTES, RENDERS, RENDER_CACHE_CAPACITY_BYTES,
};

/// A rendered preview in the shape the viewer already takes.
///
/// `rgba` is row-major RGBA8, four bytes per pixel — the same buffer
/// `AstroImageViewer` decodes for a captured frame, so the editor shows a render
/// through the existing display path rather than a second one.
#[derive(Debug, Clone)]
pub struct DarkroomPreview {
    /// Width of the rendered level in pixels.
    pub width: u32,
    /// Height of the rendered level in pixels.
    pub height: u32,
    /// Whether the render carried colour channels.
    pub is_color: bool,
    /// Row-major RGBA8 samples, four bytes per pixel.
    pub rgba: Vec<u8>,
    /// JSON: the render report (every step and its outcome, including the reason
    /// a step was skipped), the pyramid level and its scale, the encoding that
    /// was applied, and the cache's accounting.
    pub report_json: String,
}

/// The work behind the bridge's `api_darkroom_validate`, which describes the request
/// and the reply.
pub fn darkroom_validate(
    recipe_json: String,
    context_json: String,
) -> Result<String, JsonCallError> {
    let context: DarkroomContextArgs = serde_json::from_str(&context_json)
        .map_err(|e| JsonCallError::Args(format!("invalid darkroom context: {e}")))?;
    let recipe = parse_recipe(&recipe_json)?;
    let registry = registry()?;

    let verdict = skotiq_imaging::recipe::validate(&recipe, registry);
    let mut steps = Vec::with_capacity(recipe.steps.len());
    for (index, step) in recipe.steps.iter().enumerate() {
        let mut entry = json!({
            "index": index,
            "opId": step.op_id,
            "opVersion": step.op_version,
            "enabled": step.enabled,
        });
        match registry.get(&step.op_id, step.op_version) {
            None => {
                entry["registered"] = json!(false);
                entry["valid"] = json!(false);
                entry["error"] = json!(format!(
                    "no operation registered as {}@{}",
                    step.op_id, step.op_version
                ));
                if let Some(latest) = registry.latest_version(&step.op_id) {
                    entry["latestVersion"] = json!(latest);
                }
            }
            Some(op) => {
                entry["registered"] = json!(true);
                entry["stage"] = json!(op.stage().as_wire());
                match op.validate_params(&step.params) {
                    Ok(()) => {
                        entry["valid"] = json!(true);
                    }
                    Err(error) => {
                        entry["valid"] = json!(false);
                        entry["error"] = json!(error.to_string());
                    }
                }
            }
        }
        steps.push(entry);
    }

    let mut reply = json!({
        "ok": verdict.is_ok(),
        "error": verdict.err().map(|e| e.to_string()),
        "recipeId": recipe.id,
        "baseMasterRef": recipe.base_master_ref,
        "schemaVersion": RECIPE_SCHEMA_VERSION,
        "steps": steps,
        "geometryChecked": false,
        "findings": Vec::<Value>::new(),
    });

    if let Some(source) = MasterSource::of(&context.master_path, context.live_stack_key.as_deref())
    {
        let has_live_stack = matches!(source, MasterSource::LiveStack(_));
        let token = RENDERS.register("")?;
        let master = load_pyramid(&source, &token)?;
        let base = master.pyramid.base();
        reply["base"] = json!({
            "path": if has_live_stack {
                context.live_stack_key.clone().unwrap_or_default()
            } else {
                context.master_path.clone()
            },
            "width": base.width(),
            "height": base.height(),
            "channels": base.channels(),
            "hasWcs": base.wcs().is_some(),
            "levelCount": master.pyramid.level_count(),
        });
        reply["geometryChecked"] = json!(true);
        reply["findings"] = json!(geometry_findings(
            &recipe,
            registry,
            base.width(),
            base.height()
        ));
    }

    json_call::encode(&reply)
}

/// Every step whose rectangle does not fit the pixels it would be replayed over.
///
/// The working geometry starts at the base master's full resolution and follows
/// the render: every enabled step hands on the size its operation says it
/// produces, and each crop is measured against what the steps above it left. A
/// disabled step is not applied and neither changes the geometry nor earns a
/// finding — it is not part of this render, and enabling it is what puts it
/// back on the path.
///
/// A step whose parameters do not parse is already reported as invalid by the
/// per-step pass; there is no rectangle to measure, so it contributes nothing
/// here and leaves the geometry untouched, which is the same thing a failed
/// render would do.
fn geometry_findings(
    recipe: &Recipe,
    registry: &OpRegistry,
    base_width: u32,
    base_height: u32,
) -> Vec<Value> {
    let mut findings = Vec::new();
    let (mut width, mut height) = (base_width, base_height);
    for (index, step) in recipe.steps.iter().enumerate() {
        if !step.enabled {
            continue;
        }
        let Some(op) = registry.get(&step.op_id, step.op_version) else {
            continue;
        };
        if step.op_id != CropV1.id() || step.op_version != CropV1.version() {
            if let Some((w, h)) = op.output_size(&step.params, width, height) {
                width = w;
                height = h;
            }
            continue;
        }
        let Ok(fit) = crop_fit(&step.params, width, height) else {
            continue;
        };
        if fit.origin_outside() || fit.clamped() {
            findings.push(json!({
                "index": index,
                "opId": step.op_id,
                "opVersion": step.op_version,
                "kind": if fit.origin_outside() { "cropOriginOutsideImage" } else { "cropDoesNotFit" },
                "message": fit.statement(),
                "imageWidth": fit.image_width,
                "imageHeight": fit.image_height,
                "requested": rect_json(&fit.recipe_rect),
                "applied": rect_json(&fit.applied),
            }));
        }
        if fit.origin_outside() {
            // The render fails typed at this step, so nothing below it runs and
            // there is no geometry to carry on with.
            break;
        }
        width = fit.applied.width;
        height = fit.applied.height;
    }
    findings
}

/// One rectangle as wire JSON.
fn rect_json(rect: &CropRect) -> Value {
    json!({
        "x": rect.x,
        "y": rect.y,
        "width": rect.width,
        "height": rect.height,
    })
}

/// The work behind the bridge's `api_darkroom_render_preview`, which describes the request
/// and the reply.
pub fn darkroom_render_preview(
    recipe_json: String,
    context_json: String,
) -> Result<DarkroomPreview, String> {
    let context: DarkroomContextArgs = serde_json::from_str(&context_json)
        .map_err(|e| format!("invalid darkroom context: {e}"))?;
    let encoding = PreviewEncoding::parse(&context.encoding)?;
    let recipe = parse_recipe(&recipe_json)?;

    let token = RENDERS.register(&context.render_id)?;
    let master = load_pyramid(
        &MasterSource::required(&context.master_path, context.live_stack_key.as_deref())?,
        &token,
    )?;
    let level = resolve_level(&master.pyramid, context.level, context.max_dimension)?;
    let base = master
        .pyramid
        .level(level)
        .ok_or_else(|| format!("resolution level {level} is out of range for this master"))?
        .clone();

    let (ctx, catalog_stars) =
        build_context(&recipe, &base, level, &token, &context.catalog_stars)?;
    let mut options = RenderOptions::full()
        .at_level(level)
        .over_master(master.identity.as_str());
    if let Some(stop_after) = context.stop_after {
        options = options.stopping_after(stop_after);
    }

    let output = run_render(&recipe, &base, &ctx, options, &token)?;
    let encoded = encode_preview(&output, encoding, &ctx, &token, context.measure_only)?;

    let cache_state = {
        let cache = render_cache();
        json!({
            "entries": cache.len(),
            "usedBytes": cache.used_bytes(),
            "capacityBytes": cache.capacity_bytes(),
        })
    };

    let report = json!({
        "recipeId": recipe.id,
        "baseMasterRef": recipe.base_master_ref,
        "masterPath": context.master_path,
        "renderId": token.id(),
        "cancellable": !token.id().is_empty(),
        "stopAfter": context.stop_after,
        "catalogStars": catalog_stars,
        "level": level_json(&master.pyramid, level, &base),
        "encoding": encoded.description,
        "report": preview_report_json(&output.report, &recipe)?,
        "cache": cache_state,
    });

    Ok(DarkroomPreview {
        width: encoded.width,
        height: encoded.height,
        is_color: encoded.is_color,
        rgba: encoded.rgba,
        report_json: serde_json::to_string(&report)
            .map_err(|e| format!("failed to encode result: {e}"))?,
    })
}

/// The render report of a preview. A step whose operation measured something it
/// can replay also carries `pinnedParams`: its parameters with that measurement
/// written in, which a draft stores so every later render replays it.
fn preview_report_json(report: &RenderReport, recipe: &Recipe) -> Result<Value, String> {
    let registry = registry()?;
    let mut value = report_json(report);
    let Some(entries) = value["steps"].as_array_mut() else {
        return Ok(value);
    };
    for (entry, step) in entries.iter_mut().zip(&report.steps) {
        let Some(measured) = &step.measurement else {
            continue;
        };
        let (Some(op), Some(recipe_step)) = (
            registry.get(&step.op_id, step.op_version),
            recipe.steps.get(step.index),
        ) else {
            continue;
        };
        if let Some(pinned) = op.pinned(&recipe_step.params, measured) {
            entry["pinnedParams"] = pinned;
        }
    }
    Ok(value)
}

/// The work behind the bridge's `api_darkroom_render_export`, which describes the request
/// and the reply.
pub fn darkroom_render_export(
    recipe_json: String,
    args_json: String,
) -> Result<String, JsonCallError> {
    let args: DarkroomExportArgs = serde_json::from_str(&args_json)
        .map_err(|e| JsonCallError::Args(format!("invalid darkroom export: {e}")))?;
    let result = run_export(&recipe_json, args)?;
    json_call::encode(&result)
}

/// The work behind the bridge's `api_darkroom_registry`, which describes the request
/// and the reply.
pub fn darkroom_registry(args_json: String) -> Result<String, JsonCallError> {
    let args: DarkroomRegistryArgs = serde_json::from_str(&args_json)
        .map_err(|e| JsonCallError::Args(format!("invalid darkroom registry: {e}")))?;
    let registry = registry()?;

    let mut reply = json!({
        "schemaVersion": RECIPE_SCHEMA_VERSION,
        "ops": ops_json()?,
        "channelMixes": super::schema::channel_mixes_json(),
        "registered": registry
            .keys()
            .iter()
            .map(|(id, version)| json!({"id": id, "version": version}))
            .collect::<Vec<Value>>(),
        "cacheBudget": {
            "renderBytes": RENDER_CACHE_CAPACITY_BYTES,
            "baseMasterBytes": BASE_CACHE_CAPACITY_BYTES,
        },
    });

    if let Some(composite) = &args.composite {
        match super::composite::plan(composite)? {
            super::composite::CompositeOutcome::NotCombined(report) => {
                reply["composite"] = report;
            }
            super::composite::CompositeOutcome::Planned(planned) => {
                let planned = *planned;
                let base_master_ref = if args.base_master_ref.trim().is_empty() {
                    planned.reference_path.clone()
                } else {
                    args.base_master_ref.clone()
                };
                reply["draft"] = super::schema::draft_for_composite(
                    &planned.reference,
                    &args.recipe_id,
                    &base_master_ref,
                    super::schema::CompositePrefix {
                        step: planned.step,
                        sources: planned.sources,
                    },
                )?;
                reply["base"] = level_json(
                    &planned.reference.pyramid,
                    0,
                    planned.reference.pyramid.base(),
                );
                reply["masterPath"] = json!(planned.reference_path);
                reply["composite"] = planned.report;
            }
        }
        return json_call::encode(&reply);
    }

    if let Some(source) = MasterSource::of(&args.master_path, args.live_stack_key.as_deref()) {
        let has_live_stack = matches!(source, MasterSource::LiveStack(_));
        let token = RENDERS.register("")?;
        let master = load_pyramid(&source, &token)?;
        let base_master_ref = if args.base_master_ref.trim().is_empty() {
            if has_live_stack {
                format!(
                    "livestack:{}",
                    args.live_stack_key.as_deref().unwrap_or("active").trim()
                )
            } else {
                args.master_path.clone()
            }
        } else {
            args.base_master_ref.clone()
        };
        reply["draft"] = draft_for_master(&master, &args.recipe_id, &base_master_ref)?;
        reply["base"] = level_json(&master.pyramid, 0, master.pyramid.base());
    }

    json_call::encode(&reply)
}

/// The work behind the bridge's `api_darkroom_cancel`, which describes the request
/// and the reply.
pub fn darkroom_cancel(args_json: String) -> Result<String, JsonCallError> {
    let args: DarkroomCancelArgs = json_call::decode("cancel", &args_json)?;
    let id = args.render_id.trim();
    if id.is_empty() {
        return Err(JsonCallError::Args("renderId is required".to_string()));
    }
    let (op, outcome) = RENDERS.apply(&args.op, id)?;
    let result = DarkroomCancelResult {
        render_id: id.to_string(),
        op: op.to_string(),
        running: outcome.running,
        cancel_requested: outcome.cancel_requested,
    };
    json_call::encode(&result)
}
