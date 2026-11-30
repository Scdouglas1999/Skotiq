//! Recipes saved by an earlier build render the pixels they rendered then.
//!
//! `test_fixtures/darkroom_ops/base_recipes.json` holds recipes as the engine
//! wrote them (every operation at its defaults and with explicit parameters, a
//! pinned color balance, a channel combination with pinned fits and flattening
//! surfaces). Each is read back from the file, validated and rendered, and the
//! pixels are held to `base_renders.json`. A saved recipe keeps every parameter
//! name and value, so a change to how an operation reads its parameters that
//! moves a default or a key fails here.
//!
//! `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_imaging saved_recipes` rewrites
//! both files from the current build; that is only right for a deliberate change.
//!
//! Linux only, like `tests/output_pins.rs`: resampling and the stretch call the
//! system `exp`/`pow`/`sin`, whose last bits differ in other platforms' libraries.

#![cfg(target_os = "linux")]

use std::sync::Arc;

use serde_json::{json, Map, Value};

use super::composite::test_scene::{mono, pyramid, render_master, similarity, stars};
use super::composite::{overlap_rect, Affine2, PyramidSources};
use super::testkit::synthetic_star_field;
use super::*;

const RECIPES: &str = "darkroom_ops/base_recipes.json";
const RENDERS: &str = "darkroom_ops/base_renders.json";

const COMBINE_W: u32 = 320;
const COMBINE_H: u32 = 240;

fn fnv(bytes: impl IntoIterator<Item = u8>) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in bytes {
        h ^= b as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h
}

fn digest(image: &OpImage) -> Value {
    json!({
        "width": image.width(),
        "height": image.height(),
        "channels": image.channels(),
        "pixels": format!(
            "{:016x}",
            fnv(image.data().iter().flat_map(|v| v.to_le_bytes()))
        ),
    })
}

/// The LRGB masters a channel combination reads: L is the base, R, G and B
/// each sit on their own geometry and pedestal.
fn combine_scene() -> (OpImage, Arc<PyramidSources>, Value) {
    let field = stars(COMBINE_W, COMBINE_H, 260, 11);
    let l = render_master(
        COMBINE_W,
        COMBINE_H,
        &field,
        [0.9, 0.9, 0.9],
        &Affine2::IDENTITY,
        5500.0,
        6.0,
        1,
    );
    let maps = [
        (
            "red",
            "R",
            similarity(0.6, 12.4, 5.1, COMBINE_W, COMBINE_H),
            [1.0, 0.0, 0.0],
            2500.0,
        ),
        (
            "green",
            "G",
            similarity(-0.3, 2.2, 4.3, COMBINE_W, COMBINE_H),
            [0.0, 1.0, 0.0],
            2300.0,
        ),
        (
            "blue",
            "B",
            similarity(0.2, 10.0, -6.4, COMBINE_W, COMBINE_H),
            [0.0, 0.0, 1.0],
            4000.0,
        ),
    ];
    let mut sources = PyramidSources::new();
    let mut inputs = vec![json!({
        "role": "luminance", "filter": "L", "path": "l.fits",
        "width": COMBINE_W, "height": COMBINE_H, "reference": true,
    })];
    for (i, (role, filter, map, weights, pedestal)) in maps.iter().enumerate() {
        let plane = render_master(
            COMBINE_W,
            COMBINE_H,
            &field,
            *weights,
            map,
            *pedestal,
            6.0,
            10 + i as u64,
        );
        let path = format!("{}.fits", filter.to_lowercase());
        sources.insert(
            path.clone(),
            format!("id-{filter}"),
            pyramid(mono(COMBINE_W, COMBINE_H, plane, filter)),
        );
        inputs.push(json!({
            "role": role, "filter": filter, "path": path,
            "width": COMBINE_W, "height": COMBINE_H, "transform": map.m.to_vec(),
        }));
    }
    let crop = overlap_rect(
        COMBINE_W,
        COMBINE_H,
        &maps
            .iter()
            .map(|m| (m.2, COMBINE_W, COMBINE_H))
            .collect::<Vec<_>>(),
        4.0,
        8,
    )
    .expect("overlap");
    let params = json!({
        "palette": "lrgb",
        "inputs": inputs,
        "crop": {"x": crop.x, "y": crop.y, "width": crop.width, "height": crop.height},
        "flatten": {},
    });
    (
        mono(COMBINE_W, COMBINE_H, l, "L"),
        Arc::new(sources),
        params,
    )
}

/// A field of scattered stars over a sky ramp, with `channels` channels.
fn sparse_field(channels: u32, seed: u64) -> OpImage {
    let (w, h) = (COMBINE_W, COMBINE_H);
    let field = stars(w, h, 60, seed);
    let weights = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]];
    let planes: Vec<Vec<f32>> = (0..channels as usize)
        .map(|c| {
            let weight = if channels == 1 {
                [0.9, 0.9, 0.9]
            } else {
                weights[c]
            };
            render_master(
                w,
                h,
                &field,
                weight,
                &Affine2::IDENTITY,
                2000.0 + 300.0 * c as f64,
                6.0,
                seed + c as u64,
            )
        })
        .collect();
    let mut data = Vec::with_capacity((w * h * channels) as usize);
    for (index, _) in planes[0].iter().enumerate() {
        let (x, y) = ((index as u32 % w) as f32, (index as u32 / w) as f32);
        for plane in &planes {
            data.push(plane[index] + 0.8 * x + 0.4 * y);
        }
    }
    let image = mono(w, h, vec![0.0; (w * h) as usize], "L");
    OpImage::new(w, h, channels, data, image.header().clone()).expect("valid image")
}

/// The base image and context a saved recipe renders over.
fn scene(name: &str) -> (Arc<OpImage>, OpContext) {
    match name {
        "mono" => (Arc::new(sparse_field(1, 41)), OpContext::new()),
        "color" => (Arc::new(sparse_field(3, 42)), OpContext::new()),
        "color_wide" => (
            Arc::new(synthetic_star_field(400, 300, 3, 43)),
            OpContext::new(),
        ),
        "lrgb" => {
            let (base, sources, _) = combine_scene();
            (
                Arc::new(base),
                OpContext::new().with_sources(sources as Arc<dyn MasterSource>),
            )
        }
        other => panic!("unknown scene {other}"),
    }
}

fn recipe(id: &str, steps: Vec<RecipeStep>) -> Value {
    let mut recipe = Recipe::new(id, "/fixture/master.fits", RecipeAuthor::User);
    recipe.steps = steps;
    serde_json::to_value(&recipe).expect("encodes")
}

fn step(id: &str, params: Value) -> RecipeStep {
    RecipeStep::new(id, 1).with_params(params)
}

/// The channel combination with the fits one full-resolution render measured
/// written into the step, as a draft pins them, and pinned flattening surfaces.
fn pinned_combine() -> Value {
    let (base, sources, mut params) = combine_scene();
    let ctx = OpContext::new().with_sources(sources as Arc<dyn MasterSource>);
    let applied = ops::channel_combine::ChannelCombineV1
        .apply_measured(&base, &params, &ctx)
        .expect("combines");
    let measured = applied.measurement.expect("measures");
    params["fits"] = measured["fits"].clone();
    params["flatten"] = json!({
        "throughput": {
            "red": {"degree": 1, "coefficients": [1.02, 0.01, -0.015]},
            "green": {"degree": 0, "coefficients": [0.98]},
            "blue": {"degree": 2, "coefficients": [1.0, 0.0, 0.01, -0.02, 0.0, 0.005]},
        },
        "background": {
            "luminance": {"degree": 0, "coefficients": [12.0]},
            "red": {"degree": 1, "coefficients": [8.0, 3.0, -2.0]},
            "green": {"degree": 0, "coefficients": [-4.0]},
            "blue": {"degree": 1, "coefficients": [5.0, -1.0, 2.5]},
        },
        "chromaBox": measured["flatten"]["chromaBox"].clone(),
    });
    params
}

/// Every saved recipe, keyed by name: the scene it renders over and the
/// recipe as the engine wrote it.
fn saved_recipes() -> Value {
    let points = json!({"blackPoint": 700.0, "whitePoint": 9000.0});
    let mut stretch_luminance = points.clone();
    stretch_luminance["colorMode"] = json!("luminance");
    json!({
        "mono_defaults": {"scene": "mono", "recipe": recipe("mono_defaults", vec![
            step("crop", json!({"x": 4, "y": 4, "width": 310, "height": 230})),
            step("background_extract", json!({})),
            step("denoise", json!({})),
            step("star_reduce", json!({})),
            step("stretch", points.clone()),
            step("curves", json!({})),
        ])},
        "mono_explicit": {"scene": "mono", "recipe": recipe("mono_explicit", vec![
            step("crop", json!({"width": 300, "height": 220})),
            step("background_extract", json!({"sampleSpacing": 16.0, "exclusionPercentile": 0.8, "modelOrder": 3})),
            step("denoise", json!({"scaleCount": 2, "thresholdSigma": 2.0, "strength": 0.35, "chromaStrength": 0.0})),
            step("star_reduce", json!({"amount": 0.3, "maskThresholdSigma": 4.0, "maskDilatePx": 1.5})),
            step("stretch", json!({"blackPoint": 650.0, "whitePoint": 8000.0, "d": 5.0, "b": 1.0, "symmetryPoint": 0.05})),
            step("curves", json!({"mode": "luminance", "x": [0.0, 0.4, 1.0], "y": [0.0, 0.5, 1.0]})),
        ])},
        "color_defaults": {"scene": "color", "recipe": recipe("color_defaults", vec![
            step("background_extract", json!({})),
            step("color_calibrate", json!({"channelScale": [0.9, 1.0, 1.2]})),
            step("chroma_denoise", json!({})),
            step("scnr", json!({})),
            step("denoise", json!({})),
            step("stretch", points),
            step("saturation", json!({})),
            step("curves", json!({})),
        ])},
        "color_explicit": {"scene": "color", "recipe": recipe("color_explicit", vec![
            step("color_calibrate", json!({"channelScale": [0.8, 1.0, 1.25], "channelOffset": [12.0, 0.0, -9.5]})),
            step("chroma_denoise", json!({"smoothingPx": 3.0, "protection": 4.0, "amount": 0.5})),
            step("scnr", json!({"amount": 0.8, "neutral": "maximum", "preserveLightness": false})),
            step("denoise", json!({"scaleCount": 3, "chromaStrength": 0.25})),
            step("stretch", stretch_luminance),
            step("saturation", json!({"amount": 0.4, "protection": 0.3})),
        ])},
        "color_average_star": {"scene": "color_wide", "recipe": recipe("color_average_star", vec![
            step("color_calibrate", json!({"whiteReference": "averageStar", "neutralizeBackground": true})),
        ])},
        "combine_pinned": {"scene": "lrgb", "recipe": recipe("combine_pinned", vec![
            step("channel_combine", pinned_combine()),
            step("stretch", json!({"blackPoint": 1000.0, "whitePoint": 30000.0, "colorMode": "luminance"})),
        ])},
    })
}

#[test]
fn saved_recipes_render_the_pixels_they_rendered_when_saved() {
    if skotiq_wire_fixtures::writing_fixtures() {
        skotiq_wire_fixtures::pin_json(RECIPES, &saved_recipes(), "");
    }
    let saved: Map<String, Value> = skotiq_wire_fixtures::fixture_json(RECIPES);
    assert!(!saved.is_empty());
    let registry = OpRegistry::builtin().expect("registry");
    let mut renders = Map::new();
    for (name, entry) in saved {
        let recipe = Recipe::from_json(&entry["recipe"].to_string())
            .unwrap_or_else(|e| panic!("{name}: {e}"));
        let (base, ctx) = scene(entry["scene"].as_str().expect("scene"));
        let mut cache = RenderCache::disabled();
        let output = render(
            &recipe,
            &base,
            &registry,
            &mut cache,
            &ctx,
            RenderOptions::full(),
        )
        .unwrap_or_else(|e| panic!("{name}: {e}"));
        for report in &output.report.steps {
            assert_eq!(
                report.outcome,
                StepOutcome::Applied,
                "{name}: step {} ({})",
                report.index,
                report.op_id
            );
        }
        renders.insert(name, digest(&output.image));
    }
    skotiq_wire_fixtures::pin_json(
        RENDERS,
        &Value::Object(renders),
        "a recipe saved by an earlier build renders different pixels; saved recipes must replay unchanged",
    );
}
