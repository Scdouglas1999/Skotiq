use super::*;
use skotiq_imaging::BayerPattern;

/// Serializes every test that touches the process-global `LIVE_STACKER`
/// singleton so they don't clobber each other's session under `cargo test`'s
/// parallel harness. Tests that only exercise pure parsing don't need it.
static SINGLETON_TEST_LOCK: Mutex<()> = Mutex::new(());

fn singleton_guard() -> std::sync::MutexGuard<'static, ()> {
    SINGLETON_TEST_LOCK
        .lock()
        .unwrap_or_else(|p| p.into_inner())
}

const IMG_W: u32 = 512;
const IMG_H: u32 = 512;

/// A mono session with the settings the app starts from.
fn config() -> ApiLiveStackingConfig {
    ApiLiveStackingConfig {
        framing: None,
        temporal_flat_reference: None,
        sigma_clip_enabled: true,
        sigma_clip_threshold: 2.5,
        max_match_stars: 100,
        match_radius_px: 50.0,
        match_flux_tolerance: 0.7,
        min_matched_pairs: 5,
        max_alignment_residual_px: 2.0,
        max_alignment_residual_hfr: 0.0,
        star_detection_sigma: 4.0,
        star_detection_min_snr: 8.0,
        sensor_mode: SensorMode::Mono,
        bayer_pattern: None,
        demosaic_quality: DebayerAlgorithm::Bilinear,
    }
}

/// Config for the end-to-end ingest tests.
///
/// `min_matched_pairs: 0` makes [`LiveStacker::new`]/`add_frame` accept a
/// frame regardless of how many stars its detector finds. This deliberately
/// decouples these *bridge-wiring* tests (which verify config parsing, the
/// CFA→RGB debayer-on-ingest path, and channel propagation) from the
/// imaging crate's star-detection tuning — alignment quality is exercised by
/// the imaging crate's own stacker tests, not here. It is a legitimate
/// public-API value (the field is `u32`), not a test-only backdoor.
fn base_config() -> ApiLiveStackingConfig {
    ApiLiveStackingConfig {
        min_matched_pairs: 0,
        ..config()
    }
}

/// Build a synthetic single-channel U16 frame: a low-noise background with
/// a few bright, well-separated bright blobs. The blobs make the frame
/// non-uniform (so a CFA mosaic of it debayers to a non-trivial RGB image)
/// without depending on the detector accepting them.
fn make_star_plane(width: u32, height: u32) -> Vec<u16> {
    let w = width as usize;
    let h = height as usize;
    let bg = 1000u16;
    let mut data = vec![bg; w * h];

    // Deterministic low-amplitude background texture.
    for (i, pixel) in data.iter_mut().enumerate() {
        let n = ((i as u64).wrapping_mul(1103515245).wrapping_add(12345) >> 16) & 0xFF;
        let noise = (n as i32 - 128) / 8; // ~[-16, 16] ADU
        *pixel = (bg as i32 + noise).clamp(0, 65535) as u16;
    }

    // A handful of bright Gaussian blobs.
    let blobs = [
        (40.0, 40.0, 40000.0),
        (120.0, 60.0, 35000.0),
        (200.0, 50.0, 38000.0),
        (60.0, 140.0, 30000.0),
        (160.0, 150.0, 36000.0),
    ];
    for &(sx, sy, brightness) in &blobs {
        let radius = 8i32;
        let sigma = 2.5;
        for dy in -radius..=radius {
            for dx in -radius..=radius {
                let px = sx as i32 + dx;
                let py = sy as i32 + dy;
                if px < 0 || px >= width as i32 || py < 0 || py >= height as i32 {
                    continue;
                }
                let dist_sq = (dx * dx + dy * dy) as f64;
                let gauss = (-dist_sq / (2.0 * sigma * sigma)).exp();
                let idx = py as usize * w + px as usize;
                data[idx] = (data[idx] as u32 + (brightness * gauss) as u32).min(65535) as u16;
            }
        }
    }

    data
}

#[test]
fn config_keeps_the_sensor_mode_and_parses_the_pattern() {
    let cfg = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Osc,
        bayer_pattern: Some("grbg".to_string()),
        ..config()
    };
    let native: LiveStackConfig = stacker_config(&cfg).expect("valid osc config parses");
    assert_eq!(native.sensor_mode, SensorMode::Osc);
    assert_eq!(
        native.bayer_pattern,
        Some(ColorFilterArray::Bayer(BayerPattern::Grbg))
    );

    // "auto" is its own first-class mode (debayer only when a pattern
    // resolves), distinct from OSC (which requires one).
    let auto = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Auto,
        ..config()
    };
    let native: LiveStackConfig = stacker_config(&auto).expect("auto parses");
    assert_eq!(native.sensor_mode, SensorMode::Auto);
    assert_eq!(native.bayer_pattern, None);
}

#[test]
fn config_invalid_bayer_pattern_is_error() {
    let cfg = ApiLiveStackingConfig {
        bayer_pattern: Some("xyzw".to_string()),
        ..config()
    };
    let err = stacker_config(&cfg).expect_err("invalid pattern must error");
    assert!(err.to_string().contains("Bayer pattern"), "got: {err}");
}

// OSC-without-pattern (in-memory ingest)

#[test]
fn osc_start_from_data_without_pattern_is_error() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None); // ensure clean slate

    let cfg = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Osc,
        bayer_pattern: None,
        ..base_config()
    };
    let data = make_star_plane(IMG_W, IMG_H);
    let err = api_stacking_start_from_data(None, IMG_W, IMG_H, data, 0.0, cfg)
        .expect_err("OSC without resolvable pattern must error");
    assert!(
        err.to_string()
            .contains("OSC declared but no Bayer pattern resolvable"),
        "got: {err}"
    );
    // Nothing should have been installed.
    assert!(
        !api_stacking_is_active(),
        "failed start must not leave a session"
    );
}

// RGB round-trip

/// A small, fully-specified RGGB CFA where each color site holds a distinct
/// ADU so we can predict the demosaiced RGB at a known pixel exactly.
/// Layout (RGGB): row0 = R G R G, row1 = G B G B, ...
/// R sites = 1000, G sites = 500, B sites = 100.
fn uniform_rggb_cfa(width: usize, height: usize) -> Vec<u16> {
    let mut pixels = vec![0u16; width * height];
    for y in 0..height {
        for x in 0..width {
            pixels[y * width + x] = match BayerPattern::Rggb.color_at(x, y) {
                skotiq_imaging::BayerColor::Red => 1000,
                skotiq_imaging::BayerColor::Green => 500,
                skotiq_imaging::BayerColor::Blue => 100,
            };
        }
    }
    pixels
}

#[test]
fn osc_start_from_data_produces_three_channel_result() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let cfg = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Osc,
        bayer_pattern: Some("RGGB".to_string()),
        demosaic_quality: DebayerAlgorithm::Bilinear,
        ..base_config()
    };

    // A CFA star field: the underlying scene is a mono star plane sampled
    // through an RGGB mosaic, which still yields detectable stars in the
    // luminance proxy after debayering.
    let cfa = make_star_plane(IMG_W, IMG_H);
    api_stacking_start_from_data(None, IMG_W, IMG_H, cfa.clone(), 0.0, cfg)
        .expect("osc start succeeds");

    // The current stack is the debayered reference: 3 channels, same dims.
    let result = api_stacking_get_result(None, None).expect("result available");
    assert_eq!(result.channels, 3, "OSC stack must be 3-channel RGB");
    assert_eq!(result.width, IMG_W);
    assert_eq!(result.height, IMG_H);
    assert_eq!(result.data.len(), (IMG_W * IMG_H * 3) as usize);

    // The stack must equal the canonical debayer of the same CFA exactly —
    // the ingest path debayers with no extra processing on the first frame.
    let reference_rgb = debayer_cfa_to_rgb(
        &ImageData::from_u16(IMG_W, IMG_H, 1, &cfa),
        ColorFilterArray::Bayer(BayerPattern::Rggb),
        DebayerAlgorithm::Bilinear,
    )
    .expect("reference debayer")
    .as_u16()
    .expect("rgb u16");
    assert_eq!(
        result.data, reference_rgb,
        "OSC stack reference must be the canonical debayer of the CFA"
    );

    let _ = api_stacking_stop(None);
}

/// A Fujifilm X-Trans session (its 36-letter cell in the config, as the
/// Stack & Share run passes the reference's `BAYERPAT`) stacks in color.
#[test]
fn osc_start_from_data_with_an_xtrans_cell_stacks_in_color() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);
    const XT3: &str = "GGRGGBGGBGGRBRGRBGGGBGGRGGRGGBRBGBRG";
    let cfg = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Osc,
        bayer_pattern: Some(XT3.to_string()),
        demosaic_quality: DebayerAlgorithm::VNG,
        ..base_config()
    };
    let cfa = make_star_plane(IMG_W, IMG_H);
    api_stacking_start_from_data(None, IMG_W, IMG_H, cfa.clone(), 0.0, cfg)
        .expect("an X-Trans session starts");
    let result = api_stacking_get_result(None, None).expect("result available");
    assert_eq!(result.channels, 3, "an X-Trans stack is RGB");
    let reference_rgb = debayer_cfa_to_rgb(
        &ImageData::from_u16(IMG_W, IMG_H, 1, &cfa),
        ColorFilterArray::parse(XT3).unwrap(),
        DebayerAlgorithm::VNG,
    )
    .expect("reference demosaic")
    .as_u16()
    .expect("rgb u16");
    assert_eq!(result.data, reference_rgb);
    let _ = api_stacking_stop(None);
}

/// Known-pixel RGB check: a uniform RGGB CFA (R=1000, G=500, B=100)
/// debayers to predictable interior values. At an interior *red* site the
/// red channel keeps 1000, green is the cross-average of four 500s (=500),
/// and blue is the diagonal-average of four 100s (=100).
#[test]
fn rggb_known_pixel_debayers_to_expected_rgb() {
    let cfa = uniform_rggb_cfa(8, 8);
    let rgb = debayer_cfa_to_rgb(
        &ImageData::from_u16(8, 8, 1, &cfa),
        ColorFilterArray::Bayer(BayerPattern::Rggb),
        DebayerAlgorithm::Bilinear,
    )
    .expect("debayer")
    .as_u16()
    .expect("u16");

    // Interior red site at (x=2, y=2) — fully surrounded, no edge clamping.
    let site = (2 * 8 + 2) * 3;
    assert_eq!(rgb[site], 1000, "R at red site");
    assert_eq!(
        rgb[site + 1],
        500,
        "G interpolated from four green neighbors"
    );
    assert_eq!(
        rgb[site + 2],
        100,
        "B interpolated from four blue neighbors"
    );
}

#[test]
fn osc_add_frame_from_data_keeps_three_channels() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let cfg = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Osc,
        bayer_pattern: Some("RGGB".to_string()),
        ..base_config()
    };
    let cfa = make_star_plane(IMG_W, IMG_H);
    api_stacking_start_from_data(None, IMG_W, IMG_H, cfa.clone(), 0.0, cfg).expect("osc start");

    // Feeding the identical CFA plane debayers and accumulates as RGB.
    let added =
        api_stacking_add_frame_from_data(None, IMG_W, IMG_H, cfa, 0.0, None).expect("add frame");
    assert_eq!(added.channels, 3, "added OSC frame stays 3-channel");
    assert_eq!(added.data.len(), (IMG_W * IMG_H * 3) as usize);
    assert_eq!(
        added.stats.stacked_frame_count, 2,
        "identical frame aligns and stacks"
    );

    let _ = api_stacking_stop(None);
}

// Mono path is unchanged

#[test]
fn mono_start_from_data_is_single_channel() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let data = make_star_plane(IMG_W, IMG_H);
    api_stacking_start_from_data(None, IMG_W, IMG_H, data.clone(), 0.0, base_config())
        .expect("mono start");

    let result = api_stacking_get_result(None, None).expect("result");
    assert_eq!(result.channels, 1, "mono stack stays single-channel");
    assert_eq!(result.width, IMG_W);
    assert_eq!(result.height, IMG_H);
    assert_eq!(result.data.len(), (IMG_W * IMG_H) as usize);
    // The single-frame stack is the reference frame itself, byte-for-byte.
    assert_eq!(result.data, data);

    let _ = api_stacking_stop(None);
}

// AUTO with no pattern resolves to mono (regression guard)

#[test]
fn auto_start_from_data_without_pattern_is_mono() {
    // The default Stack-and-Share config is `SensorMode::Auto`. On a
    // monochrome session (a raw u16 buffer carries no BAYERPAT and the
    // config has no override) AUTO must stack as MONO, not error. This is
    // the default mono Stack-and-Share path; collapsing auto into osc
    // bricks it.
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let cfg = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Auto,
        bayer_pattern: None,
        ..base_config()
    };
    let data = make_star_plane(IMG_W, IMG_H);
    api_stacking_start_from_data(None, IMG_W, IMG_H, data.clone(), 0.0, cfg)
        .expect("auto without pattern must stack as mono, not error");

    let result = api_stacking_get_result(None, None).expect("result");
    assert_eq!(result.channels, 1, "auto+no-pattern stacks as mono");
    assert_eq!(result.data.len(), (IMG_W * IMG_H) as usize);
    assert_eq!(result.data, data, "mono reference is byte-for-byte");

    let _ = api_stacking_stop(None);
}

#[test]
fn auto_start_from_data_with_pattern_debayers_to_color() {
    // The complement: AUTO *with* an explicit override does debayer.
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let cfg = ApiLiveStackingConfig {
        sensor_mode: SensorMode::Auto,
        bayer_pattern: Some("RGGB".to_string()),
        ..base_config()
    };
    let cfa = make_star_plane(IMG_W, IMG_H);
    api_stacking_start_from_data(None, IMG_W, IMG_H, cfa, 0.0, cfg).expect("auto+pattern start");

    let result = api_stacking_get_result(None, None).expect("result");
    assert_eq!(result.channels, 3, "auto+pattern debayers to RGB");
    assert_eq!(result.data.len(), (IMG_W * IMG_H * 3) as usize);

    let _ = api_stacking_stop(None);
}

// Every demosaic algorithm ingests end-to-end (geometry guard)

/// SuperPixel halves resolution; Bilinear/VNG keep it. Each must produce an
/// integrated result whose declared dimensions and buffer length are
/// self-consistent — guarding against assuming the input CFA size for an
/// algorithm that changes geometry.
#[test]
fn every_demosaic_quality_ingests_with_consistent_geometry() {
    for quality in [
        DebayerAlgorithm::Bilinear,
        DebayerAlgorithm::VNG,
        DebayerAlgorithm::SuperPixel,
    ] {
        let _g = singleton_guard();
        let _ = api_stacking_stop(None);

        let cfg = ApiLiveStackingConfig {
            sensor_mode: SensorMode::Osc,
            bayer_pattern: Some("RGGB".to_string()),
            demosaic_quality: quality,
            ..base_config()
        };
        let cfa = make_star_plane(IMG_W, IMG_H);
        api_stacking_start_from_data(None, IMG_W, IMG_H, cfa, 0.0, cfg)
            .unwrap_or_else(|e| panic!("osc start with {quality:?} failed: {e}"));

        let result = api_stacking_get_result(None, None).expect("result");
        assert_eq!(result.channels, 3, "{quality:?}: OSC result is 3-channel");

        // The declared dims must match the demosaiced output (half for
        // superpixel, full otherwise) and the buffer must be exactly
        // width*height*3.
        let (expect_w, expect_h) = if quality == DebayerAlgorithm::SuperPixel {
            (IMG_W / 2, IMG_H / 2)
        } else {
            (IMG_W, IMG_H)
        };
        assert_eq!(result.width, expect_w, "{quality:?}: width");
        assert_eq!(result.height, expect_h, "{quality:?}: height");
        assert_eq!(
            result.data.len(),
            (result.width * result.height * 3) as usize,
            "{quality:?}: buffer length matches declared 3-channel dims"
        );

        let _ = api_stacking_stop(None);
    }
}

// FITS master

/// Write a single-channel FITS light frame carrying the two keywords the
/// master's header is built from.
fn write_light_frame(path: &std::path::Path, exposure_secs: f64, date_obs: &str) {
    let image = ImageData::from_u16(IMG_W, IMG_H, 1, &make_star_plane(IMG_W, IMG_H));
    let mut header = skotiq_imaging::FitsHeader::new();
    header.set_float("EXPTIME", exposure_secs);
    header.set_string("DATE-OBS", date_obs);
    header.set_string("IMAGETYP", "LIGHT");
    skotiq_imaging::write_fits(path, &image, &header).expect("light frame written");
}

#[test]
fn temporal_flats_use_each_lights_reference_without_flattening_calibrated_inputs_twice() {
    let _guard = singleton_guard();
    let scratch = tempfile::tempdir().unwrap();
    let flat_path = scratch.path().join("flat.fits");
    let file = scratch.path().join("light.fits");
    let calibrated_file = scratch.path().join("calibrated.fits");
    let width = IMG_W as usize;
    let mut flat = vec![20000; (IMG_W * IMG_H) as usize];
    for y in 230..270 {
        flat[y * width + 230..y * width + 270].fill(10000);
    }
    skotiq_imaging::write_fits(
        &flat_path,
        &ImageData::from_u16(IMG_W, IMG_H, 1, &flat),
        &skotiq_imaging::FitsHeader::new(),
    )
    .unwrap();
    let raw = make_star_plane(IMG_W, IMG_H);
    let im = ImageData::from_u16(IMG_W, IMG_H, 1, &raw);
    let mut head = skotiq_imaging::FitsHeader::new();
    skotiq_imaging::write_fits(&file, &im, &head).unwrap();
    head.set_string("CALSTAT", "BDF");
    skotiq_imaging::write_fits(&calibrated_file, &im, &head).unwrap();
    let path = Some(flat_path.to_string_lossy().into_owned());
    let key = Some("Temporal-test".to_string());
    let config = ApiLiveStackingConfig {
        framing: Some("reference".to_string()),
        temporal_flat_reference: path.clone(),
        ..base_config()
    };
    api_stacking_start(
        key.clone(),
        file.to_string_lossy().into_owned(),
        config,
        None,
    )
    .unwrap();
    let sample = 250 * width + 250;
    let start = api_stacking_get_result(key.clone(), None).unwrap();
    assert_eq!(start.data[sample], 2 * raw[sample]);
    let second = api_stacking_add_frame(
        key.clone(),
        calibrated_file.to_string_lossy().into_owned(),
        path,
        None,
    )
    .unwrap();
    assert!((second.data[sample] as f32 - 1.5 * raw[sample] as f32).abs() < 15.);
    let third =
        api_stacking_add_frame_from_data(key.clone(), IMG_W, IMG_H, raw.clone(), 0., None).unwrap();
    assert!((third.data[sample] as f32 - 4. / 3. * raw[sample] as f32).abs() < 15.);
    let named = scratch.path().join("named-flat-light.fits");
    let mut named_header = skotiq_imaging::FitsHeader::new();
    named_header.set_string("FLATFILE", "flat.fits");
    skotiq_imaging::write_fits(&named, &im, &named_header).unwrap();
    let fourth = api_stacking_add_frame(
        key.clone(),
        named.to_string_lossy().into_owned(),
        Some(flat_path.to_string_lossy().into_owned()),
        None,
    )
    .unwrap();
    assert!((fourth.data[sample] as f32 - 1.25 * raw[sample] as f32).abs() < 15.);
    api_stacking_stop(key).unwrap();
}

#[test]
fn local_rgba_renders_the_temporal_sky_preview_and_keeps_linear_means() {
    let _guard = singleton_guard();
    let dir = tempfile::tempdir().unwrap();
    let flat = dir.path().join("flat.fits");
    let (w, h) = (256, 256);
    skotiq_imaging::write_fits(
        &flat,
        &ImageData::from_u16(w, h, 1, &vec![20000; (w * h) as usize]),
        &skotiq_imaging::FitsHeader::new(),
    )
    .unwrap();
    let flat = Some(flat.to_string_lossy().into_owned());
    let key = Some("sky-parity".to_string());
    let stars = make_star_plane(w, h);
    let exposure = |sky: f64| {
        stars
            .iter()
            .enumerate()
            .map(|(i, &s)| {
                let x = (i % w as usize) as f64 - 142.0;
                let y = (i / w as usize) as f64 - 201.0;
                let dust = 0.16 * (-(x * x + y * y) / 430.0).exp();
                (f64::from(s) - 1000.0 + sky * (1.0 - dust)).round() as u16
            })
            .collect::<Vec<_>>()
    };
    let levels = [450.0, 610.0, 1190.0, 960.0, 890.0, 530.0, 820.0];
    let count = 20;
    api_stacking_start_from_data(
        key.clone(),
        w,
        h,
        exposure(levels[0]),
        0.0,
        ApiLiveStackingConfig {
            framing: Some("reference".to_string()),
            temporal_flat_reference: flat.clone(),
            ..base_config()
        },
    )
    .unwrap();
    for n in 1..count {
        api_stacking_add_frame_from_data(
            key.clone(),
            w,
            h,
            exposure(levels[n % levels.len()]),
            0.0,
            flat.clone(),
        )
        .unwrap();
    }
    let (_, slot) = acquire_registry().get_handle(key.as_deref()).unwrap();
    let (preview, linear) = {
        let stack = slot.lock_stacker();
        (
            stack.get_current_preview_f32().0,
            stack.get_current_stack_f32().0,
        )
    };
    assert!(preview
        .iter()
        .zip(&linear)
        .any(|(p, l)| (p - l).abs() > 5.0));
    let wire = api_stacking_get_result(key.clone(), None).unwrap();
    assert!(preview
        .iter()
        .zip(&wire.data)
        .all(|(&p, &q)| (p - f32::from(q)).abs() <= 1.01));
    let expected = stretch_live_stack_f32_preview(w, h, 1, &preview, count as u32, 128).unwrap();
    let local = api_stacking_render_preview_rgba(key.clone(), 128).unwrap();
    assert_eq!(local.rgba, expected.rgba);
    assert_eq!(slot.lock_stacker().get_current_stack_f32().0, linear);
    api_stacking_stop(key).unwrap();
}

#[test]
fn matched_master_dark_removes_its_own_pedestal_and_preserves_faint_linear_samples() {
    let scratch = tempfile::tempdir().unwrap();
    let dark_path = scratch.path().join("master-dark.fits");
    let mut header = skotiq_imaging::FitsHeader::new();
    header.set_float("PEDESTAL", 5.0);
    skotiq_imaging::write_fits(
        &dark_path,
        &ImageData::from_u16(2, 1, 1, &[105, 115]),
        &header,
    )
    .unwrap();
    let flat = Some("flat.fits");
    let path = dark_path.to_str();
    let mut models = LiveTemporalFlats::default();
    let image = ImageData::from_u16(2, 1, 1, &[98, 140]);
    let light_header = skotiq_imaging::FitsHeader::new();
    let calibrated = models.subtract_dark(image.clone(), raw_dark_path(&light_header, flat, path));
    assert_eq!(calibrated.samples_f32(), vec![-2.0, 30.0]);
    for mark in ["CALSTAT", "DARKFILE", "BIASFILE", "FLATFILE"] {
        let mut header = light_header.clone();
        header.set_string(mark, "previous");
        assert!(raw_dark_path(&header, flat, path).is_none());
    }
    assert!(raw_dark_path(&light_header, None, path).is_none());
    let incompatible = ImageData::from_u16(1, 1, 1, &[77]);
    assert_eq!(
        models.subtract_dark(incompatible, path).samples_f32(),
        vec![77.0]
    );
}

#[test]
fn framing_tracks_the_same_view_in_results_local_darkroom_and_wcs_master() {
    let _guard = singleton_guard();
    let dir = tempfile::tempdir().unwrap();
    let key = Some("Framing-test".to_owned());
    let (w, h) = (256_u32, 256_u32);
    let samples = make_star_plane(w, h);
    let mut head = skotiq_imaging::FitsHeader::new();
    head.set_float("CRPIX1", 128.75);
    head.set_float("CRPIX2", 126.5);
    head.set_float("CRVAL1", 141.41);
    head.set_string("CTYPE1", "RA---TAN-SIP");
    head.set_float("A_2_0", 0.00012);
    let reference = dir.path().join("reference.fits");
    skotiq_imaging::write_fits(&reference, &ImageData::from_u16(w, h, 1, &samples), &head).unwrap();
    api_stacking_start(
        key.clone(),
        reference.to_string_lossy().into_owned(),
        base_config(),
        None,
    )
    .unwrap();
    let mut shifted = vec![1000; samples.len()];
    for y in 0..h - 11 {
        for x in 0..w - 13 {
            shifted[(y * w + x) as usize] = samples[((y + 11) * w + x + 13) as usize];
        }
    }
    let added = api_stacking_add_frame_from_data(key.clone(), w, h, shifted, 0., None).unwrap();
    let common = api_stacking_get_result(key.clone(), None).unwrap();
    assert!(common.origin_x > 0 && common.origin_y > 0);
    assert_eq!((common.reference_width, common.reference_height), (w, h));
    assert_eq!(
        (added.width, added.height, added.origin_x, added.origin_y),
        (
            common.width,
            common.height,
            common.origin_x,
            common.origin_y
        )
    );
    assert_eq!(added.data, common.data);
    let preview = api_stacking_render_preview_rgba(key.clone(), 0).unwrap();
    assert_eq!(
        (
            preview.width,
            preview.height,
            preview.origin_x,
            preview.origin_y
        ),
        (
            common.width,
            common.height,
            common.origin_x,
            common.origin_y
        )
    );
    let summary = api_stacking_list_filters()
        .into_iter()
        .find(|s| s.filter_key == "Framing-test")
        .unwrap();
    assert_eq!(
        (summary.width, summary.origin_x, summary.reference_width),
        (common.width, common.origin_x, w)
    );
    let saved = dir.path().join("common.fits");
    save_master_fits_for_filter(key.clone(), saved.to_string_lossy().into_owned()).unwrap();
    let (master, header) = skotiq_imaging::read_frame(&saved).unwrap();
    assert_eq!((master.width, master.height), (common.width, common.height));
    assert_eq!(master.as_u16().unwrap(), common.data);
    assert_eq!(
        header.get_float("CRPIX1"),
        Some(128.75 - f64::from(common.origin_x))
    );
    assert_eq!(
        header.get_float("CRPIX2"),
        Some(126.5 - f64::from(common.origin_y))
    );
    assert_eq!(header.get_float("CRVAL1"), Some(141.41));
    assert_eq!(header.get_float("A_2_0"), Some(0.00012));
    let (darkroom, first_id) = live_stack_op_image("Framing-test").unwrap();
    assert_eq!(
        (darkroom.width(), darkroom.height()),
        (common.width, common.height)
    );
    assert_eq!(
        darkroom.header().get_float("CRPIX1"),
        header.get_float("CRPIX1")
    );
    api_stacking_update_config(
        key.clone(),
        ApiLiveStackingConfig {
            framing: Some("reference".to_owned()),
            ..base_config()
        },
    )
    .unwrap();
    let full = api_stacking_get_result(key.clone(), None).unwrap();
    assert_eq!(
        (full.width, full.height, full.origin_x, full.origin_y),
        (w, h, 0, 0)
    );
    assert_eq!(
        full.stats.stacked_frame_count,
        common.stats.stacked_frame_count
    );
    assert!(full.revision > common.revision);
    for y in 0..common.height as usize {
        let start = (common.origin_y as usize + y) * w as usize + common.origin_x as usize;
        let n = common.width as usize;
        assert_eq!(
            &full.data[start..start + n],
            &common.data[y * n..(y + 1) * n]
        );
    }
    let next = api_stacking_render_preview_rgba(key.clone(), 0).unwrap();
    assert_eq!(
        (next.width, next.height, next.origin_x, next.origin_y),
        (w, h, 0, 0)
    );
    let (darkroom, new_id) = live_stack_op_image("Framing-test").unwrap();
    assert_eq!((darkroom.width(), darkroom.height()), (w, h));
    assert_ne!(new_id, first_id);
    api_stacking_stop(key).unwrap();
}

/// Owner decision 8: the master saves as FITS, and its `EXPTIME` /
/// `DATE-OBS` come from the frames the stacker really folded — including
/// the reference frame, which contributes pixels like any other.
#[test]
fn saved_master_sums_the_integration_of_the_frames_it_stacked() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let scratch = tempfile::tempdir().expect("temp dir");
    let dir = scratch.path();
    let reference = dir.join("reference.fits");
    let second = dir.join("second.fits");
    let master = dir.join("master.fits");
    write_light_frame(&reference, 120.0, "2026-08-14T03:25:00");
    // Earlier than the reference: DATE-OBS must follow the clock, not the
    // order the frames were handed to the stacker.
    write_light_frame(&second, 120.0, "2026-08-14T03:22:30");

    api_stacking_start(
        None,
        reference.to_string_lossy().to_string(),
        base_config(),
        None,
    )
    .expect("reference started the stack");
    api_stacking_add_frame(None, second.to_string_lossy().to_string(), None, None)
        .expect("second frame stacked");

    let saved = save_master_fits_for_filter(None, master.to_string_lossy().to_string())
        .expect("master written");
    assert_eq!(saved.stacked_frame_count, 2);
    assert_eq!(saved.total_integration_secs, 240.0);
    assert_eq!(saved.date_obs, "2026-08-14T03:22:30.000");

    let (image, header) = skotiq_imaging::read_frame(&master).expect("master reads back");
    assert_eq!(image.width, IMG_W);
    assert_eq!(header.get_float("EXPTIME"), Some(240.0));
    assert_eq!(
        header.get_string("DATE-OBS"),
        Some("2026-08-14T03:22:30.000")
    );
    assert_eq!(header.get_int("NFRAMES"), Some(2));

    let _ = api_stacking_stop(None);
}

/// The file path is how every capture reaches the live stack (a snapshot,
/// a sequence frame, the host's own feed), so the frame's `FILTER` header
/// is what keeps a frame of another filter out of it.
#[test]
fn a_frame_file_of_another_filter_does_not_enter_the_stack() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let scratch = tempfile::tempdir().expect("temp dir");
    let dir = scratch.path();
    let write = |name: &str, filter: &str| {
        let path = dir.join(name);
        let image = ImageData::from_u16(IMG_W, IMG_H, 1, &make_star_plane(IMG_W, IMG_H));
        let mut header = skotiq_imaging::FitsHeader::new();
        header.set_float("EXPTIME", 60.0);
        header.set_string("FILTER", filter);
        skotiq_imaging::write_fits(&path, &image, &header).expect("light frame written");
        path.to_string_lossy().to_string()
    };
    let reference = write("l1.fits", "L");
    let same = write("l2.fits", "L");
    let other = write("r1.fits", "R");

    let started = api_stacking_start(None, reference, base_config(), None).expect("stack started");
    assert_eq!(started.filter.as_deref(), Some("L"));
    api_stacking_add_frame(None, same, None, None).expect("an L frame stacks");

    let refusal =
        api_stacking_add_frame(None, other, None, None).expect_err("an R frame is left out");
    assert!(
        matches!(&refusal, SkotiqError { kind: crate::error::ErrorKind::LiveStackOtherFilter, message, .. }
            if message.starts_with(skotiq_imaging::stacking::OTHER_FILTER_REFUSAL)),
        "unexpected refusal: {refusal}"
    );
    let stats = api_stacking_get_stats(None).expect("stats");
    assert_eq!(stats.stacked_frame_count, 2);
    assert_eq!(stats.total_frames_attempted, 2);
    assert_eq!(stats.rejected_alignment_failures, 0);
    assert_eq!(stats.other_filter_frames, 1);
    assert_eq!(stats.last_other_filter.as_deref(), Some("R"));

    let _ = api_stacking_stop(None);
}

/// Saving with no stack running fails loudly rather than writing an empty
/// file the operator would mistake for their integration.
#[test]
fn saving_a_master_without_a_stacker_is_an_error() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    let err = save_master_fits_for_filter(
        None,
        std::env::temp_dir()
            .join("sk-no-stack-master.fits")
            .to_string_lossy()
            .to_string(),
    )
    .expect_err("no stacker means no master");
    assert!(
        err.to_string().contains("not initialized"),
        "unexpected error: {err}"
    );
}

#[test]
fn multi_filter_stacks_darkroom_and_progressive_nebula_reveal() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);
    assert!(!api_stacking_is_active());
    assert_eq!(api_stacking_frame_count(), 0);

    // 1. Multi-filter independent accumulation + events + Darkroom live preview.
    let data = make_star_plane(IMG_W, IMG_H);
    api_stacking_start_from_data(
        Some("L".to_string()),
        IMG_W,
        IMG_H,
        data.clone(),
        0.0,
        base_config(),
    )
    .expect("start L");
    api_stacking_start_from_data(
        Some("Ha".to_string()),
        IMG_W,
        IMG_H,
        data.clone(),
        0.0,
        base_config(),
    )
    .expect("start Ha");
    assert!(api_stacking_is_active());
    assert_eq!(api_stacking_list_filters().len(), 2);

    let r_l = api_stacking_add_frame_from_data(
        Some("L".to_string()),
        IMG_W,
        IMG_H,
        data.clone(),
        0.0,
        None,
    )
    .expect("add L frame 2");
    assert_eq!(r_l.filter_key, "L");
    assert_eq!(r_l.stats.stacked_frame_count, 2);
    assert!(r_l.last_event.as_ref().is_some_and(|e| e.accepted));

    // Direct Darkroom preview & auto-draft over in-memory live stack.
    crate::host::install_hooks();
    let reg_json = crate::api::darkroom::entrypoints::api_darkroom_registry(
        serde_json::json!({
            "liveStackKey": "Ha",
            "recipeId": "live-ha",
        })
        .to_string(),
    )
    .expect("darkroom registry over live stack");
    let reg_val: serde_json::Value = serde_json::from_str(&reg_json).unwrap();
    assert!(reg_val["draft"].is_object());

    let preview = crate::api::darkroom::entrypoints::api_darkroom_render_preview(
        serde_json::json!({
            "id": "live-ha",
            "schemaVersion": 1,
            "baseMasterRef": "livestack:Ha",
            "createdBy": "user",
            "steps": [],
        })
        .to_string(),
        serde_json::json!({
            "liveStackKey": "Ha",
            "maxDimension": 256,
            "encoding": "auto",
        })
        .to_string(),
    )
    .expect("darkroom preview over live stack");
    assert_eq!(
        preview.rgba.len(),
        (preview.width * preview.height * 4) as usize
    );

    // 2. Progressive F32 EAA stretch reveals faint nebula buried in noise + 140 ADU LP gradient.
    let _ = api_stacking_stop(None);
    let make_noisy_nebula_sub = |seed: u64| -> Vec<u16> {
        let w = IMG_W as usize;
        let h = IMG_H as usize;
        let mut plane = vec![1000.0_f64; w * h];
        let mut state = seed
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        let mut next_gauss = || -> f64 {
            let mut s = 0.0_f64;
            for _ in 0..6 {
                state = state
                    .wrapping_mul(6364136223846793005)
                    .wrapping_add(1442695040888963407);
                s += ((state >> 33) as f64) / ((1u64 << 31) as f64);
            }
            (s - 3.0) * std::f64::consts::SQRT_2
        };
        let cx = (IMG_W / 2) as f64;
        let cy = (IMG_H / 2) as f64;
        for y in 0..h {
            for x in 0..w {
                let grad = 140.0 * (x as f64 / IMG_W as f64 - 0.5);
                let dx = x as f64 - cx;
                let dy = y as f64 - cy;
                let nebula = if dx * dx + dy * dy <= 36.0 * 36.0 {
                    18.0
                } else {
                    0.0
                };
                plane[y * w + x] =
                    (1000.0 + grad + nebula + next_gauss() * 26.0).clamp(0.0, 65535.0);
            }
        }
        let stars = [
            (40.0, 40.0, 40000.0),
            (120.0, 60.0, 35000.0),
            (200.0, 50.0, 38000.0),
            (60.0, 140.0, 30000.0),
            (160.0, 150.0, 36000.0),
            (420.0, 400.0, 32000.0),
            (380.0, 110.0, 34000.0),
        ];
        for &(sx, sy, brightness) in &stars {
            for dy in -8i32..=8 {
                for dx in -8i32..=8 {
                    let px = sx as i32 + dx;
                    let py = sy as i32 + dy;
                    if px >= 0 && px < IMG_W as i32 && py >= 0 && py < IMG_H as i32 {
                        let dist_sq = (dx * dx + dy * dy) as f64;
                        let g = (-dist_sq / (2.0 * 2.5 * 2.5)).exp();
                        plane[py as usize * w + px as usize] =
                            (plane[py as usize * w + px as usize] + brightness * g).min(65535.0);
                    }
                }
            }
        }
        plane.into_iter().map(|v| v.round() as u16).collect()
    };

    let measure_contrast = |p: &ApiStretchedPreview| -> f64 {
        let w = p.width as usize;
        let cx = w / 2;
        let cy = (p.height as usize) / 2;
        let mut neb = 0.0;
        let mut n = 0;
        for dy in -12isize..=12 {
            for dx in -12isize..=12 {
                neb += p.rgba[((cy as isize + dy) as usize * w + (cx as isize + dx) as usize) * 4]
                    as f64;
                n += 1;
            }
        }
        let mut sky = 0.0;
        let mut sn = 0;
        for y_off in [cy - 90, cy + 90] {
            for dy in -12isize..=12 {
                for dx in -12isize..=12 {
                    sky += p.rgba
                        [((y_off as isize + dy) as usize * w + (cx as isize + dx) as usize) * 4]
                        as f64;
                    sn += 1;
                }
            }
        }
        (neb / n as f64) - (sky / sn as f64)
    };

    let mut cfg = base_config();
    cfg.sigma_clip_enabled = false;
    api_stacking_start_from_data(
        Some("OIII".to_string()),
        IMG_W,
        IMG_H,
        make_noisy_nebula_sub(1),
        0.0,
        cfg,
    )
    .expect("start OIII");
    let c1 = measure_contrast(
        &api_stacking_render_preview_rgba(Some("OIII".to_string()), 0).expect("p1"),
    );

    for i in 2..=4u64 {
        api_stacking_add_frame_from_data(
            Some("OIII".to_string()),
            IMG_W,
            IMG_H,
            make_noisy_nebula_sub(i),
            0.0,
            None,
        )
        .expect("add");
    }
    let c4 = measure_contrast(
        &api_stacking_render_preview_rgba(Some("OIII".to_string()), 0).expect("p4"),
    );

    for i in 5..=16u64 {
        api_stacking_add_frame_from_data(
            Some("OIII".to_string()),
            IMG_W,
            IMG_H,
            make_noisy_nebula_sub(i),
            0.0,
            None,
        )
        .expect("add");
    }
    let c16 = measure_contrast(
        &api_stacking_render_preview_rgba(Some("OIII".to_string()), 0).expect("p16"),
    );

    assert!(c4 > c1 * 1.4, "c4={c4:.1} vs c1={c1:.1}");
    assert!(c16 > c4 * 1.35, "c16={c16:.1} vs c4={c4:.1}");

    api_stacking_stop(None).expect("stop");
    assert!(!api_stacking_is_active());
    assert_eq!(api_stacking_frame_count(), 0);
}

#[test]
fn stretch_maps_an_hdr_sky_pedestal_above_the_16bit_range() {
    // A flat plane takes the linear fallback. The repeating structure gives
    // this HDR sky a nonzero noise estimate and exercises the adaptive curve.
    let w = 64u32;
    let h = 64u32;
    let mut hdr = vec![0.0f32; (w * h) as usize];
    for y in 0..h as usize {
        for x in 0..w as usize {
            hdr[y * w as usize + x] = 90_000.0 + (x % 5) as f32 * 10.0;
        }
    }
    let preview = stretch_live_stack_f32_preview(w, h, 1, &hdr, 1, 0)
        .expect("HDR pedestal above 65535 must render");
    assert_eq!(preview.width, w);
    assert_eq!(preview.height, h);
    assert_eq!(preview.rgba.len(), (w * h * 4) as usize);

    let mut levels: Vec<u8> = preview.rgba.iter().step_by(4).copied().collect();
    levels.sort_unstable();
    let mid = levels[levels.len() / 2];
    assert!(
        (20..=70).contains(&mid),
        "sky must map near the 0.14 shadow target, got median byte {mid}"
    );
    assert!(
        levels[levels.len() - 1] >= 250,
        "the bright end of the pedestal must reach the white point, got {}",
        levels[levels.len() - 1]
    );
}

#[test]
fn buffer_length_mismatch_and_filter_alias_routing_behave_safely() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);

    // Short buffer rejected cleanly instead of panicking inside ingest/from_u16.
    let err = api_stacking_start_from_data(
        Some("Ha".to_string()),
        IMG_W,
        IMG_H,
        vec![0u16; 10],
        0.0,
        base_config(),
    )
    .expect_err("short buffer must be rejected on start");
    assert!(err.to_string().contains("Invalid image dimensions"));

    let dir = std::env::temp_dir().join(format!("sk-livestack-alias-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();

    let plane = make_star_plane(IMG_W, IMG_H);
    let image = ImageData::from_u16(IMG_W, IMG_H, 1, &plane);
    let write_with_filter = |name: &str, filter: Option<&str>| {
        let p = dir.join(name);
        let mut h = skotiq_imaging::FitsHeader::new();
        h.set_float("EXPTIME", 60.0);
        if let Some(f) = filter {
            h.set_string("FILTER", f);
        }
        skotiq_imaging::write_fits(&p, &image, &h).unwrap();
        p.to_string_lossy().to_string()
    };

    let ref_ha = write_with_filter("ref_ha.fits", Some("Ha"));
    let alias_ha = write_with_filter("sub_halpha.fits", Some("H-alpha"));
    let headerless = write_with_filter("sub_nohdr.fits", None);
    let wrong_oiii = write_with_filter("sub_oiii.fits", Some("OIII"));

    api_stacking_start(Some("Ha".to_string()), ref_ha, base_config(), None).expect("start Ha slot");

    // Short buffer rejected on add_frame_from_data too.
    let add_err = api_stacking_add_frame_from_data(
        Some("Ha".to_string()),
        IMG_W,
        IMG_H,
        vec![0u16; 4],
        0.0,
        None,
    )
    .expect_err("short buffer must be rejected on add");
    assert!(add_err.to_string().contains("Invalid frame dimensions"));

    // Alias FITS ("H-alpha") and headerless FITS targeting explicit "Ha" slot succeed.
    let r2 = api_stacking_add_frame(Some("Ha".to_string()), alias_ha, None, None)
        .expect("H-alpha alias must align with Ha slot");
    assert_eq!(r2.stats.stacked_frame_count, 2);

    let r3 = api_stacking_add_frame(Some("Ha".to_string()), headerless, None, None)
        .expect("headerless FITS explicitly routed to Ha slot must stack");
    assert_eq!(r3.stats.stacked_frame_count, 3);

    // Different band ("OIII") must still be rejected even when explicitly routed to "Ha".
    let err_oiii = api_stacking_add_frame(Some("Ha".to_string()), wrong_oiii, None, None)
        .expect_err("OIII frame must not enter Ha stack");
    assert!(err_oiii.to_string().contains("OIII"));

    // Case-insensitive and alias lookup works for update_config and stop_for_filter.
    api_stacking_update_config(Some("ha".to_string()), base_config())
        .expect("case-insensitive update_config must succeed");
    api_stacking_stop(Some("H-alpha".to_string()))
        .expect("alias stop_for_filter must stop Ha slot");
    assert!(!api_stacking_is_active());

    let _ = std::fs::remove_dir_all(&dir);
}

/// A frame the stacker leaves out is raised by its kind; it reads as the
/// image error it was raised as before, so logs and the GUI read the same.
#[test]
fn a_left_out_frame_is_raised_by_its_kind() {
    use crate::error::ErrorKind;
    use skotiq_imaging::stacking::{FrameRefusal, FrameRefusalKind};
    let refusal = |kind, message: &str| {
        frame_refused(FrameRefusal {
            kind,
            message: message.to_string(),
        })
    };
    let misaligned = refusal(
        FrameRefusalKind::Misaligned,
        "Inconsistent star matches for alignment: 3 of 9 agree on one transform, 5 required",
    );
    assert!(matches!(
        &misaligned,
        SkotiqError {
            kind: ErrorKind::LiveStackMisaligned,
            ..
        }
    ));
    assert_eq!(
        misaligned.to_string(),
        "Image error: Inconsistent star matches for alignment: 3 of 9 agree on one transform, \
         5 required"
    );
    assert!(matches!(
        refusal(
            FrameRefusalKind::OtherFilter,
            "Frame of another filter not stacked: x"
        ),
        SkotiqError {
            kind: ErrorKind::LiveStackOtherFilter,
            ..
        }
    ));
    assert!(matches!(
        refusal(FrameRefusalKind::Incompatible, "Frame dimensions 2x2 don't match"),
        SkotiqError { kind: crate::error::ErrorKind::Image, message: m, .. } if m == "Frame dimensions 2x2 don't match"
    ));
}

#[test]
fn a_frame_file_that_cannot_be_read_is_raised_as_unreadable() {
    let error = api_stacking_add_frame(
        None,
        "/nonexistent/skotiq/frame.fits".to_string(),
        None,
        None,
    )
    .expect_err("no such file");
    assert!(
        matches!(&error, SkotiqError { kind: crate::error::ErrorKind::LiveStackUnreadable, message, .. }
            if message.starts_with("Failed to read frame image: ")),
        "{error:?}"
    );
    assert!(error
        .to_string()
        .starts_with("Image error: Failed to read frame image: "));
}

const TOO_FEW_STARS_FIXTURE: &str = "ffi_replies/live_stack_too_few_reference_stars.json";

/// `test_fixtures/ffi_replies/live_stack_too_few_reference_stars.json`: the
/// refusal a reference with too few stars is raised as, with the counts its
/// message carries. The app reads the counts back from the message, held to
/// this sample. Regenerate with `SKOTIQ_WRITE_FIXTURES=1 cargo test -p
/// skotiq_bridge too_few_reference_stars`.
#[test]
fn a_reference_with_too_few_stars_is_refused_with_both_counts() {
    let error = stack_not_started(StackerStartError::TooFewReferenceStars {
        detected: 3,
        required: 8,
    });
    let SkotiqError {
        kind: ErrorKind::LiveStackTooFewReferenceStars,
        message,
        ..
    } = &error
    else {
        panic!("{error:?}");
    };
    let sample = serde_json::json!({
        "message": message,
        "detectedStars": 3,
        "requiredStars": 8,
    });
    skotiq_wire_fixtures::pin_json(
        TOO_FEW_STARS_FIXTURE,
        &sample,
        "the too-few-stars refusal changed; regenerate the fixture and update the app's reader",
    );
    assert_eq!(
        error.to_string(),
        "Image error: Failed to initialize stacker: Reference frame has only 3 stars, need at \
         least 8 for alignment"
    );
}

#[test]
fn a_starless_reference_does_not_start_the_stack() {
    let _guard = singleton_guard();
    let blank = vec![1000u16; (IMG_W * IMG_H) as usize];
    let error = api_stacking_start_from_data(None, IMG_W, IMG_H, blank, 0.0, config())
        .expect_err("no stars");
    assert!(
        matches!(&error, SkotiqError { kind: ErrorKind::LiveStackTooFewReferenceStars, message, .. }
            if message == "Failed to initialize stacker: Reference frame has only 0 stars, need \
                           at least 5 for alignment"),
        "{error:?}"
    );
    assert!(matches!(
        stack_not_started(StackerStartError::Unusable("Reference frame is empty".into())),
        SkotiqError { kind: crate::error::ErrorKind::Image, message: m, .. } if m == "Failed to initialize stacker: Reference frame is empty"
    ));
}

#[test]
fn color_preview_accepts_repeated_mono_slots_and_bounds_the_display() {
    let _guard = singleton_guard();
    let _ = api_stacking_stop(None);
    api_stacking_start_from_data(
        Some("R".into()),
        256,
        192,
        make_star_plane(256, 192),
        0.0,
        base_config(),
    )
    .unwrap();
    let render = |red: &str, lum: Option<&str>, dim| {
        api_stacking_render_color_preview(
            red.into(),
            "R".into(),
            "R".into(),
            lum.map(str::to_owned),
            dim,
        )
    };
    let original = api_stacking_get_result(Some("R".into()), None).unwrap();
    assert!(render("R", None, 0).is_err());
    assert!(render("R", None, 2049).is_err());
    assert!(render("", None, 64).is_err());
    assert!(render("R", Some("missing"), 64).is_err());
    let image = render("R", Some("R"), 64).unwrap();
    assert_eq!(image.channels, 3);
    assert_eq!((image.reference_width, image.reference_height), (256, 192));
    assert_eq!(image.width.max(image.height), 64);
    assert_eq!(
        image.rgba.len(),
        image.width as usize * image.height as usize * 4
    );
    assert!(image
        .rgba
        .as_chunks::<4>()
        .0
        .iter()
        .all(|p| p[0] == p[1] && p[1] == p[2] && p[3] == 255));
    assert_eq!(render("R", Some("R"), 64).unwrap().rgba, image.rgba);
    let current = api_stacking_get_result(Some("R".into()), None).unwrap();
    assert_eq!(current.revision, original.revision);
    assert_eq!(current.data, original.data);
    api_stacking_stop(None).unwrap();
    assert!(render("R", Some("R"), 64).is_err());

    let mut replacement = make_star_plane(256, 192);
    replacement.reverse();
    api_stacking_start_from_data(Some("R".into()), 256, 192, replacement, 0.0, base_config())
        .unwrap();
    assert_ne!(render("R", Some("R"), 64).unwrap().rgba, image.rgba);
    api_stacking_stop(None).unwrap();
}

/// A preview asked for at most 200 px is the stack binned 3 x 3 (512 / 3
/// rounds up to 171), its origin and reference size still in stack pixels;
/// without a limit it is the full stack.
#[test]
fn a_result_with_a_size_limit_is_binned_by_a_whole_factor() {
    let _g = singleton_guard();
    let _ = api_stacking_stop(None);
    api_stacking_start_from_data(
        None,
        IMG_W,
        IMG_H,
        make_star_plane(IMG_W, IMG_H),
        0.0,
        base_config(),
    )
    .expect("start");

    let full = api_stacking_get_result(None, None).expect("full result");
    assert_eq!((full.width, full.height, full.binning), (IMG_W, IMG_H, 1));
    assert_eq!(full.data.len(), (IMG_W * IMG_H) as usize);

    let small = api_stacking_get_result(None, Some(200)).expect("binned result");
    assert_eq!((small.width, small.height, small.binning), (171, 171, 3));
    assert_eq!(small.data.len(), 171 * 171);
    assert_eq!(
        (small.reference_width, small.reference_height),
        (IMG_W, IMG_H)
    );
    let block: u32 = (0..3)
        .flat_map(|y| (0..3).map(move |x| (y, x)))
        .map(|(y, x)| u32::from(full.data[y * IMG_W as usize + x]))
        .sum();
    assert_eq!(u32::from(small.data[0]), (block + 4) / 9);

    let roomy = api_stacking_get_result(None, Some(4096)).expect("no binning needed");
    assert_eq!(roomy.binning, 1);
    assert_eq!(roomy.data, full.data);
    let _ = api_stacking_stop(None);
}
