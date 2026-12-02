//! An accumulating master's reference companion is the reference sub as its
//! folds see it: calibrated as every sub is (PixInsight's ImageCalibration
//! before StarAlignment and LocalNormalization), and in its own float scale,
//! never a display stretch.

use crate::post_session::entrypoints::{master_accumulate, master_build};
use skotiq_imaging::{read_image, write_fits, FitsHeader, ImageData};
use std::path::{Path, PathBuf};

const SIZE: usize = 160;
const SKY: f64 = 400.0;
const DARK: f64 = 500.0;
const NOISE: f64 = 10.0;
const DITHERS: [(f64, f64); 5] = [
    (0.0, 0.0),
    (2.0, -1.0),
    (-1.0, 2.0),
    (1.0, 1.0),
    (-2.0, 0.0),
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
    let mut state = 11;
    (0..30)
        .map(|_| {
            let x = 14.0 + unit(&mut state) * (SIZE as f64 - 28.0);
            let y = 14.0 + unit(&mut state) * (SIZE as f64 - 28.0);
            (x, y, 2_000.0 + unit(&mut state) * 8_000.0)
        })
        .collect()
}

/// A mono night: sky, stars dithered between subs, and the camera's dark
/// level under all of it. `float` writes the subs as 32-bit float FITS.
struct Night {
    _dir: tempfile::TempDir,
    root: PathBuf,
    lights: Vec<String>,
    dark: String,
}

fn night(dark_level: f64, float: bool) -> Night {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().to_path_buf();
    let stars = stars();
    let mut header = FitsHeader::new();
    header.set_string("IMAGETYP", "LIGHT");
    header.set_float("EXPTIME", 60.0);
    let lights = DITHERS
        .iter()
        .enumerate()
        .map(|(i, &(dx, dy))| {
            let mut state = 2_000 + i as u64;
            let px: Vec<f64> = (0..SIZE * SIZE)
                .map(|k| {
                    let (x, y) = ((k % SIZE) as f64, (k / SIZE) as f64);
                    let mut v = dark_level + SKY + NOISE * gaussian(&mut state);
                    for &(sx, sy, peak) in &stars {
                        let d2 = (x - sx - dx).powi(2) + (y - sy - dy).powi(2);
                        if d2 < 100.0 {
                            v += peak * (-d2 / (2.0 * 1.6 * 1.6)).exp();
                        }
                    }
                    v.round().clamp(0.0, 65535.0)
                })
                .collect();
            let image = if float {
                let data: Vec<f32> = px.iter().map(|v| *v as f32).collect();
                ImageData::from_f32(SIZE as u32, SIZE as u32, 1, &data)
            } else {
                let data: Vec<u16> = px.iter().map(|v| *v as u16).collect();
                ImageData::from_u16(SIZE as u32, SIZE as u32, 1, &data)
            };
            let path = root.join(format!("light{i}.fits"));
            write_fits(&path, &image, &header).unwrap();
            path.to_string_lossy().to_string()
        })
        .collect();
    let mut dark_header = FitsHeader::new();
    dark_header.set_string("IMAGETYP", "MASTER_DARK");
    dark_header.set_float("EXPTIME", 60.0);
    let dark = root.join("master_dark.fits");
    write_fits(
        &dark,
        &ImageData::from_f32(
            SIZE as u32,
            SIZE as u32,
            1,
            &vec![dark_level as f32; SIZE * SIZE],
        ),
        &dark_header,
    )
    .unwrap();
    Night {
        _dir: dir,
        root,
        lights,
        dark: dark.to_string_lossy().to_string(),
    }
}

fn median_sky(path: &Path) -> f64 {
    let image = read_image(path).unwrap().image;
    let mut s: Vec<f64> = image
        .samples_f64()
        .into_iter()
        .filter(|v| v.is_finite())
        .collect();
    s.sort_by(f64::total_cmp);
    s[s.len() / 2]
}

/// The accumulating master and a one-shot build of the same night with the
/// same calibration, as median sky levels.
fn sky_levels(night: &Night, calibration: serde_json::Value) -> (f64, f64) {
    let built = night.root.join("build.fits");
    let lights: Vec<_> = night
        .lights
        .iter()
        .map(|p| serde_json::json!({"path": p, "exposureSec": 60.0}))
        .collect();
    master_build(
        serde_json::json!({"runId": "",
            "gridReference": {"path": night.lights[0], "calibration": calibration},
            "groups": [{"label": "n", "lights": lights, "calibration": calibration}],
            "filter": "L", "masterFitsPath": built})
        .to_string(),
    )
    .expect("build");

    let sidecar = night.root.join("acc.skacc");
    let accumulated = night.root.join("acc.fits");
    for op in [
        serde_json::json!({"op": "create", "referencePath": night.lights[0], "sidecarPath": sidecar,
            "calibration": calibration}),
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": night.lights,
            "exposuresSec": vec![60.0; night.lights.len()], "calibration": calibration}),
        serde_json::json!({"op": "finalize", "sidecarPath": sidecar, "masterFitsPath": accumulated}),
    ] {
        master_accumulate(op.to_string()).expect("accumulate");
    }
    (median_sky(&accumulated), median_sky(&built))
}

/// Calibrated with a master dark, the accumulating master's sky is the sky,
/// as the build's is: the dark level is not left in it by normalizing the
/// calibrated subs onto an uncalibrated reference.
#[test]
fn an_accumulating_master_normalizes_onto_a_calibrated_reference() {
    let night = night(DARK, false);
    let (accumulated, built) = sky_levels(&night, serde_json::json!({"dark": night.dark}));
    println!("dark-calibrated sky: accumulated {accumulated:.1}, build {built:.1}");
    assert!(
        (accumulated - built).abs() < 5.0,
        "accumulated {accumulated:.1} vs build {built:.1}"
    );
}

/// Float subs keep their own scale: the reference is not stretched for
/// display before the subs are normalized onto it.
#[test]
fn an_accumulating_master_of_float_subs_keeps_their_scale() {
    let night = night(0.0, true);
    let (accumulated, built) = sky_levels(&night, serde_json::json!({}));
    println!("float sky: accumulated {accumulated:.1}, build {built:.1}");
    assert!(
        (accumulated - built).abs() < 5.0,
        "accumulated {accumulated:.1} vs build {built:.1}"
    );
}

/// The reference is calibrated with its own masters, whatever night is
/// folded first: a master created from one night's sub and folded first with
/// another night of another dark level reads the sky as the build of both
/// nights does.
#[test]
fn the_reference_is_calibrated_with_its_own_masters_whatever_night_folds_first() {
    let first = night(DARK, false);
    let other = night(300.0, false);
    let own = serde_json::json!({"dark": first.dark});
    let theirs = serde_json::json!({"dark": other.dark});

    let built = first.root.join("build.fits");
    let group = |n: &Night, calibration: &serde_json::Value, label: &str| {
        let lights: Vec<_> = n
            .lights
            .iter()
            .map(|p| serde_json::json!({"path": p, "exposureSec": 60.0}))
            .collect();
        serde_json::json!({"label": label, "lights": lights, "calibration": calibration})
    };
    master_build(
        serde_json::json!({"runId": "",
            "gridReference": {"path": first.lights[0], "calibration": own},
            "groups": [group(&other, &theirs, "b"), group(&first, &own, "a")],
            "filter": "L", "masterFitsPath": built})
        .to_string(),
    )
    .expect("build");

    let sidecar = first.root.join("acc.skacc");
    let accumulated = first.root.join("acc.fits");
    for op in [
        serde_json::json!({"op": "create", "referencePath": first.lights[0],
            "sidecarPath": sidecar, "calibration": own}),
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": other.lights,
            "exposuresSec": vec![60.0; other.lights.len()], "calibration": theirs}),
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": first.lights,
            "exposuresSec": vec![60.0; first.lights.len()], "calibration": own}),
        serde_json::json!({"op": "finalize", "sidecarPath": sidecar, "masterFitsPath": accumulated}),
    ] {
        master_accumulate(op.to_string()).expect("accumulate");
    }
    let (accumulated, built) = (median_sky(&accumulated), median_sky(&built));
    println!("other night first: accumulated {accumulated:.1}, build {built:.1}");
    assert!(
        (accumulated - built).abs() < 5.0,
        "accumulated {accumulated:.1} vs build {built:.1}"
    );
}

/// A real camera frame, with every card the camera wrote, is a reference:
/// the master is created from one rig frame and folds the next.
#[test]
fn a_rig_frame_is_a_reference() {
    let dir = tempfile::tempdir().unwrap();
    let frame = |name: &str| {
        skotiq_wire_fixtures::real_fixture(&format!("rig-2026-09-14/{name}"))
            .to_string_lossy()
            .to_string()
    };
    let sidecar = dir.path().join("acc.skacc");
    let accumulated = dir.path().join("acc.fits");
    let lights = [frame("focused_L_0005.fits"), frame("focused_L_0006.fits")];
    for op in [
        serde_json::json!({"op": "create", "referencePath": lights[0], "sidecarPath": sidecar,
            "calibration": {}}),
        serde_json::json!({"op": "add", "sidecarPath": sidecar, "lightPaths": lights,
            "exposuresSec": [60.0, 60.0], "calibration": {}}),
        serde_json::json!({"op": "finalize", "sidecarPath": sidecar, "masterFitsPath": accumulated}),
    ] {
        master_accumulate(op.to_string()).expect("accumulate");
    }
    let reference = read_image(Path::new(&lights[0])).unwrap().image;
    let master = read_image(&accumulated).unwrap().image;
    assert_eq!(
        (master.width, master.height),
        (reference.width, reference.height)
    );
    let (sky, master_sky) = (median_sky(Path::new(&lights[0])), median_sky(&accumulated));
    println!("rig frame sky {sky:.1}, master sky {master_sky:.1}");
    assert!(
        (master_sky / sky - 1.0).abs() < 0.05,
        "{sky} vs {master_sky}"
    );
}
