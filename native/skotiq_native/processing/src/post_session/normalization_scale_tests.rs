//! Normalization keeps a master's star flux: a sub's dispersion is measured
//! before registration resamples it, so the smoothing a resampler applies to
//! the noise of a shifted sub never reads as a gain.

use crate::post_session::entrypoints::{integrate_session, master_accumulate, master_build};
use skotiq_imaging::{read_image, write_fits, FitsHeader, ImageData};
use std::path::{Path, PathBuf};

const SIZE: usize = 160;
const SKY: f64 = 400.0;
const NOISE: f64 = 10.0;
/// Sub-pixel dithers: every sub but the reference is resampled between pixels.
const DITHERS: [(f64, f64); 6] = [
    (0.0, 0.0),
    (2.5, -1.5),
    (-1.5, 2.5),
    (1.4, 1.6),
    (-2.6, -0.5),
    (0.5, -2.4),
];

fn unit(state: &mut u64) -> f64 {
    *state = state
        .wrapping_mul(6_364_136_223_846_793_005)
        .wrapping_add(1_442_695_040_888_963_407);
    (((*state >> 11) as f64) + 0.5) / ((1u64 << 53) as f64)
}

fn gaussian(state: &mut u64) -> f64 {
    let (a, b) = (unit(state), unit(state));
    (-2.0 * a.ln()).sqrt() * (std::f64::consts::TAU * b).cos()
}

fn stars() -> Vec<(f64, f64, f64)> {
    let mut state = 7;
    (0..30)
        .map(|_| {
            let x = 14.0 + unit(&mut state) * (SIZE as f64 - 28.0);
            let y = 14.0 + unit(&mut state) * (SIZE as f64 - 28.0);
            (x, y, 2_000.0 + unit(&mut state) * 8_000.0)
        })
        .collect()
}

struct Night {
    _dir: tempfile::TempDir,
    root: PathBuf,
    lights: Vec<String>,
}

/// A mono night whose sky dispersion is its noise: equal subs, independent
/// noise, the same stars dithered by sub-pixel shifts.
fn night() -> Night {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().to_path_buf();
    let stars = stars();
    let lights = DITHERS
        .iter()
        .enumerate()
        .map(|(i, &(dx, dy))| {
            let mut state = 1_000 + i as u64;
            let px: Vec<u16> = (0..SIZE * SIZE)
                .map(|k| {
                    let (x, y) = ((k % SIZE) as f64, (k / SIZE) as f64);
                    let mut v = SKY + NOISE * gaussian(&mut state);
                    for &(sx, sy, peak) in &stars {
                        let d2 = (x - sx - dx).powi(2) + (y - sy - dy).powi(2);
                        if d2 < 100.0 {
                            v += peak * (-d2 / (2.0 * 1.6 * 1.6)).exp();
                        }
                    }
                    v.round().clamp(0.0, 65535.0) as u16
                })
                .collect();
            let mut h = FitsHeader::new();
            h.set_string("IMAGETYP", "LIGHT");
            h.set_float("EXPTIME", 60.0);
            let path = root.join(format!("light{i}.fits"));
            write_fits(
                &path,
                &ImageData::from_u16(SIZE as u32, SIZE as u32, 1, &px),
                &h,
            )
            .unwrap();
            path.to_string_lossy().to_string()
        })
        .collect();
    Night {
        _dir: dir,
        root,
        lights,
    }
}

/// Aperture flux of the scene's stars at their positions in light 0, over a
/// median sky.
fn star_flux(path: &Path) -> f64 {
    let image = read_image(path).unwrap().image;
    let s = image.samples_f64();
    let mut sorted: Vec<f64> = s.iter().copied().filter(|v| v.is_finite()).collect();
    sorted.sort_by(f64::total_cmp);
    let sky = sorted[sorted.len() / 2];
    let mut sum = 0.0;
    for (sx, sy, _) in stars() {
        for y in (sy as usize - 6)..=(sy as usize + 6) {
            for x in (sx as usize - 6)..=(sx as usize + 6) {
                if (x as f64 - sx).powi(2) + (y as f64 - sy).powi(2) <= 36.0 {
                    sum += s[y * SIZE + x] - sky;
                }
            }
        }
    }
    sum
}

fn masters_of(night: &Night, resampler: &str) -> Vec<(&'static str, PathBuf)> {
    let settings = serde_json::json!({"align": {"resampler": resampler}});
    let single = night.root.join(format!("single_{resampler}.fits"));
    integrate_session(
        serde_json::json!({"runId": "", "lightPaths": night.lights, "reference": night.lights[0],
            "exposuresSec": vec![60.0; night.lights.len()], "settings": settings,
            "output": {"masterFitsPath": single}})
        .to_string(),
    )
    .expect("single night");

    let built = night.root.join(format!("build_{resampler}.fits"));
    let lights: Vec<_> = night
        .lights
        .iter()
        .map(|p| serde_json::json!({"path": p, "exposureSec": 60.0}))
        .collect();
    master_build(
        serde_json::json!({"runId": "", "gridReference": {"path": night.lights[0]},
            "groups": [{"label": "n", "lights": lights}], "filter": "L",
            "settings": settings, "masterFitsPath": built})
        .to_string(),
    )
    .expect("build");

    let sidecar = night.root.join(format!("acc_{resampler}.skacc"));
    let accumulated = night.root.join(format!("acc_{resampler}.fits"));
    for op in [
        serde_json::json!({"op": "create", "referencePath": night.lights[0], "sidecarPath": sidecar}),
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": night.lights,
            "exposuresSec": vec![60.0; night.lights.len()], "settings": settings}),
        serde_json::json!({"op": "finalize", "sidecarPath": sidecar, "masterFitsPath": accumulated}),
    ] {
        master_accumulate(op.to_string()).expect("accumulate");
    }
    vec![
        ("single night", single),
        ("build", built),
        ("accumulating master", accumulated),
    ]
}

fn keeps_star_flux(resampler: &str) {
    let night = night();
    let light = star_flux(Path::new(&night.lights[0]));
    let off: Vec<String> = masters_of(&night, resampler)
        .into_iter()
        .map(|(what, master)| (what, star_flux(&master) / light))
        .filter(|(_, ratio)| (ratio - 1.0).abs() >= 0.03)
        .map(|(what, ratio)| format!("{what} {ratio:.3}x"))
        .collect();
    assert!(
        off.is_empty(),
        "{resampler}: master star flux against its lights': {}",
        off.join(", ")
    );
}

#[test]
fn a_normalized_master_keeps_its_lights_star_flux_with_lanczos3() {
    keeps_star_flux("lanczos3");
}

#[test]
fn a_normalized_master_keeps_its_lights_star_flux_with_bilinear() {
    keeps_star_flux("bilinear");
}

/// Subs of equal noise weigh alike: a sub's quality is measured before
/// registration resamples it, as PixInsight weights by the noise its
/// calibration measured, so the smoothing a resampler applies to a shifted
/// sub never reads as a better sub.
#[test]
fn subs_of_equal_noise_weigh_alike_however_far_they_are_resampled() {
    let night = night();
    let sidecar = night.root.join("weights.skacc");
    master_accumulate(
        serde_json::json!({"op": "create", "referencePath": night.lights[0], "sidecarPath": sidecar})
            .to_string(),
    )
    .expect("create");
    let reply = master_accumulate(
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": night.lights,
            "exposuresSec": vec![60.0; night.lights.len()]})
        .to_string(),
    )
    .expect("add");
    let reply: serde_json::Value = serde_json::from_str(&reply).unwrap();
    let weights: Vec<f64> = reply["frameWeights"]
        .as_array()
        .expect("frameWeights")
        .iter()
        .map(|w| w.as_f64().unwrap())
        .collect();
    let reference = weights[0];
    let ratios: Vec<String> = weights
        .iter()
        .map(|w| format!("{:.3}", w / reference))
        .collect();
    println!(
        "weights against the unshifted reference: {}",
        ratios.join(", ")
    );
    // The spread is each sub's own noise draw: the same weights come back
    // whichever sub is the reference.
    let (low, high) = weights
        .iter()
        .fold((f64::INFINITY, 0.0_f64), |(lo, hi), w| {
            (lo.min(*w), hi.max(*w))
        });
    assert!(
        high / low < 1.15,
        "weights against the unshifted reference: {}",
        ratios.join(", ")
    );
}
