//! Exact-output pins for the numerical paths of the crate.
//!
//! Each pin is a 64-bit digest of what a public entry point returns for a
//! fixed input: real rig frames from `test-fixtures/` and frames derived from
//! them. The digests live in `tests/pins/output_pins.txt`. A structural change
//! that is meant to leave results alone must leave every digest alone; a
//! change that moves one is a behavior change and has to be explained where
//! the pin file is edited.
//!
//! `SKOTIQ_UPDATE_PINS=1 cargo test --release -p skotiq_imaging --test output_pins`
//! rewrites the file from the current build.
//!
//! Linux only. Star detection uses the pure-Rust `libm`, so its pins hold on
//! every glibc; resampling, WCS projection and mosaics still call the system
//! `sin`/`cos`/`atan2`, whose last bits differ in Apple's and Microsoft's
//! libraries.

#![cfg(target_os = "linux")]

use skotiq_imaging::calibration_masters::{
    combine_master_frames, CombineMethod, MasterFrameKind, MasterOutputType,
};
use skotiq_imaging::stacking::{LiveStackConfig, LiveStacker};
use skotiq_imaging::*;
use std::collections::BTreeMap;
use std::fmt::Debug;
use std::path::{Path, PathBuf};
use std::sync::Arc;

fn fixtures(dir: &str) -> PathBuf {
    skotiq_wire_fixtures::real_fixture(dir)
}

fn load(dir: &str, file: &str) -> ImageData {
    read_fits(&fixtures(dir).join(file))
        .unwrap_or_else(|e| panic!("{file}: {e}"))
        .0
}

fn fnv(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in bytes {
        h ^= b as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h
}

fn image_digest(image: &ImageData) -> u64 {
    let mut bytes = format!(
        "{}x{}x{}:{:?}:",
        image.width, image.height, image.channels, image.pixel_type
    )
    .into_bytes();
    bytes.extend_from_slice(image.bytes());
    fnv(&bytes)
}

fn debug_digest<T: Debug>(value: &T) -> u64 {
    fnv(format!("{value:?}").as_bytes())
}

fn f64_digest(values: &[f64]) -> u64 {
    let bytes: Vec<u8> = values.iter().flat_map(|v| v.to_le_bytes()).collect();
    fnv(&bytes)
}

fn f32_digest(values: &[f32]) -> u64 {
    let bytes: Vec<u8> = values.iter().flat_map(|v| v.to_le_bytes()).collect();
    fnv(&bytes)
}

/// A float to ten significant digits, for values summed in parallel whose
/// last bits depend on how the work was split.
fn rounded(value: f64) -> String {
    format!("{value:.9e}")
}

/// Header cards in key order: the header keeps them in a hash map.
fn header_digest(header: &FitsHeader) -> u64 {
    let mut cards: Vec<String> = header
        .keywords
        .iter()
        .map(|(key, value)| format!("{key}={value:?}/{:?}", header.get_comment(key)))
        .collect();
    cards.sort();
    debug_digest(&(cards, &header.comments, &header.history))
}

struct Lcg(u64);

impl Lcg {
    fn next_f64(&mut self) -> f64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        ((self.0 >> 11) as f64) / ((1u64 << 53) as f64)
    }

    /// Roughly normal, from the sum of four uniforms.
    fn gauss(&mut self) -> f64 {
        let s: f64 = (0..4).map(|_| self.next_f64()).sum();
        (s - 2.0) * 1.732
    }
}

/// A center crop of a mono U16 frame.
fn crop(image: &ImageData, size: u32) -> ImageData {
    let px = image.as_u16().expect("u16 frame");
    let x0 = (image.width - size) / 2;
    let y0 = (image.height - size) / 2;
    let mut out = Vec::with_capacity((size * size) as usize);
    for y in 0..size {
        let row = ((y0 + y) * image.width + x0) as usize;
        out.extend_from_slice(&px[row..row + size as usize]);
    }
    ImageData::from_u16(size, size, 1, &out)
}

/// The frame with deterministic noise added and a gain/offset applied: a
/// stand-in for another sub of the same field.
fn perturbed(image: &ImageData, seed: u64, gain: f64, offset: f64, noise: f64) -> ImageData {
    let mut rng = Lcg(seed);
    let px: Vec<u16> = image
        .as_u16()
        .expect("u16 frame")
        .iter()
        .map(|&v| {
            (v as f64 * gain + offset + rng.gauss() * noise)
                .round()
                .clamp(0.0, 65535.0) as u16
        })
        .collect();
    ImageData::from_u16(image.width, image.height, image.channels, &px)
}

/// Interleaved RGB built from one mono frame with per-channel gains.
fn as_rgb(image: &ImageData, gains: [f64; 3]) -> ImageData {
    let px = image.as_u16().expect("u16 frame");
    let mut out = Vec::with_capacity(px.len() * 3);
    for &v in &px {
        for g in gains {
            out.push((v as f64 * g).round().clamp(0.0, 65535.0) as u16);
        }
    }
    ImageData::from_u16(image.width, image.height, 3, &out)
}

/// The frame as a float image in `[0, 1]`, declared so: what PixInsight
/// writes.
fn to_f32_unit(image: &ImageData) -> ImageData {
    small_f32(image).with_range(skotiq_imaging::SampleRange::UNIT)
}

/// The frame's levels divided by 65535 as plain float numbers with no range
/// declared: small values for the stages that take numbers as they are.
fn small_f32(image: &ImageData) -> ImageData {
    let px: Vec<f32> = image
        .as_u16()
        .expect("u16 frame")
        .iter()
        .map(|&v| v as f32 / 65535.0)
        .collect();
    ImageData::from_f32(image.width, image.height, image.channels, &px)
}

fn synthetic_flat(width: u32, height: u32, seed: u64, level: f64) -> ImageData {
    let mut rng = Lcg(seed);
    let (cx, cy) = (width as f64 / 2.0, height as f64 / 2.0);
    let rmax = (cx * cx + cy * cy).sqrt();
    let mut px = Vec::with_capacity((width * height) as usize);
    for y in 0..height {
        for x in 0..width {
            let r = ((x as f64 - cx).powi(2) + (y as f64 - cy).powi(2)).sqrt() / rmax;
            let v = level * (1.0 - 0.3 * r * r) + rng.gauss() * level.sqrt();
            px.push(v.round().clamp(0.0, 65535.0) as u16);
        }
    }
    ImageData::from_u16(width, height, 1, &px)
}

fn synthetic_dark(width: u32, height: u32, seed: u64, level: f64) -> ImageData {
    let mut rng = Lcg(seed);
    let px: Vec<u16> = (0..(width * height) as usize)
        .map(|i| {
            let hot = if i % 4099 == 17 { 9000.0 } else { 0.0 };
            (level + hot + rng.gauss() * 6.0)
                .round()
                .clamp(0.0, 65535.0) as u16
        })
        .collect();
    ImageData::from_u16(width, height, 1, &px)
}

struct Pins(BTreeMap<String, u64>);

impl Pins {
    /// Pin a value by its `Debug` text. With `SKOTIQ_PIN_DUMP=<dir>` the text is
    /// also written there, so a digest that moved can be compared value by
    /// value against a dump from another build.
    fn add_debug<T: Debug>(&mut self, name: &str, value: &T) {
        if let Some(dir) = std::env::var_os("SKOTIQ_PIN_DUMP") {
            let file = name.replace(['/', ' ', '{', '}', ':', ','], "_");
            std::fs::create_dir_all(&dir).expect("dump dir");
            std::fs::write(Path::new(&dir).join(file), format!("{value:#?}\n")).expect("dump");
        }
        self.add(name, debug_digest(value));
    }

    fn add(&mut self, name: &str, digest: u64) {
        assert!(
            self.0.insert(name.to_string(), digest).is_none(),
            "duplicate pin {name}"
        );
    }
}

const RIG: &str = "rig-2026-09-14";
const STAR: &str = "star-detect-2026-10-21";

fn pin_fixture_measurements(pins: &mut Pins) {
    let frames: &[(&str, &str)] = &[
        (RIG, "focused_L_0005.fits"),
        (RIG, "focused_L_0006.fits"),
        (RIG, "landed_from_above_L_0003.fits"),
        (RIG, "trailed_Ha_0001_001.fits"),
        (RIG, "trailed_OIII_0001.fits"),
        (RIG, "trailed_SII_0001_001.fits"),
        (STAR, "dark_240s.fits"),
        (STAR, "defocus_R06.fits"),
        (STAR, "defocus_R12.fits"),
        (STAR, "defocus_R20.fits"),
        (STAR, "focused_L.fits"),
        (STAR, "no_stars_L.fits"),
        (STAR, "trailed_R.fits"),
        (STAR, "trailed_round_G.fits"),
    ];
    for (dir, file) in frames {
        let (image, header) = read_fits(&fixtures(dir).join(file)).expect("fixture reads");
        let p = |what: &str| format!("{file}/{what}");
        pins.add(&p("read_fits.pixels"), image_digest(&image));
        pins.add(&p("read_fits.header"), header_digest(&header));
        pins.add_debug(
            &p("detect_stars"),
            &detect_stars(&image, &StarDetectionConfig::default()),
        );
        pins.add_debug(
            &p("detect_stars_with_stats"),
            &detect_stars_with_stats(&image, &StarDetectionConfig::default()),
        );
        let stats = calculate_stats(&image);
        pins.add_debug(
            &p("stats"),
            &(
                stats.min,
                stats.max,
                rounded(stats.mean),
                stats.median,
                rounded(stats.std_dev),
                stats.mad,
            ),
        );
        pins.add_debug(&p("histogram"), &calculate_histogram(&image, 256));
        // Adaptive Gaussian weights use libm::exp. Against 192-bit MPFR weights
        // on these fixtures, eccentricity differs by at most 1.6e-14, axis angle
        // by 4.3e-13 degrees and directional consistency by 7.2e-15.
        pins.add_debug(&p("frame_shape"), &measure_frame_shape(&image));
        pins.add_debug(&p("frame_trail"), &measure_frame_trail(&image));
        pins.add_debug(
            &p("frame_quality"),
            &analyze_frame_quality(&image, &FrameQualityConfig::default()),
        );
        pins.add_debug(&p("stf"), &auto_stretch_stf(&image));
        pins.add(&p("display_u8"), fnv(&image.to_display_u8()));
        pins.add(
            &p("registrable_star_count"),
            registrable_star_count(&image, &RegistrationConfig::default()) as u64,
        );
        pins.add_debug(
            &p("star_crops"),
            &extract_top_star_crops(
                &image,
                &detect_stars(&image, &StarDetectionConfig::default()),
                5,
                32,
            ),
        );
    }
}

fn pin_display(pins: &mut Pins) {
    let mono = crop(&load(RIG, "focused_L_0005.fits"), 512);
    let rgb = as_rgb(&mono, [0.8, 1.0, 0.65]);
    pins.add("display/rgb.display_u8", fnv(&rgb.to_display_u8()));
    let rgb16 = rgb.as_u16().expect("u16");
    for (name, mode) in [
        ("linked", RgbStretchMode::Linked),
        ("unlinked", RgbStretchMode::Unlinked),
    ] {
        pins.add_debug(
            &format!("display/rgb.auto_stretch.{name}"),
            &auto_stretch_rgb_with_mode(&rgb16, 512, 512, mode),
        );
    }
    let f32_image = to_f32_unit(&mono);
    pins.add("display/f32.display_u8", fnv(&f32_image.to_display_u8()));
    pins.add_debug("display/f32.stf", &auto_stretch_stf(&f32_image));
}

fn pin_registration(pins: &mut Pins) {
    let reference = load(RIG, "focused_L_0005.fits");
    let frame = load(RIG, "focused_L_0006.fits");
    for (name, kind, interp) in [
        (
            "similarity.lanczos",
            TransformKind::Similarity,
            Interpolator::Lanczos3,
        ),
        (
            "affine.catmull",
            TransformKind::Affine,
            Interpolator::CatmullRom,
        ),
        (
            "homography.bilinear",
            TransformKind::Homography,
            Interpolator::Bilinear,
        ),
    ] {
        let cfg = RegistrationConfig {
            transform_kind: kind,
            interpolator: interp,
            ..RegistrationConfig::default()
        };
        match solve_registration(&reference, &frame, &cfg) {
            Ok((transform, stats)) => {
                pins.add_debug(
                    &format!("registration/{name}.transform"),
                    &(transform, &stats),
                );
                let aligned = warp_to_grid(
                    &frame,
                    reference.width,
                    reference.height,
                    &transform,
                    interp,
                );
                pins.add(
                    &format!("registration/{name}.aligned"),
                    f32_digest(&aligned.pixels) ^ debug_digest(&aligned.covered),
                );
                let warped = warp_to_grid(&frame, frame.width, frame.height, &transform, interp);
                pins.add(
                    &format!("registration/{name}.warp_to_grid"),
                    f32_digest(&warped.pixels) ^ debug_digest(&warped.covered),
                );
            }
            Err(e) => pins.add(&format!("registration/{name}.error"), debug_digest(&e)),
        }
    }

    let rgb_ref = as_rgb(&reference, [0.8, 1.0, 0.65]);
    let rgb_frame = as_rgb(&frame, [0.8, 1.0, 0.65]);
    let rgb_cfg = RegistrationConfig::default();
    match solve_registration(&rgb_ref, &rgb_frame, &rgb_cfg) {
        Ok((transform, stats)) => {
            pins.add_debug("registration/rgb.transform", &(transform, &stats));
            let aligned = warp_to_grid(
                &rgb_frame,
                rgb_ref.width,
                rgb_ref.height,
                &transform,
                rgb_cfg.interpolator,
            );
            pins.add(
                "registration/rgb.aligned",
                f32_digest(&aligned.pixels) ^ debug_digest(&aligned.covered),
            );
        }
        Err(e) => pins.add("registration/rgb.error", debug_digest(&e)),
    }
}

fn pin_live_stack(pins: &mut Pins) {
    let reference = load(RIG, "focused_L_0005.fits");
    let second = load(RIG, "focused_L_0006.fits");
    let third = load(RIG, "landed_from_above_L_0003.fits");

    let mut stacker = LiveStacker::new(&reference, LiveStackConfig::default()).expect("stacker");
    for (i, frame) in [&second, &third, &perturbed(&second, 7, 1.0, 12.0, 9.0)]
        .into_iter()
        .enumerate()
    {
        let outcome = stacker.add_frame(frame, 0.0);
        pins.add(
            &format!("live_stack/mono.add{i}"),
            match &outcome {
                Ok(image) => image_digest(image),
                Err(e) => fnv(e.message.as_bytes()),
            },
        );
    }
    pins.add_debug("live_stack/mono.stats", &stacker.get_stats());
    pins.add(
        "live_stack/mono.stack",
        image_digest(&stacker.get_current_stack()),
    );

    let gains = [0.8, 1.0, 0.65];
    let mut rgb = LiveStacker::new(&as_rgb(&reference, gains), LiveStackConfig::default())
        .expect("rgb stacker");
    for (i, frame) in [&second, &third].into_iter().enumerate() {
        let outcome = rgb.add_frame(&as_rgb(frame, gains), 0.0);
        pins.add(
            &format!("live_stack/rgb.add{i}"),
            match &outcome {
                Ok(image) => image_digest(image),
                Err(e) => fnv(e.message.as_bytes()),
            },
        );
    }
    pins.add_debug("live_stack/rgb.stats", &rgb.get_stats());
    pins.add(
        "live_stack/rgb.stack",
        image_digest(&rgb.get_current_stack()),
    );
}

fn pin_calibration(pins: &mut Pins) {
    let light = crop(&load(RIG, "focused_L_0005.fits"), 512);
    let dark = synthetic_dark(512, 512, 11, 510.0);
    let bias = synthetic_dark(512, 512, 12, 500.0);
    let flat = synthetic_flat(512, 512, 13, 30000.0);

    let float_cal = FloatCalibration {
        bias: Some(&bias),
        dark: Some(&dark),
        dark_scale: 1.5,
        flat: Some(&flat),
        flat_pedestal: FlatPedestal::Included,
        cfa: None,
    };
    let calibrated = calibrate_frame_f32(&light, &float_cal).expect("calibrates");
    pins.add("calibration/f32.full", image_digest(&calibrated));
    pins.add(
        "calibration/samples_f64",
        f64_digest(&calibrated.samples_f64()),
    );

    let flats: Vec<ImageData> = (0..7)
        .map(|i| synthetic_flat(256, 256, 100 + i, 28000.0 + 400.0 * i as f64))
        .collect();
    let flat_bias = synthetic_dark(256, 256, 14, 500.0);
    for (name, cfg) in [
        ("default", MasterFlatConfig::default()),
        (
            "median_u16",
            MasterFlatConfig {
                method: CombineMethod::Median,
                output_type: MasterOutputType::U16,
            },
        ),
    ] {
        let master = build_master_flat(&flats, Some(&flat_bias), cfg).expect("master flat");
        pins.add(
            &format!("calibration/master_flat.{name}"),
            image_digest(&master.image)
                ^ debug_digest(&(
                    master.frame_count,
                    rounded(master.input_mean),
                    rounded(master.output_mean),
                )),
        );
    }
    pins.add(
        "calibration/normalize_raw_flat",
        match normalize_raw_flat(&flats[0], Some(&flat_bias)) {
            Ok((image, level)) => image_digest(&image) ^ debug_digest(&level),
            Err(e) => debug_digest(&e),
        },
    );

    let darks: Vec<ImageData> = (0..9)
        .map(|i| synthetic_dark(256, 256, 200 + i, 510.0))
        .collect();
    for (name, kind, method, out) in [
        (
            "dark.mean.u16",
            MasterFrameKind::Dark,
            CombineMethod::Mean,
            MasterOutputType::U16,
        ),
        (
            "dark.median.f32",
            MasterFrameKind::Dark,
            CombineMethod::Median,
            MasterOutputType::F32,
        ),
        (
            "bias.sigma.f32",
            MasterFrameKind::Bias,
            CombineMethod::SigmaClip {
                kappa: 3.0,
                iterations: 5,
            },
            MasterOutputType::F32,
        ),
        (
            "flat.sigma.u16",
            MasterFrameKind::Flat,
            CombineMethod::SigmaClip {
                kappa: 2.5,
                iterations: 3,
            },
            MasterOutputType::U16,
        ),
    ] {
        let source = if kind == MasterFrameKind::Flat {
            &flats
        } else {
            &darks
        };
        let master = combine_master_frames(source, kind, method, out).expect("combines");
        pins.add(
            &format!("calibration/combine.{name}"),
            image_digest(&master.image)
                ^ debug_digest(&(rounded(master.input_mean), rounded(master.output_mean))),
        );
    }

    let mut cosmetic = perturbed(&light, 5, 1.0, 0.0, 0.0);
    let report =
        cosmetic_correct_transient(&mut cosmetic, CosmeticConfig::default()).expect("cosmetic");
    pins.add(
        "calibration/cosmetic.u16",
        image_digest(&cosmetic) ^ debug_digest(&report),
    );
    pins.add_debug(
        "calibration/defect_map_from_dark",
        &build_defect_map_from_master_dark(&dark, -100).map(|m| m.defective_count()),
    );
}

fn pin_streamed_master(pins: &mut Pins) {
    let dir = std::env::temp_dir().join(format!("skotiq-pins-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("scratch dir");
    let mut paths = Vec::new();
    for i in 0..8u64 {
        let frame = synthetic_dark(300, 200, 300 + i, 512.0);
        let mut header = FitsHeader::new();
        header.set_float("EXPTIME", 120.0);
        header.set_int("GAIN", 100);
        header.set_int("OFFSET", 50);
        header.set_int("XBINNING", 1);
        header.set_int("YBINNING", 1);
        header.set_float("CCD-TEMP", -10.0 + 0.01 * i as f64);
        header.set_float("SET-TEMP", -10.0);
        let path = dir.join(format!("dark_{i}.fits"));
        write_fits(&path, &frame, &header).expect("writes");
        paths.push(path);
    }
    let output = dir.join("master_dark.fits");
    let result = calibration_master_stream::build_streamed_master(
        &paths,
        &output,
        &calibration_master_stream::StreamedMasterConfig::new(
            calibration_master_stream::StreamedMasterKind::Dark,
        ),
    )
    .expect("streamed master");
    let (image, header) = read_fits(&output).expect("master reads");
    pins.add("streamed_master/pixels", image_digest(&image));
    pins.add_debug(
        "streamed_master/result",
        &(
            result.frame_count,
            result
                .frame_levels
                .iter()
                .map(|l| (l.level, l.noise))
                .collect::<Vec<_>>(),
            &result.leak,
            result.master_mean,
            result.rejection_fraction,
            result.ccd_temp_mean,
        ),
    );
    pins.add_debug(
        "streamed_master/header.cards",
        &(
            header.get_float("EXPTIME"),
            header.get_int("GAIN"),
            header.get_int("NCOMBINE"),
            header.get_string("IMAGETYP").map(str::to_owned),
        ),
    );
    let _ = std::fs::remove_dir_all(&dir);
}

fn stack_of_subs(base: &ImageData, count: u64) -> Vec<Vec<f64>> {
    (0..count)
        .map(|i| {
            let sub = perturbed(
                base,
                900 + i,
                1.0 + 0.03 * i as f64,
                20.0 * i as f64,
                14.0 + i as f64,
            );
            let mut px = sub.samples_f64();
            if i == 3 {
                // A satellite trail on one sub.
                let w = base.width as usize;
                for x in 0..w {
                    px[(w / 3) * w + x] += 4000.0;
                }
            }
            px
        })
        .collect()
}

fn pin_normalization_and_integration(pins: &mut Pins) {
    let base = crop(&load(RIG, "focused_L_0005.fits"), 384);
    let (w, h) = (384usize, 384usize);
    let subs = stack_of_subs(&base, 9);
    let mask = CoverageMask::full(w, h);

    for mode in [NormMode::Global, NormMode::Local { rows: 4, cols: 4 }] {
        for estimator in [
            NormEstimator::AdditiveWithScaling,
            NormEstimator::CoLocatedPairFit,
        ] {
            let cfg = NormalizationConfig {
                mode,
                estimator,
                ..NormalizationConfig::default()
            };
            let name = format!("normalization/{mode:?}.{estimator:?}");
            let coeffs = estimate_normalization(&subs[5], &subs[0], &mask, w, h, &cfg);
            pins.add_debug(&format!("{name}.coeffs"), &coeffs);
            if let Ok(coeffs) = coeffs {
                let mut frame = subs[5].clone();
                apply_normalization(&mut frame, &coeffs, w, h);
                pins.add(&format!("{name}.applied"), f64_digest(&frame));
            }
        }
    }

    let frames: Vec<IntegrationFrame<'_>> = subs
        .iter()
        .enumerate()
        .map(|(i, px)| IntegrationFrame {
            pixels: px,
            weight: 1.0 + 0.1 * i as f64,
            coverage: None,
        })
        .collect();
    let rejections: Vec<(&str, Reject)> = vec![
        ("none", Reject::None),
        (
            "sigma",
            Reject::SigmaClip {
                low: 3.0,
                high: 3.0,
            },
        ),
        (
            "winsor",
            Reject::WinsorizedSigmaClip {
                low: 3.0,
                high: 3.0,
            },
        ),
        (
            "linear_fit",
            Reject::LinearFitClip {
                low: 5.0,
                high: 2.5,
            },
        ),
        (
            "percentile",
            Reject::PercentileClip {
                low: 0.2,
                high: 0.1,
            },
        ),
        (
            "minmax",
            Reject::MinMax {
                n_low: 1,
                n_high: 1,
            },
        ),
        (
            "esd",
            Reject::GeneralizedEsd {
                outliers: 0.3,
                alpha: 0.05,
                low_relaxation: 1.5,
            },
        ),
        ("auto", Reject::pixinsight_auto(frames.len())),
    ];
    for (name, reject) in rejections {
        for combine in [Combine::Mean, Combine::Median] {
            let cfg = IntegrationConfig {
                combine,
                reject,
                ..IntegrationConfig::default()
            };
            let name = format!("integration/{name}.{combine:?}");
            match integrate_frames(&frames, w as u32, h as u32, 1, &cfg) {
                Ok(out) => {
                    pins.add(&format!("{name}.master"), image_digest(&out.master));
                    pins.add_debug(&format!("{name}.stats"), &out.stats);
                    pins.add(
                        &format!("{name}.maps"),
                        out.rejection_map.as_ref().map(image_digest).unwrap_or(0)
                            ^ out.weight_map.as_ref().map(image_digest).unwrap_or(1),
                    );
                }
                Err(e) => pins.add(&format!("{name}.error"), debug_digest(&e)),
            }
        }
    }

    let reference = perturbed(&base, 900, 1.0, 0.0, 14.0);
    for (name, mode) in [
        ("clip", AccumulationMode::default()),
        (
            "noclip",
            AccumulationMode::RunningWeightedMean { clip: None },
        ),
    ] {
        let mut master = IntegratedMaster::create(
            &reference,
            &MasterCreateConfig {
                mode,
                filter: Some("L".into()),
                target: Some("pin".into()),
            },
        )
        .expect("master");
        let exposures = vec![120.0; frames.len()];
        for night in 0..2 {
            let report = master
                .add_frames(&frames, &exposures, &format!("night{night}"))
                .expect("adds");
            pins.add_debug(
                &format!("accumulating_master/{name}.report{night}"),
                &report,
            );
        }
        pins.add(
            &format!("accumulating_master/{name}.final"),
            image_digest(&master.finalize()),
        );
        pins.add(
            &format!("accumulating_master/{name}.maps"),
            image_digest(&master.coverage_map()) ^ image_digest(&master.rejection_map()),
        );
        pins.add(
            &format!("accumulating_master/{name}.sidecar"),
            fnv(&master.serialize()),
        );
    }

    let identity = TransformModel::identity();
    let drizzle_frames: Vec<DrizzleFrame<'_>> = subs
        .iter()
        .take(4)
        .map(|px| DrizzleFrame {
            pixels: px,
            width: w as u32,
            height: h as u32,
            channels: 1,
            transform: &identity,
            weight: 1.0,
        })
        .collect();
    match drizzle_integrate(
        &drizzle_frames,
        w as u32,
        h as u32,
        &DrizzleConfig::default(),
    ) {
        Ok(out) => pins.add(
            "drizzle/default",
            image_digest(&out.master) ^ image_digest(&out.coverage),
        ),
        Err(e) => pins.add("drizzle/default.error", debug_digest(&e)),
    }
}

fn pin_atlas_and_difference(pins: &mut Pins) {
    let frame = load(RIG, "focused_L_0005.fits");
    let scale = 1.9 / 3600.0;
    let (ra, dec) = (83.8, 22.0);
    let wcs = SipWcs::tan_only(
        ra,
        dec,
        (frame.width as f64 + 1.0) / 2.0,
        (frame.height as f64 + 1.0) / 2.0,
        -scale,
        0.0,
        0.0,
        scale,
    );
    let order = ATLAS_HEALPIX_ORDER;
    let tile_id = radec_to_tile(ra, dec, order);
    pins.add("atlas/tile_id", tile_id);
    pins.add_debug(
        "atlas/tiles_for_frame",
        &tile_ids_for_frame(&wcs, frame.width, frame.height, order),
    );
    let mut tile = SkyTileAccumulator::create(tile_id, order, 1, AccumulationMode::default());
    for i in 0..6u64 {
        let sub = perturbed(&frame, 40 + i, 1.0 + 0.02 * i as f64, 15.0 * i as f64, 10.0);
        let record = tile.fold_frame(
            &sub,
            &wcs,
            1.0,
            120.0,
            Interpolator::Lanczos3,
            &format!("sub{i}"),
            "pin",
        );
        pins.add_debug(&format!("atlas/fold{i}"), &record);
    }
    pins.add("atlas/final", image_digest(&tile.finalize()));
    pins.add(
        "atlas/maps",
        image_digest(&tile.coverage_map()) ^ image_digest(&tile.rejection_map()),
    );
    let reference = tile.norm_reference();
    pins.add_debug(
        "atlas/norm_reference",
        &(&reference.background, &reference.noise_sigma),
    );
    pins.add("atlas/sidecar", fnv(&tile.serialize()));

    let mut science = perturbed(&frame, 77, 1.04, 30.0, 10.0);
    {
        // A new point source in the science frame.
        let w = science.width as usize;
        let mut px = science.as_u16().expect("u16");
        let (cx, cy) = (w / 2 + 37, science.height as usize / 2 - 21);
        for dy in -6i32..=6 {
            for dx in -6i32..=6 {
                let r2 = (dx * dx + dy * dy) as f64;
                let add = 6000.0 * (-r2 / (2.0 * 1.6 * 1.6)).exp();
                let i = (cy as i32 + dy) as usize * w + (cx as i32 + dx) as usize;
                px[i] = (px[i] as f64 + add).min(65535.0) as u16;
            }
        }
        science = ImageData::from_u16(science.width, science.height, 1, &px);
    }
    match difference_against_template(
        &tile,
        &science,
        &wcs,
        Interpolator::Lanczos3,
        &StarDetectionConfig::default(),
        &DifferenceOptions::default(),
    ) {
        Ok(result) => {
            pins.add_debug("difference/candidates", &result.candidates);
            pins.add_debug(
                "difference/match",
                &(
                    result.matched_scale,
                    result.matched_offset,
                    result.normalization_stars,
                ),
            );
            pins.add("difference/residual", image_digest(&result.residual));
            pins.add(
                "difference/planes",
                image_digest(&result.science) ^ image_digest(&result.template_image),
            );
        }
        Err(e) => pins.add("difference/error", debug_digest(&e)),
    }
}

fn pin_mosaic(pins: &mut Pins) {
    let left = crop(&load(RIG, "focused_L_0005.fits"), 400);
    let right = perturbed(
        &crop(&load(RIG, "focused_L_0006.fits"), 400),
        3,
        1.1,
        40.0,
        5.0,
    );
    let scale = 1.9;
    let panels = vec![
        MosaicPanel {
            image: left,
            wcs: skotiq_imaging::SipWcs::from_pointing(5.5, 22.0, 0.0, scale, 400, 400).cd_only(),
        },
        MosaicPanel {
            image: right,
            wcs: skotiq_imaging::SipWcs::from_pointing(5.5 - 0.01, 22.02, 1.5, scale, 400, 400)
                .cd_only(),
        },
    ];
    match stitch_mosaic(&panels, &MosaicStitchConfig::default()) {
        Ok(out) => {
            pins.add("mosaic/master", image_digest(&out.master));
            pins.add("mosaic/coverage", image_digest(&out.coverage));
            pins.add_debug("mosaic/wcs_stats", &(&out.wcs, &out.stats));
        }
        Err(e) => pins.add("mosaic/error", debug_digest(&e)),
    }
}

/// Every resampling kernel on mono and RGB data through each path that warps:
/// the registration grid warp, the mosaic, the atlas fold and the difference
/// reprojection.
fn pin_resampling(pins: &mut Pins) {
    let kernels = [
        ("bilinear", Interpolator::Bilinear),
        ("catmull", Interpolator::CatmullRom),
        ("lanczos", Interpolator::Lanczos3),
    ];
    let mono = crop(&load(RIG, "focused_L_0005.fits"), 400);
    let rgb = as_rgb(&mono, [0.8, 1.0, 0.65]);
    let turned = {
        let (s, c) = 0.7f64.to_radians().sin_cos();
        TransformModel {
            matrix: [[c, -s, 4.3], [s, c, -6.1], [0.0, 0.0, 1.0]],
            kind: TransformKind::Similarity,
        }
    };
    for (name, interp) in kernels {
        let warped = warp_to_grid(&rgb, 400, 400, &turned, interp);
        pins.add(
            &format!("resample/warp_to_grid.rgb.{name}"),
            f32_digest(&warped.pixels) ^ debug_digest(&warped.covered),
        );
    }

    let scale = 1.9;
    let right = crop(&load(RIG, "focused_L_0006.fits"), 400);
    for (image_name, left, right) in [
        ("mono", mono.clone(), right.clone()),
        ("rgb", rgb.clone(), as_rgb(&right, [0.8, 1.0, 0.65])),
    ] {
        let panels = vec![
            MosaicPanel {
                image: left,
                wcs: skotiq_imaging::SipWcs::from_pointing(5.5, 22.0, 0.0, scale, 400, 400)
                    .cd_only(),
            },
            MosaicPanel {
                image: right,
                wcs: skotiq_imaging::SipWcs::from_pointing(5.5 - 0.01, 22.02, 1.5, scale, 400, 400)
                    .cd_only(),
            },
        ];
        for (name, interp) in kernels {
            let cfg = MosaicStitchConfig {
                resampler: interp,
                ..MosaicStitchConfig::default()
            };
            let digest = match stitch_mosaic(&panels, &cfg) {
                Ok(out) => {
                    image_digest(&out.master)
                        ^ image_digest(&out.coverage)
                        ^ debug_digest(&out.stats)
                }
                Err(e) => debug_digest(&e),
            };
            pins.add(&format!("resample/mosaic.{image_name}.{name}"), digest);
        }
    }

    let frame = load(RIG, "focused_L_0005.fits");
    let pixel_scale = 1.9 / 3600.0;
    let (ra, dec) = (83.8, 22.0);
    let wcs = SipWcs::tan_only(
        ra,
        dec,
        (frame.width as f64 + 1.0) / 2.0,
        (frame.height as f64 + 1.0) / 2.0,
        -pixel_scale,
        0.0,
        0.0,
        pixel_scale,
    );
    let order = ATLAS_HEALPIX_ORDER;
    let tile_id = radec_to_tile(ra, dec, order);
    let science = perturbed(&frame, 91, 1.03, 20.0, 10.0);
    for (name, interp) in kernels {
        let mut tile = SkyTileAccumulator::create(tile_id, order, 1, AccumulationMode::default());
        for i in 0..3u64 {
            let sub = perturbed(&frame, 60 + i, 1.0 + 0.03 * i as f64, 10.0 * i as f64, 10.0);
            tile.fold_frame(&sub, &wcs, 1.0, 120.0, interp, &format!("sub{i}"), "pin")
                .expect("fold");
        }
        pins.add(
            &format!("resample/atlas.mono.{name}"),
            image_digest(&tile.finalize()) ^ image_digest(&tile.coverage_map()),
        );
        let digest = match difference_against_template(
            &tile,
            &science,
            &wcs,
            interp,
            &StarDetectionConfig::default(),
            &DifferenceOptions::default(),
        ) {
            Ok(result) => {
                image_digest(&result.residual)
                    ^ image_digest(&result.science)
                    ^ image_digest(&result.template_image)
                    ^ debug_digest(&result.candidates)
            }
            Err(e) => debug_digest(&e),
        };
        pins.add(&format!("resample/difference.mono.{name}"), digest);
    }
    let frame_rgb = as_rgb(&frame, [0.8, 1.0, 0.65]);
    let mut tile = SkyTileAccumulator::create(tile_id, order, 3, AccumulationMode::default());
    for i in 0..2u64 {
        let sub = perturbed(
            &frame_rgb,
            70 + i,
            1.0 + 0.03 * i as f64,
            10.0 * i as f64,
            10.0,
        );
        tile.fold_frame(
            &sub,
            &wcs,
            1.0,
            120.0,
            Interpolator::Lanczos3,
            &format!("rgb{i}"),
            "pin",
        )
        .expect("fold");
    }
    pins.add(
        "resample/atlas.rgb.lanczos",
        image_digest(&tile.finalize()) ^ image_digest(&tile.coverage_map()),
    );

    let plane = small_f32(&mono).samples_f32();
    for sigma in [0.6, 1.7, 4.2] {
        pins.add(
            &format!("resample/gaussian_blur.{sigma}"),
            f32_digest(&recipe::composite::mix::gaussian_blur(
                &plane, 400, 400, sigma,
            )),
        );
    }
}

fn pin_finishing(pins: &mut Pins) {
    let mono = crop(&load(RIG, "focused_L_0005.fits"), 384);
    let rgb = as_rgb(&mono, [0.8, 1.0, 0.65]);
    let mono_f32 = to_f32_unit(&mono);
    let rgb_f32 = to_f32_unit(&rgb);

    for (name, image) in [
        ("mono_u16", &mono),
        ("rgb_u16", &rgb),
        ("mono_f32", &mono_f32),
        ("rgb_f32", &rgb_f32),
    ] {
        // The finishing call's defaults: a degree-4 surface, sky level kept.
        match recipe::ops::background_extract::extract_background_in_frame(image, 4, true) {
            Ok((out, levels)) => {
                pins.add(&format!("finishing/background.{name}"), image_digest(&out));
                pins.add_debug(&format!("finishing/background.{name}.model"), &levels);
            }
            Err(e) => pins.add(
                &format!("finishing/background.{name}.error"),
                debug_digest(&e),
            ),
        }
        pins.add(
            &format!("finishing/star_reduction.{name}"),
            match recipe::ops::star_reduce::reduce_stars_in_frame(image, 0.5, 2.0) {
                Ok(out) => image_digest(&out),
                Err(e) => debug_digest(&e),
            },
        );
    }

    let round = load(STAR, "focused_L.fits");
    for (name, image) in [
        ("focused_L.u16", round.clone()),
        ("focused_L.f32", to_f32_unit(&round)),
        ("rig_0005.u16", load(RIG, "focused_L_0005.fits")),
    ] {
        for kind in [PsfKind::Moffat, PsfKind::Gaussian, PsfKind::Empirical] {
            let cfg = PsfEstimateConfig {
                kind,
                ..PsfEstimateConfig::default()
            };
            let name = format!("{name}.{kind:?}");
            match estimate_psf(&image, &cfg) {
                Ok(psf) => {
                    pins.add_debug(&format!("finishing/psf.{name}"), &psf);
                    if kind == PsfKind::Moffat {
                        pins.add(
                            &format!("finishing/deconvolution.{name}"),
                            match richardson_lucy(&image, &psf, &DeconvConfig::default()) {
                                Ok(out) => image_digest(&out),
                                Err(e) => debug_digest(&e),
                            },
                        );
                    }
                }
                Err(e) => {
                    eprintln!("psf {name}: {e:?}");
                    pins.add(&format!("finishing/psf.{name}.error"), debug_digest(&e))
                }
            }
        }
    }

    let stars: Vec<ColorStar> = (0..40)
        .map(|i| {
            let bv = -0.2 + 0.04 * i as f64;
            ColorStar {
                channel_flux: vec![
                    1000.0 * (1.0 + 0.5 * bv),
                    1100.0,
                    900.0 * (1.0 - 0.4 * bv) + (i % 3) as f64,
                ],
                catalog_bv: bv,
            }
        })
        .collect();
    match solve_color_calibration(&stars, 3, 0.65) {
        Ok(cal) => {
            pins.add_debug("finishing/color_calibration.solve", &cal);
            let mut image = rgb.clone();
            apply_color_calibration(&mut image, &cal);
            pins.add(
                "finishing/color_calibration.apply_u16",
                image_digest(&image),
            );
            let mut image = rgb_f32.clone();
            apply_color_calibration(&mut image, &cal);
            pins.add(
                "finishing/color_calibration.apply_f32",
                image_digest(&image),
            );
        }
        Err(e) => pins.add("finishing/color_calibration.error", debug_digest(&e)),
    }
}

fn pin_recipe(pins: &mut Pins) {
    use recipe::*;
    let mono = small_f32(&crop(&load(RIG, "focused_L_0005.fits"), 384));
    let rgb = small_f32(&as_rgb(
        &crop(&load(RIG, "focused_L_0005.fits"), 384),
        [0.8, 1.0, 0.65],
    ));
    let registry = OpRegistry::builtin().expect("builtin ops");
    pins.add_debug("recipe/op_keys", &registry.keys());

    let step = |id: &str, params: serde_json::Value| {
        let version = registry
            .latest_version(id)
            .unwrap_or_else(|| panic!("op {id}"));
        RecipeStep::new(id, version).with_params(params)
    };
    let cases: Vec<(&str, &ImageData, Vec<RecipeStep>)> = vec![
        (
            "mono.background",
            &mono,
            vec![step("background_extract", serde_json::json!({}))],
        ),
        (
            "mono.star_reduce",
            &mono,
            vec![
                step(
                    "stretch",
                    serde_json::json!({"blackPoint": 0.01, "whitePoint": 0.9}),
                ),
                step("star_reduce", serde_json::json!({})),
            ],
        ),
        (
            "mono.denoise",
            &mono,
            vec![step("denoise", serde_json::json!({}))],
        ),
        (
            "mono.stretch",
            &mono,
            vec![step(
                "stretch",
                serde_json::json!({"blackPoint": 0.01, "whitePoint": 0.9}),
            )],
        ),
        (
            "rgb.chain",
            &rgb,
            vec![
                step("background_extract", serde_json::json!({})),
                step("denoise", serde_json::json!({})),
                step("scnr", serde_json::json!({})),
                step("chroma_denoise", serde_json::json!({})),
                step(
                    "stretch",
                    serde_json::json!({"blackPoint": 0.01, "whitePoint": 0.9}),
                ),
                step("star_reduce", serde_json::json!({})),
                step("curves", serde_json::json!({})),
                step("saturation", serde_json::json!({})),
            ],
        ),
    ];
    for (name, image, steps) in cases {
        let base =
            Arc::new(OpImage::from_image_data(image, FitsHeader::new()).expect("float base image"));
        let mut recipe = Recipe::new("pin", "master", RecipeAuthor::User);
        recipe.steps = steps;
        let mut cache = RenderCache::new(DEFAULT_CACHE_CAPACITY_BYTES);
        match render_full(&recipe, &base, &registry, &mut cache, &OpContext::new()) {
            Ok(out) => {
                pins.add(
                    &format!("recipe/{name}.pixels"),
                    f32_digest(out.image.data()),
                );
                pins.add(
                    &format!("recipe/{name}.outcomes"),
                    debug_digest(
                        &out.report
                            .steps
                            .iter()
                            .map(|s| (s.op_id.clone(), s.outcome.as_wire()))
                            .collect::<Vec<_>>(),
                    ),
                );
            }
            Err(e) => {
                eprintln!("recipe {name}: {e:?}");
                pins.add(&format!("recipe/{name}.error"), debug_digest(&e))
            }
        }
    }
}

fn pin_wcs(pins: &mut Pins) {
    let info = skotiq_imaging::SipWcs::from_pointing(5.5, 22.0, 33.0, 1.9, 4656, 3520).cd_only();
    pins.add_debug("wcs/from_pointing.cd_only", &info);
    let mut header = FitsHeader::new();
    info.write_to_header(&mut header);
    pins.add("wcs/info.header", header_digest(&header));
    pins.add_debug("wcs/header.sip_wcs", &recipe::wcs_from_header(&header));
    let projection = info.clone();
    let sip = SipWcs::tan_only(
        info.crval1,
        info.crval2,
        info.crpix1,
        info.crpix2,
        info.cd1_1,
        info.cd1_2,
        info.cd2_1,
        info.cd2_2,
    );
    let mut samples = Vec::new();
    for &(x, y) in &[
        (0.0, 0.0),
        (2327.5, 1759.5),
        (4655.0, 3519.0),
        (100.25, 3300.75),
    ] {
        let a = projection.pixel_to_world(x, y);
        let b = sip.pixel_to_world(x, y);
        samples.push((
            a,
            b,
            projection.world_to_pixel(a.0, a.1),
            sip.world_to_pixel(b.0, b.1),
        ));
    }
    pins.add_debug("wcs/projection.samples", &samples);
    pins.add_debug(
        "wcs/pixel_scale",
        &(projection.pixel_scale_arcsec(), sip.pixel_scale_arcsec()),
    );
}

#[test]
fn outputs_match_the_pinned_digests() {
    let mut pins = Pins(BTreeMap::new());
    pin_fixture_measurements(&mut pins);
    pin_display(&mut pins);
    pin_registration(&mut pins);
    pin_live_stack(&mut pins);
    pin_calibration(&mut pins);
    pin_streamed_master(&mut pins);
    pin_normalization_and_integration(&mut pins);
    pin_atlas_and_difference(&mut pins);
    pin_mosaic(&mut pins);
    pin_resampling(&mut pins);
    pin_finishing(&mut pins);
    pin_recipe(&mut pins);
    pin_wcs(&mut pins);

    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/pins/output_pins.txt");
    let rendered: String = pins
        .0
        .iter()
        .map(|(name, digest)| format!("{name} {digest:016x}\n"))
        .collect();

    if std::env::var("SKOTIQ_UPDATE_PINS").as_deref() == Ok("1") {
        std::fs::create_dir_all(path.parent().expect("pins dir")).expect("pins dir");
        std::fs::write(&path, rendered).expect("pin file writes");
        return;
    }

    let pinned = std::fs::read_to_string(&path).expect("tests/pins/output_pins.txt");
    let pinned: BTreeMap<&str, &str> = pinned
        .lines()
        .filter_map(|line| line.rsplit_once(' '))
        .collect();
    let mut moved = Vec::new();
    for (name, digest) in &pins.0 {
        let now = format!("{digest:016x}");
        match pinned.get(name.as_str()) {
            Some(&was) if was == now => {}
            Some(&was) => moved.push(format!("{name}: pinned {was}, now {now}")),
            None => moved.push(format!("{name}: not pinned, now {now}")),
        }
    }
    for name in pinned.keys() {
        if !pins.0.contains_key(*name) {
            moved.push(format!("{name}: pinned but no longer produced"));
        }
    }
    assert!(
        moved.is_empty(),
        "{} output(s) moved:\n{}",
        moved.len(),
        moved.join("\n")
    );
}
