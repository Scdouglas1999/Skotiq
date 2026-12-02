//! A color sensor's lights through every master path: calibrated in the
//! mosaic, demosaiced, then registered and integrated into a color master.

use crate::finishing::combine::drizzle_integrate;
use crate::post_session::entrypoints::{integrate_session, master_accumulate, master_build};
use skotiq_imaging::{read_image, write_fits, BayerColor, ColorFilterArray, FitsHeader, ImageData};
use std::path::{Path, PathBuf};

const SIZE: usize = 192;
/// The scene's sky in R, G, B and the color of its stars.
const SKY: [f64; 3] = [200.0, 400.0, 300.0];
const STAR: [f64; 3] = [1.0, 0.7, 0.4];
/// The dark's level, also in every light.
const DARK: f64 = 100.0;
const XTRANS: &str = "GGRGGBGGBGGRBRGRBGGGBGGRGGRGGBRBGBRG";
const DITHERS: [(f64, f64); 6] = [
    (0.0, 0.0),
    (3.0, -1.0),
    (-2.4, 1.7),
    (1.3, 2.6),
    (-3.0, -2.0),
    (2.2, 0.4),
];

fn unit(state: &mut u64) -> f64 {
    *state = state
        .wrapping_mul(6_364_136_223_846_793_005)
        .wrapping_add(1_442_695_040_888_963_407);
    ((*state >> 33) as f64) / ((1u64 << 31) as f64)
}

fn stars() -> Vec<(f64, f64, f64)> {
    let mut state = 42;
    (0..36)
        .map(|_| {
            let x = 12.0 + unit(&mut state) * (SIZE as f64 - 24.0);
            let y = 12.0 + unit(&mut state) * (SIZE as f64 - 24.0);
            (x, y, 3_000.0 + unit(&mut state) * 12_000.0)
        })
        .collect()
}

fn channel(color: BayerColor) -> usize {
    match color {
        BayerColor::Red => 0,
        BayerColor::Green => 1,
        BayerColor::Blue => 2,
    }
}

fn hot(x: usize, y: usize) -> bool {
    (x * 7 + y * 13).is_multiple_of(997)
}

fn write_u16(path: &Path, samples: &[f64], kind: &str, bayerpat: Option<&str>) {
    let data: Vec<u16> = samples
        .iter()
        .map(|v| v.round().clamp(0.0, 65535.0) as u16)
        .collect();
    let mut h = FitsHeader::new();
    h.set_string("IMAGETYP", kind);
    h.set_float("EXPTIME", 60.0);
    if let Some(letters) = bayerpat {
        h.set_string("BAYERPAT", letters);
    }
    let image = ImageData::from_u16(SIZE as u32, SIZE as u32, 1, &data);
    write_fits(path, &image, &h).expect("write synthetic frame");
}

/// A night of a color sensor: six dithered mosaics of the scene and the dark
/// that calibrates them.
struct Night {
    _dir: tempfile::TempDir,
    root: PathBuf,
    lights: Vec<String>,
    dark: String,
}

fn night(letters: &str) -> Night {
    let cfa = ColorFilterArray::parse(letters).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().to_path_buf();
    let stars = stars();
    let mut lights = Vec::new();
    for (i, &(dx, dy)) in DITHERS.iter().enumerate() {
        let mut state = 100 + i as u64;
        let mut px = vec![0.0; SIZE * SIZE];
        for y in 0..SIZE {
            for x in 0..SIZE {
                let c = channel(cfa.color_at(x, y));
                let mut v = SKY[c] + DARK + (unit(&mut state) - 0.5) * 20.0;
                if hot(x, y) {
                    v += 3000.0;
                }
                for &(sx, sy, peak) in &stars {
                    let d2 = (x as f64 - sx - dx).powi(2) + (y as f64 - sy - dy).powi(2);
                    if d2 < 100.0 {
                        v += peak * STAR[c] * (-d2 / (2.0 * 1.8 * 1.8)).exp();
                    }
                }
                px[y * SIZE + x] = v;
            }
        }
        let path = root.join(format!("light{i}.fits"));
        write_u16(&path, &px, "LIGHT", Some(letters));
        lights.push(path.to_string_lossy().to_string());
    }
    let dark_px: Vec<f64> = (0..SIZE * SIZE)
        .map(|i| DARK + if hot(i % SIZE, i / SIZE) { 3000.0 } else { 0.0 })
        .collect();
    let dark = root.join("dark.fits");
    write_u16(&dark, &dark_px, "MASTER_DARK", Some(letters));
    Night {
        _dir: dir,
        root,
        lights,
        dark: dark.to_string_lossy().to_string(),
    }
}

fn align() -> serde_json::Value {
    serde_json::json!({"model": "similarity", "resampler": "bilinear"})
}

/// The master is a three-channel frame with no CFA card whose sky and stars
/// have the scene's colors: the sky within 1%, the stars within
/// `star_tolerance` (VNG moves a Bayer star's blue by about 8%; the X-Trans
/// method keeps it).
fn assert_color_master(path: &Path, what: &str, star_tolerance: f64) {
    let read = read_image(path).unwrap();
    assert_eq!(read.image.channels, 3, "{what}: a color master");
    assert_eq!(read.header.get_string("BAYERPAT"), None, "{what}");
    let (w, h) = (read.image.width as usize, read.image.height as usize);
    let s = read.image.samples_f64();
    let mut sky = [0.0; 3];
    let mut star = [0.0; 3];
    for ch in 0..3 {
        let mut v: Vec<f64> = (0..w * h).map(|i| s[i * 3 + ch]).collect();
        v.sort_by(f64::total_cmp);
        sky[ch] = v[v.len() / 2];
        let mut sum = 0.0;
        for (sx, sy, _) in stars() {
            for y in (sy as usize - 5)..=(sy as usize + 5) {
                for x in (sx as usize - 5)..=(sx as usize + 5) {
                    if (x as f64 - sx).powi(2) + (y as f64 - sy).powi(2) <= 25.0 {
                        sum += s[(y * w + x) * 3 + ch] - sky[ch];
                    }
                }
            }
        }
        star[ch] = sum;
    }
    for (label, got, want, tolerance) in [
        ("sky R:G", sky[0] / sky[1], SKY[0] / SKY[1], 0.01),
        ("sky B:G", sky[2] / sky[1], SKY[2] / SKY[1], 0.01),
        (
            "star R:G",
            star[0] / star[1],
            STAR[0] / STAR[1],
            star_tolerance,
        ),
        (
            "star B:G",
            star[2] / star[1],
            STAR[2] / STAR[1],
            star_tolerance,
        ),
    ] {
        assert!(
            (got / want - 1.0).abs() < tolerance,
            "{what}: {label} {got:.3}, the scene's is {want:.3}"
        );
    }
}

fn integrates_in_color(letters: &str, star_tolerance: f64) {
    let night = night(letters);
    let calibration = serde_json::json!({"dark": night.dark});
    // Normalization is off: the accumulating master normalizes onto its
    // reference companion, an uncalibrated light whose sky carries the dark.
    let settings = serde_json::json!({"align": align(), "weighting": {"enabled": true},
        "normalization": {"enabled": false}});

    let single = night.root.join("single.fits");
    let reply = integrate_session(
        serde_json::json!({"runId": "", "lightPaths": night.lights, "reference": night.lights[0],
            "exposuresSec": vec![60.0; night.lights.len()], "calibration": calibration,
            "settings": settings, "output": {"masterFitsPath": single}})
        .to_string(),
    )
    .expect("single night");
    assert_color_master(&single, "single night", star_tolerance);

    // Drizzle without Bayer drizzle, over the night's registration.
    let reply: serde_json::Value = serde_json::from_str(&reply).unwrap();
    let frames: Vec<_> = reply["perFrameStats"]
        .as_array()
        .unwrap()
        .iter()
        .zip(&night.lights)
        .map(
            |(f, p)| serde_json::json!({"fitsPath": p, "transform": f["transform"], "weight": 1.0}),
        )
        .collect();
    let drizzled = night.root.join("drizzle.fits");
    drizzle_integrate(
        serde_json::json!({"frames": frames, "refW": SIZE, "refH": SIZE,
            "config": {"scale": 1.0, "pixfrac": 1.0, "kernel": "square"}, "bayer": false,
            "calibration": calibration, "outputFits": drizzled})
        .to_string(),
    )
    .expect("drizzle");
    assert_color_master(&drizzled, "drizzle", star_tolerance);

    let built = night.root.join("build.fits");
    let group = |lights: &[String]| {
        let lights: Vec<_> = lights
            .iter()
            .map(|p| serde_json::json!({"path": p, "exposureSec": 60.0}))
            .collect();
        serde_json::json!({"label": "n", "calibration": calibration, "lights": lights})
    };
    master_build(
        serde_json::json!({"runId": "",
            "gridReference": {"path": night.lights[0], "calibration": calibration},
            "groups": [group(&night.lights[..3]), group(&night.lights[3..])],
            "filter": "OSC", "settings": settings, "masterFitsPath": built})
        .to_string(),
    )
    .expect("build");
    assert_color_master(&built, "build", star_tolerance);

    let sidecar = night.root.join("acc.skacc");
    let accumulated = night.root.join("acc.fits");
    for op in [
        serde_json::json!({"op": "create", "referencePath": night.lights[0], "sidecarPath": sidecar}),
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": night.lights,
            "exposuresSec": vec![60.0; night.lights.len()], "calibration": calibration,
            "settings": settings}),
        serde_json::json!({"op": "finalize", "sidecarPath": sidecar, "masterFitsPath": accumulated}),
    ] {
        master_accumulate(op.to_string()).expect("accumulate");
    }
    assert_color_master(&accumulated, "accumulating master", star_tolerance);
}

#[test]
fn a_bayer_night_integrates_into_a_color_master_on_every_path() {
    integrates_in_color("RGGB", 0.09);
}

#[test]
fn an_xtrans_night_integrates_into_a_color_master_on_every_path() {
    integrates_in_color(XTRANS, 0.03);
}

/// Normalization (on by default) keeps the stars' color on the single night
/// and the build: each channel's scale comes from its sub before registration
/// resampled it, and demosaicing correlates each channel's noise differently.
fn keeps_star_color_when_normalized(letters: &str, star_tolerance: f64) {
    let night = night(letters);
    let calibration = serde_json::json!({"dark": night.dark});
    let settings = serde_json::json!({"align": align(), "weighting": {"enabled": true}});

    let single = night.root.join("single.fits");
    integrate_session(
        serde_json::json!({"runId": "", "lightPaths": night.lights, "reference": night.lights[0],
            "exposuresSec": vec![60.0; night.lights.len()], "calibration": calibration,
            "settings": settings, "output": {"masterFitsPath": single}})
        .to_string(),
    )
    .expect("single night");
    assert_color_master(&single, "single night", star_tolerance);

    let built = night.root.join("build.fits");
    let lights: Vec<_> = night
        .lights
        .iter()
        .map(|p| serde_json::json!({"path": p, "exposureSec": 60.0}))
        .collect();
    master_build(
        serde_json::json!({"runId": "",
            "gridReference": {"path": night.lights[0], "calibration": calibration},
            "groups": [{"label": "n", "calibration": calibration, "lights": lights}],
            "filter": "OSC", "settings": settings, "masterFitsPath": built})
        .to_string(),
    )
    .expect("build");
    assert_color_master(&built, "build", star_tolerance);
}

#[test]
fn a_normalized_bayer_night_keeps_its_star_color() {
    keeps_star_color_when_normalized("RGGB", 0.09);
}

#[test]
fn a_normalized_xtrans_night_keeps_its_star_color() {
    keeps_star_color_when_normalized(XTRANS, 0.03);
}

/// An accumulating master that holds a mosaic (one made before its lights
/// were demosaiced) keeps folding mosaics rather than refusing them.
#[test]
fn an_accumulating_mosaic_master_keeps_folding_mosaics() {
    let night = night("RGGB");
    let reference = night.root.join("reference.fits");
    let read = read_image(Path::new(&night.lights[0])).unwrap();
    write_fits(&reference, &read.image, &FitsHeader::new()).unwrap();
    let sidecar = night.root.join("acc.skacc");
    let master = night.root.join("acc.fits");
    for op in [
        serde_json::json!({"op": "create", "referencePath": reference, "sidecarPath": sidecar}),
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": night.lights,
            "exposuresSec": vec![60.0; night.lights.len()],
            "calibration": {"dark": night.dark}, "settings": {"align": align()}}),
        serde_json::json!({"op": "finalize", "sidecarPath": sidecar, "masterFitsPath": master}),
    ] {
        master_accumulate(op.to_string()).expect("accumulate");
    }
    let read = read_image(&master).unwrap();
    assert_eq!(read.image.channels, 1);
}

/// A built master reads back as a frame does, channel-interleaved in 16-bit
/// ADU: Stack & Share stretches and saves it from that read.
#[test]
fn a_built_color_master_reads_back_in_adu() {
    let night = night("RGGB");
    let calibration = serde_json::json!({"dark": night.dark});
    let lights: Vec<_> = night
        .lights
        .iter()
        .map(|p| serde_json::json!({"path": p, "exposureSec": 60.0}))
        .collect();
    let built = night.root.join("build.fits");
    master_build(
        serde_json::json!({"runId": "",
            "gridReference": {"path": night.lights[0], "calibration": calibration},
            "groups": [{"label": "n", "calibration": calibration, "lights": lights}],
            "settings": {"align": align(), "weighting": {"enabled": true}},
            "rejection": "auto", "masterFitsPath": built})
        .to_string(),
    )
    .expect("build");
    let (image, _) = skotiq_imaging::read_frame(&built).unwrap();
    assert_eq!(image.channels, 3);
    let s = image.samples_f64();
    let pixels = (image.width * image.height) as usize;
    assert_eq!(s.len(), pixels * 3);
    for (ch, want) in SKY.iter().enumerate() {
        let mut v: Vec<f64> = (0..pixels).map(|i| s[i * 3 + ch]).collect();
        v.sort_by(f64::total_cmp);
        let sky = v[v.len() / 2];
        assert!(
            (sky / want - 1.0).abs() < 0.02,
            "channel {ch}: sky {sky:.1} ADU, the scene's is {want}"
        );
    }
}
