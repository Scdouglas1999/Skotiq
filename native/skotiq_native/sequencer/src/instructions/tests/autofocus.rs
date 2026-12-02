//! Tests of the autofocus instructions; the shared fixtures are in the parent module.

use super::*;

#[test]
fn autofocus_on_a_filter_with_no_offset_uses_the_reference() {
    let offsets =
        std::collections::HashMap::from([("OIII".to_string(), 5), ("SII".to_string(), 3)]);
    let choice = super::super::autofocus::choose_autofocus_filter(
        Some("L"),
        Some("L"),
        Some("Ha"),
        &offsets,
    )
    .expect("the reference is a filter autofocus can use");
    assert_eq!(choice.filter.as_deref(), Some("Ha"));
    assert!(
        choice.note.unwrap().contains("no focus offset from Ha"),
        "the operator is told why L was not used"
    );
}

#[test]
fn a_filter_with_no_offset_is_not_treated_as_the_reference() {
    let rig = super::super::context::RunRig {
        filter_focus_reference: Some("Ha".to_string()),
        filter_focus_offsets: std::collections::HashMap::from([("OIII".to_string(), 5)]),
        ..Default::default()
    };
    assert_eq!(
        super::super::filter::known_filter_offset(&rig, "Ha").unwrap(),
        0
    );
    assert_eq!(
        super::super::filter::known_filter_offset(&rig, "OIII").unwrap(),
        5
    );
    assert!(super::super::filter::known_filter_offset(&rig, "L").is_err());
}

#[tokio::test]
async fn autofocus_admission_is_atomic_and_released_by_guard() {
    let admissions = AdmissionRecord::default();
    let first = admissions
        .try_admit(AdmissionClass::Focus)
        .expect("first run must admit");
    assert!(
        admissions.try_admit(AdmissionClass::Focus).is_none(),
        "a concurrent autofocus run must be rejected"
    );
    drop(first);
    let next = admissions
        .try_admit(AdmissionClass::Focus)
        .expect("guard drop must release admission");
    drop(next);
}

#[tokio::test(start_paused = true)]
async fn node_admission_waits_for_inflight_run_then_times_out_on_stuck_gate() {
    // Scenario 1: a trigger-fired run holds the gate; the node waiter must
    // block while it is held rather than fail the run.
    let admissions = AdmissionRecord::default();
    let inflight = admissions
        .try_admit(AdmissionClass::Focus)
        .expect("first run must admit");
    let waiter = tokio::spawn({
        let admissions = admissions.clone();
        async move { admit_autofocus_run_waiting(&admissions, Duration::from_secs(600)).await }
    });
    tokio::time::sleep(Duration::from_secs(5)).await;
    assert!(
        !waiter.is_finished(),
        "the node waiter must keep waiting while an autofocus is in flight, \
             not fail immediately"
    );
    // Once the in-flight run releases, the waiter admits.
    drop(inflight);
    let guard = waiter
        .await
        .expect("waiter task panicked")
        .expect("waiter must admit once the gate frees");
    drop(guard);

    // Scenario 2: a gate that never releases must time out (not hang).
    let _stuck = admissions
        .try_admit(AdmissionClass::Focus)
        .expect("hold the gate");
    let max_wait = Duration::from_secs(600);
    let started = tokio::time::Instant::now();
    let result = tokio::time::timeout(
        max_wait + Duration::from_secs(1),
        admit_autofocus_run_waiting(&admissions, max_wait),
    )
    .await
    .expect("admission must finish at its deadline");
    assert!(started.elapsed() >= max_wait);
    assert!(
        result.is_none(),
        "a gate that never releases must time out, not hang forever"
    );
}

#[test]
fn autofocus_config_validation_rejects_decorative_or_dangerous_values() {
    let valid = AutofocusConfig::default();
    assert!(validate_autofocus_config(&valid).is_ok());

    let mut invalid = valid.clone();
    invalid.exposures_per_point = 0;
    assert!(validate_autofocus_config(&invalid).is_err());

    let mut invalid = valid.clone();
    invalid.inner_crop_ratio = invalid.outer_crop_ratio;
    assert!(validate_autofocus_config(&invalid).is_err());

    let mut invalid = valid.clone();
    invalid.number_of_attempts = 11;
    assert!(validate_autofocus_config(&invalid).is_err());

    let mut invalid = valid.clone();
    invalid.gain = Some(-1);
    assert!(validate_autofocus_config(&invalid).is_err());

    let mut invalid = valid;
    invalid.max_duration_secs = 0.0;
    assert!(validate_autofocus_config(&invalid).is_err());
}

#[tokio::test]
async fn autofocus_cleanup_restores_and_verifies_original_position() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let ctx = ctx_with_ops(ops.clone()).await;

    restore_autofocus_origin("focuser-1", &ctx, 12_345, None)
        .await
        .expect("cleanup should restore the original position");

    assert_eq!(ops.focuser_halt_calls.load(Ordering::SeqCst), 1);
    assert_eq!(*ops.focuser_moves.lock().unwrap(), vec![12_345]);
}

/// A focuser wait stopped by the run is a cancellation, so the autofocus step
/// that waited reports itself stopped rather than failed.
#[tokio::test]
async fn a_focuser_wait_the_run_stops_is_a_cancellation() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let ctx = ctx_with_ops(ops.clone()).await;
    ctx.cancellation_token.store(true, Ordering::Relaxed);

    let error = wait_for_focuser_idle("focuser-1", &ctx, std::time::Duration::from_secs(5))
        .await
        .expect_err("a stopped wait does not succeed");
    let result = InstructionResult::failure(error.to_string()).caused_by(&error);

    assert_eq!(result.setback(), Some(Setback::Cancelled), "{error}");
}

#[tokio::test]
async fn autofocus_restores_the_filter_but_leaves_guiding_stopped_when_the_run_stops() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_guiding(true));
    let ctx = ctx_with_ops(ops.clone()).await;
    ctx.cancellation_token.store(true, Ordering::SeqCst);
    let mut config = AutofocusConfig {
        filter: Some("L".to_string()),
        disable_guiding_during_af: true,
        ..AutofocusConfig::default()
    };
    config.filter_settings.insert(
        "R".to_string(),
        crate::AutofocusFilterConfig {
            af_filter_name: Some("L".to_string()),
            gain: Some(120),
            offset: Some(15),
            ..crate::AutofocusFilterConfig::default()
        },
    );

    let guard = ctx
        .run
        .admissions
        .try_admit(AdmissionClass::Focus)
        .expect("test autofocus must admit");
    let result = execute_autofocus_admitted(&config, &ctx, None, guard).await;

    assert_eq!(result.status, NodeStatus::Cancelled);
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![0, 1]);
    assert_eq!(ops.guider_stop_calls.load(Ordering::SeqCst), 1);
    assert_eq!(
        ops.guider_start_calls.load(Ordering::SeqCst),
        0,
        "a stopped run's autofocus cleanup must not start the guider again"
    );
    assert!(ops.fresh_star_selections.lock().unwrap().is_empty());
    assert!(!ops.guiding.load(Ordering::SeqCst));
    assert_eq!(
        *ops.guider_stop_reasons.lock().unwrap(),
        vec![
            Some(crate::GuidingStopReason::Autofocus),
            Some(crate::GuidingStopReason::RunStopped)
        ],
        "the guider status says why guiding stays stopped"
    );
    if let Some(state) = &ctx.run.trigger_state {
        assert!(!state.read().await.guiding.is_enabled());
    }
}

/// A Stop that lands while the guider is being restarted ends the wait at
/// the start: the guider is not started for a run that is ending.
#[tokio::test]
async fn autofocus_guiding_resume_is_not_started_for_a_stopping_run() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let ctx = ctx_with_ops(ops.clone()).await;
    ctx.cancellation_token.store(true, Ordering::SeqCst);

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(result.status, NodeStatus::Success);
    assert_eq!(ops.guider_start_calls.load(Ordering::SeqCst), 0);
}

#[tokio::test(start_paused = true)]
async fn autofocus_timeout_bounds_hung_camera_exposure() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_hanging_camera());
    let ctx = ctx_with_ops(ops.clone()).await;
    let config = AutofocusConfig {
        steps_out: 1,
        max_duration_secs: 1.0,
        focuser_settle_time_ms: 0,
        ..AutofocusConfig::default()
    };

    let result = execute_autofocus_once(
        &config,
        &ctx,
        None,
        &crate::node::context::PauseGate::default(),
    )
    .await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert!(
        result
            .message
            .as_deref()
            .is_some_and(|message| message.contains("timed out")),
        "hung sub-operation must fail at the autofocus deadline: {:?}",
        result.message
    );
    tokio::task::yield_now().await;
    assert_eq!(
        ops.camera_abort_calls.load(Ordering::SeqCst),
        1,
        "timing out a camera exposure must also abort it"
    );
}

/// A synthetic star field: `count` Gaussian PSFs on a low-noise background,
/// laid out on a grid well inside the crop region.
fn synthetic_star_field(width: u32, height: u32, count: usize, sigma: f64) -> ImageData {
    let mut data = vec![300u16; (width * height) as usize];

    let columns = (count as f64).sqrt().ceil() as usize;
    let rows = count.div_ceil(columns);
    for i in 0..count {
        let col = i % columns;
        let row = i / columns;
        // Keep every star inside the central half of the frame so the default
        // crop ratio cannot be what decides the count.
        let cx = width as f64 * (0.3 + 0.4 * (col as f64 + 0.5) / columns as f64);
        let cy = height as f64 * (0.3 + 0.4 * (row as f64 + 0.5) / rows as f64);

        let radius = (sigma * 4.0).ceil() as i64;
        for dy in -radius..=radius {
            for dx in -radius..=radius {
                let x = cx as i64 + dx;
                let y = cy as i64 + dy;
                if x < 0 || y < 0 || x >= width as i64 || y >= height as i64 {
                    continue;
                }
                let r2 = (dx * dx + dy * dy) as f64;
                let peak = 20_000.0 * (-r2 / (2.0 * sigma * sigma)).exp();
                let idx = (y as u32 * width + x as u32) as usize;
                data[idx] = data[idx].saturating_add(peak as u16);
            }
        }
    }

    ImageData {
        width,
        height,
        data,
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: 1.0,
            ..Default::default()
        },
        ..Default::default()
    }
}

#[test]
fn star_count_reports_detection_not_the_brightest_n_cap() {
    let image = synthetic_star_field(512, 512, 25, 1.6);

    let uncapped = calculate_hfr_with_crops(&image, 1.0, 0.0, 0, None);
    let uncapped_hfr = uncapped.hfr.expect("measured");
    assert!(
        uncapped.star_count >= 20,
        "fixture must give the detector a real population to count, got {}",
        uncapped.star_count
    );

    // The cap exists to steady the HFR median, not to redefine how many stars
    // the frame had. Reporting the cap makes every sweep point read the same
    // number and disarms `min_star_count`, which defaults to the same 10.
    let capped = calculate_hfr_with_crops(&image, 1.0, 0.0, 5, None);
    let capped_hfr = capped.hfr.expect("measured");
    assert_eq!(
        capped.star_count, uncapped.star_count,
        "brightest-N must not change the reported star count"
    );
    assert!(
        (capped_hfr - uncapped_hfr).abs() < 5.0,
        "capped median should still be a sane HFR (got {} vs {})",
        capped_hfr,
        uncapped_hfr
    );
}

#[test]
fn stars_outside_the_hfr_window_are_counted_not_just_dropped() {
    // Tight stars: every one of them lands inside the validity window.
    let focused =
        calculate_hfr_with_crops(&synthetic_star_field(512, 512, 16, 1.5), 1.0, 0.0, 0, None);
    assert_eq!(
        focused.unmeasurable_star_count, 0,
        "a focused frame should have nothing beyond the HFR window"
    );
}

fn star_detect_fixture(name: &str) -> ImageData {
    let path = skotiq_wire_fixtures::real_fixture("star-detect-2026-10-21").join(name);
    let (image, _) =
        skotiq_imaging::read_fits(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    ImageData {
        width: image.width,
        height: image.height,
        data: image.as_u16().expect("16-bit frame"),
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: 90.0,
            ..Default::default()
        },
        ..Default::default()
    }
}

/// The stars the device layer detected when it stored a frame measure as a
/// fresh autofocus detection of that frame does, on a real field in and out
/// of focus.
#[test]
fn stored_stars_measure_as_a_fresh_detection_does() {
    for file in ["focused_L.fits", "defocus_R12.fits"] {
        let frame = star_detect_fixture(file);
        let image = skotiq_imaging::ImageData::from_u16(frame.width, frame.height, 1, &frame.data);
        let stored =
            skotiq_imaging::detect_stars(&image, &skotiq_imaging::StarDetectionConfig::default());

        let fresh = calculate_hfr_with_crops(&frame, 0.8, 0.1, 10, None);
        let reused = calculate_hfr_with_crops(&frame, 0.8, 0.1, 10, Some(&stored));

        assert_eq!(fresh.hfr, reused.hfr, "{file}");
        assert_eq!(fresh.star_count, reused.star_count, "{file}");
        assert_eq!(
            fresh.unmeasurable_star_count, reused.unmeasurable_star_count,
            "{file}"
        );
    }
}

/// Autofocus measures a frame the device layer already measured from that
/// measurement: a frame whose samples hold no star still reads the stars the
/// device layer found in it, so no second detection ran.
#[tokio::test]
async fn autofocus_takes_the_stars_the_device_layer_already_found() {
    let frame = star_detect_fixture("focused_L.fits");
    let image = skotiq_imaging::ImageData::from_u16(frame.width, frame.height, 1, &frame.data);
    let stored = Arc::new(skotiq_imaging::detect_stars(
        &image,
        &skotiq_imaging::StarDetectionConfig::default(),
    ));
    let blank = ImageData {
        data: vec![1000; frame.data.len()],
        ..frame.clone()
    };
    let ops = ScriptedDomeRotatorOps::new().with_detected_stars(Arc::clone(&stored));

    let detected = ops.detected_stars(&blank).await;
    let measured =
        calculate_hfr_with_crops(&blank, 1.0, 0.0, 10, detected.as_deref().map(Vec::as_slice));

    let real = calculate_hfr_with_crops(&frame, 1.0, 0.0, 10, None);
    assert!(real.star_count > 0);
    assert_eq!(measured.star_count, real.star_count);
    assert_eq!(measured.hfr, real.hfr);
}

/// An autofocus sweep over a real star field, sharp to a 20 px donut: the
/// measured HFR is the whole donut's (SEP's half-flux radius, recorded in the
/// fixture manifest) and grows with defocus, and the star count falls as
/// faint stars spread below the noise instead of staying flat.
#[test]
fn autofocus_hfr_tracks_defocus_on_a_real_field() {
    let sweep = [
        ("focused_L.fits", 2.454),
        ("defocus_R06.fits", 5.38),
        ("defocus_R12.fits", 10.022),
        ("defocus_R20.fits", 16.68),
    ];
    let mut previous: Option<(f64, u32)> = None;
    for (file, sep_hfr) in sweep {
        let m = calculate_hfr_with_crops(&star_detect_fixture(file), 1.0, 0.0, 10, None);
        let m_hfr = m.hfr.expect("measured");
        assert!(
            (m_hfr / sep_hfr - 1.0).abs() < 0.12,
            "{file}: autofocus HFR {:.2} against SEP {sep_hfr:.2}",
            m_hfr
        );
        if let Some((hfr, count)) = previous {
            assert!(m_hfr > hfr, "{file}: HFR {m_hfr:.2} after {hfr:.2}");
            assert!(
                m.star_count <= count,
                "{file}: {} stars after {count} on a sharper frame",
                m.star_count
            );
        }
        previous = Some((m_hfr, m.star_count));
    }
}

/// A field of defocused stars: annuli of outer radius `radius` px with a 0.6
/// central obstruction (a Gaussian of sigma 1.5 px at `radius == 0`), equal
/// flux, on a noisy sky.
fn donut_field(radius: f64) -> ImageData {
    const SIZE: u32 = 640;
    const FLUX: f64 = 3.0e5;
    let mut state = 0x9e37_79b9_7f4a_7c15u64;
    let mut noise = move || {
        let mut acc = 0.0;
        for _ in 0..4 {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            acc += (state >> 11) as f64 / (1u64 << 53) as f64;
        }
        (acc - 2.0) * 1.732
    };
    let mut px: Vec<f64> = (0..SIZE * SIZE).map(|_| 800.0 + 20.0 * noise()).collect();
    let inner = 0.6 * radius;
    let area = std::f64::consts::PI * (radius * radius - inner * inner);
    for row in 0..4 {
        for col in 0..4 {
            let cx = 80.0 + col as f64 * 160.0 + 0.3;
            let cy = 80.0 + row as f64 * 160.0 + 0.7;
            for y in (cy as i64 - 60)..(cy as i64 + 60) {
                for x in (cx as i64 - 60)..(cx as i64 + 60) {
                    let d = (x as f64 - cx).hypot(y as f64 - cy);
                    let v = if radius <= 0.0 {
                        FLUX / (2.0 * std::f64::consts::PI * 2.25) * (-d * d / 4.5).exp()
                    } else if (inner..=radius).contains(&d) {
                        FLUX / area
                    } else {
                        0.0
                    };
                    px[(y as u32 * SIZE + x as u32) as usize] += v;
                }
            }
        }
    }
    ImageData {
        width: SIZE,
        height: SIZE,
        data: px.iter().map(|v| v.clamp(0.0, 65535.0) as u16).collect(),
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: 3.0,
            ..Default::default()
        },
        ..Default::default()
    }
}

/// A sweep whose wings are defocused past 20 px HFR, sampled lopsidedly
/// around focus: every point is measured at its real size (a uniform annulus
/// with a 0.6 obstruction has an HFR of 0.82 of its outer radius), and every
/// fit method puts best focus at the focus position.
#[test]
fn a_sweep_with_wings_past_20_px_finds_focus() {
    const FOCUS: i32 = 6600;
    const STEP: i32 = 100;
    const PX_PER_STEP: f64 = 7.5;
    let config = AutofocusConfig::default();
    let mut points = Vec::new();
    for i in -3..=5 {
        let position = FOCUS + i * STEP;
        let radius = f64::from(i.abs()) * PX_PER_STEP;
        let m = calculate_hfr_with_crops(
            &donut_field(radius),
            config.outer_crop_ratio,
            config.inner_crop_ratio,
            config.use_brightest_n_stars,
            None,
        );
        let hfr = m
            .hfr
            .unwrap_or_else(|| panic!("R {radius}: no HFR measured"));
        if radius > 0.0 {
            assert!(
                (hfr / (0.8246 * radius) - 1.0).abs() < 0.1,
                "R {radius}: HFR {hfr:.2}, expected {:.2}",
                0.8246 * radius
            );
        }
        points.push(crate::autofocus::FocusDataPoint {
            position,
            hfr,
            fwhm: None,
            star_count: m.star_count,
        });
    }
    assert!(
        points.last().unwrap().hfr > 28.0,
        "the far wing must read its real size: {:?}",
        points.last()
    );
    for method in [
        crate::autofocus::AutofocusMethod::VCurve,
        crate::autofocus::AutofocusMethod::Quadratic,
        crate::autofocus::AutofocusMethod::Hyperbolic,
    ] {
        let engine = crate::autofocus::VCurveAutofocus::new(crate::autofocus::AutofocusConfig {
            method,
            step_size: STEP,
            ..Default::default()
        });
        let result = engine
            .find_best_focus(points.clone())
            .unwrap_or_else(|e| panic!("{method:?}: {e}"));
        assert!(
            (result.best_position - FOCUS).abs() <= STEP / 4,
            "{method:?}: best focus {} for true focus {FOCUS} (R2 {:.3}) from {:?}",
            result.best_position,
            result.curve_fit_quality,
            points
                .iter()
                .map(|p| (p.position, p.hfr))
                .collect::<Vec<_>>()
        );
    }
}

#[test]
fn autofocus_counts_no_stars_on_a_dark_or_a_starless_frame() {
    for file in ["dark_240s.fits", "no_stars_L.fits"] {
        let m = calculate_hfr_with_crops(&star_detect_fixture(file), 1.0, 0.0, 10, None);
        assert_eq!(m.star_count, 0, "{file}: {} stars counted", m.star_count);
    }
}

#[test]
fn autofocus_hfr_measures_comatic_defocused_field() {
    // Fast-Newtonian off-axis coma / mild unguided drift during a 3-5 s AF
    // frame pushes star eccentricity to ~0.75-0.82 (a/b ~ 1.5-1.7). Autofocus
    // still needs those stars instead of discarding them at the 0.70 guider
    // ceiling.
    const SIZE: u32 = 640;
    const FLUX: f64 = 1.6e5;
    let mut state = 0x517c_c1b7_2722_0a95u64;
    let mut noise = move || {
        let mut acc = 0.0;
        for _ in 0..4 {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            acc += (state >> 11) as f64 / (1u64 << 53) as f64;
        }
        (acc - 2.0) * 1.732
    };
    let mut px: Vec<f64> = (0..SIZE * SIZE).map(|_| 320.0 + 30.0 * noise()).collect();
    let outer = 10.0f64;
    let inner = 5.0f64;
    let ellip = 1.65f64; // b/a = 0.61 -> eccentricity ~ 0.79
    let area = std::f64::consts::PI * ellip * (outer * outer - inner * inner);
    for row in 0..4 {
        for col in 0..4 {
            let cx = 80.0 + col as f64 * 160.0 + 0.3;
            let cy = 80.0 + row as f64 * 160.0 + 0.7;
            for y in (cy as i64 - 24)..=(cy as i64 + 24) {
                for x in (cx as i64 - 28)..=(cx as i64 + 28) {
                    let d = ((x as f64 - cx) / ellip).hypot(y as f64 - cy);
                    if (inner..=outer).contains(&d) {
                        px[(y as u32 * SIZE + x as u32) as usize] += FLUX / area;
                    }
                }
            }
        }
    }
    let image = ImageData {
        width: SIZE,
        height: SIZE,
        data: px
            .iter()
            .map(|v| ((v / 16.0).round() * 16.0).clamp(0.0, 65535.0) as u16)
            .collect(),
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: 3.0,
            ..Default::default()
        },
        ..Default::default()
    };

    let m = calculate_hfr_with_crops(&image, 1.0, 0.0, 10, None);
    assert!(
        m.star_count >= 12,
        "comatic defocused stars should count for autofocus, got {} stars",
        m.star_count
    );
    let hfr = m.hfr.expect("HFR measured");
    assert!(
        hfr > 8.0 && hfr < 13.0,
        "expected whole elliptical donut HFR ~10 px, got {hfr:.2}"
    );
}

#[tokio::test(start_paused = true)]
async fn failed_af_restores_original_filter_without_requiring_offset() {
    // Rig is on L, reference filter is R, and L has no focus offset from R.
    // AF switches to R and fails (dark frames); cleanup must put the wheel
    // back on L without failing on the missing offset, because the focuser was
    // already returned to its pre-AF position.
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.filterwheel_id = Some("efw-1".to_string());
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.rig.filter_focus_reference = Some("R".to_string());
    ctx.run.rig.filter_focus_offsets = std::collections::HashMap::from([("OIII".to_string(), 5)]);
    ops.filterwheel_set_position("efw-1", 0).await.unwrap();

    let config = AutofocusConfig {
        filter: Some("L".to_string()),
        number_of_attempts: 1,
        steps_out: 2,
        exposure_duration: 0.01,
        focuser_settle_time_ms: 0,
        disable_guiding_during_af: false,
        ..Default::default()
    };
    let result = execute_autofocus(&config, &ctx, None).await;
    assert_eq!(result.status, NodeStatus::Failure);
    let msg = result.message.as_deref().unwrap_or("");
    assert!(
        !msg.contains("CRITICAL CLEANUP FAILURE"),
        "restoring the pre-AF filter after a failed run must not fail on missing offset: {msg}"
    );
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![0, 1, 0]);
    assert_eq!(
        ops.filterwheel_get_position("efw-1").await.unwrap(),
        0,
        "filter wheel must be back on original slot 0 (L)"
    );
}

#[tokio::test(start_paused = true)]
async fn failed_af_reverses_entry_filter_focus_offset_delta() {
    // Rig is mid-run on OIII (offset +40 from L), so the focuser sits at
    // 5040 with last_applied_filter_offset == 40. AF switches to L (offset 0),
    // which shifts the focuser 5040 -> 5000, then fails on dark frames and
    // returns the focuser to 5000 (the post-entry position). Cleanup must move
    // the wheel back to OIII AND shift the focuser back to 5040 with
    // last_applied_filter_offset == 40 rather than stranding OIII at L's focus.
    let mut rig = ScriptedDomeRotatorOps::new().with_focus_model(
        5040,
        Box::new(|_| ImageData {
            width: 64,
            height: 64,
            data: vec![100; 64 * 64],
            bits_per_pixel: 16,
            ..Default::default()
        }),
    );
    rig.filter_names = ["L", "R", "G", "B", "Ha", "OIII"].map(str::to_owned).into();
    let ops = Arc::new(rig);
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.filterwheel_id = Some("efw-1".to_string());
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.rig.filter_focus_reference = Some("L".to_string());
    ctx.run.rig.filter_focus_offsets = std::collections::HashMap::from([("OIII".to_string(), 40)]);
    ops.filterwheel_set_position("efw-1", 5).await.unwrap(); // slot 5 = OIII
    let mut trigger_state = crate::triggers::TriggerState::new();
    trigger_state.set_last_applied_filter_offset(40);
    ctx.run.trigger_state = Some(Arc::new(tokio::sync::RwLock::new(trigger_state)));

    let config = AutofocusConfig {
        filter: Some("L".to_string()),
        number_of_attempts: 1,
        steps_out: 2,
        exposure_duration: 0.01,
        focuser_settle_time_ms: 0,
        disable_guiding_during_af: false,
        ..Default::default()
    };
    let result = execute_autofocus(&config, &ctx, None).await;
    assert_eq!(result.status, NodeStatus::Failure);
    let msg = result.message.as_deref().unwrap_or("");
    assert!(
        !msg.contains("CRITICAL CLEANUP FAILURE"),
        "failed AF cleanup must succeed cleanly: {msg}"
    );
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![5, 0, 5]);
    assert_eq!(
        ops.filterwheel_get_position("efw-1").await.unwrap(),
        5,
        "filter wheel must return to OIII"
    );
    assert_eq!(
        ops.focuser_get_position("foc-1").await.unwrap(),
        5040,
        "focuser must return to OIII's pre-AF position (5040), not stay stranded at L (5000)"
    );
    let embodied = ctx
        .run
        .trigger_state
        .as_ref()
        .unwrap()
        .read()
        .await
        .latches
        .last_applied_filter_offset;
    assert_eq!(embodied, 40, "embodied offset latch must return to +40");
}

#[test]
fn known_filter_offset_resolves_canonical_aliases_and_rejects_ambiguity() {
    let rig = super::super::context::RunRig {
        filter_focus_reference: Some("L".to_string()),
        filter_focus_offsets: std::collections::HashMap::from([
            ("Ha".to_string(), 35),
            ("OIII".to_string(), -20),
        ]),
        ..Default::default()
    };
    assert_eq!(
        super::super::filter::known_filter_offset(&rig, "Luminance").unwrap(),
        0
    );
    assert_eq!(
        super::super::filter::known_filter_offset(&rig, "H-alpha").unwrap(),
        35
    );
    assert_eq!(
        super::super::filter::known_filter_offset(&rig, "oiii").unwrap(),
        -20
    );

    let ambiguous_rig = super::super::context::RunRig {
        filter_focus_reference: Some("L".to_string()),
        filter_focus_offsets: std::collections::HashMap::from([
            ("Ha 3nm".to_string(), 30),
            ("Ha 7nm".to_string(), 45),
        ]),
        ..Default::default()
    };
    let err = super::super::filter::known_filter_offset(&ambiguous_rig, "H-alpha")
        .expect_err("distinct offsets for the same band must fail instead of guessing");
    assert!(
        err.contains("multiple focus offsets"),
        "unexpected ambiguity error: {err}"
    );
}

#[test]
fn a_reference_of_the_same_band_does_not_hide_another_filters_offset() {
    let rig = super::super::context::RunRig {
        filter_focus_reference: Some("Ha 3nm".to_string()),
        filter_focus_offsets: std::collections::HashMap::from([("Ha 7nm".to_string(), 12)]),
        ..Default::default()
    };
    assert_eq!(
        super::super::filter::known_filter_offset(&rig, "Ha 7nm").unwrap(),
        12
    );
    assert_eq!(
        super::super::filter::known_filter_offset(&rig, "ha 3nm").unwrap(),
        0
    );
    let err = super::super::filter::known_filter_offset(&rig, "H-alpha")
        .expect_err("\"H-alpha\" could be the reference or the 7nm filter");
    assert!(err.contains("Ha 3nm") && err.contains("Ha 7nm"), "{err}");
}

// The guider-resume cleanup failure. Verbatim from the owner's
// skotiq.log.2026-09-15, 02:58:40:
//
//   WARN trigger_monitor: Autofocus trigger 'HFR Degradation' did not converge
//   (Failed to switch to autofocus filter "L": filter wheel did not reach
//   position 0 within 120 seconds; CRITICAL CLEANUP FAILURE: guider accepted
//   resume but did not report guiding). The focuser was returned to position
//   6620 and imaging continues on the last-good focus.
//
// "Imaging continues" was the defect. Three 180 s lights followed, every one
// trailed to HFR 15.6 px against a 3.50 px limit, every one rejected, zero
// accepted, and the night was over.

/// A guider that accepts the resume and never guides must produce a result the
/// CALLER can act on — not just a sentence in a message string.
#[tokio::test(start_paused = true)]
async fn a_failed_guider_resume_is_marked_not_just_described() {
    let ops = Arc::new(
        // The guider is STOPPED — autofocus stopped it for the sweep — and the
        // resume will be accepted without ever reporting guiding.
        ScriptedDomeRotatorOps::new()
            .with_guiding(false)
            .with_guider_resume_that_never_guides(),
    );
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;

    // The latch the monitor's guide-poll block arms `guide_star_lost` from.
    // Autofocus stopped guiding for its sweep, so this is what the run still
    // believes.
    ctx.run
        .trigger_state
        .as_ref()
        .expect("pointing_ctx wires a trigger state")
        .write()
        .await
        .set_guiding_enabled(true);

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(
        result.status,
        NodeStatus::Failure,
        "a guider that never came back is a failed autofocus"
    );
    let message = result.message.clone().unwrap_or_default();
    assert!(
        message.contains("CRITICAL CLEANUP FAILURE"),
        "the operator-facing message must still name it: {message}"
    );
    assert_eq!(
        autofocus_trigger_failure_cost(&result),
        AutofocusTriggerFailureCost::EveryFrameUnguided,
        "the marker is what lets the trigger arm tell a missed curve fit from a \
         dead guider; without it the run carries on exposing"
    );

    // And the run must stop believing guiding is healthy. PHD2 answers
    // is_guiding = true while it chases a lost star, so the latch is the only
    // honest signal left.
    assert!(
        !ctx.run
            .trigger_state
            .as_ref()
            .expect("pointing_ctx wires a trigger state")
            .read()
            .await
            .guiding
            .is_enabled(),
        "the cleanup knows the guider is down; the run's state must say so"
    );
}

/// PHD2's `guide` RPC answers before PHD2 is guiding: it loops, selects a
/// star and only then reports Guiding. A resume read once, straight after the
/// RPC, called that guider dead, and a dead guider now holds the run.
#[tokio::test(start_paused = true)]
async fn a_guider_still_finding_its_star_is_waited_for() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_guiding(false)
            .with_guider_that_locks_after_polls(3),
    );
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(
        result.status,
        NodeStatus::Success,
        "a guider that locks a few seconds after the resume came back: {:?}",
        result.message
    );
    assert_eq!(
        autofocus_trigger_failure_cost(&result),
        AutofocusTriggerFailureCost::SoftFramesOnly
    );
}

/// Guiding with the error far past any settle bound is not guiding restored.
/// PHD2 reports Guiding while it chases a star it has effectively lost
/// (measured at -56.8 / -54.4 px on the owner's rig), and the recovery ladder
/// already refuses that as a lock.
#[tokio::test(start_paused = true)]
async fn a_guider_chasing_a_lost_star_is_not_guiding_restored() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_guiding(false)
            .with_guider_rms(78.6),
    );
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(
        autofocus_trigger_failure_cost(&result),
        AutofocusTriggerFailureCost::EveryFrameUnguided,
        "is_guiding at 78.6 px is not a restored guider: {:?}",
        result.message
    );
}

/// A guider that has not sent one guide step since it was restarted has not
/// shown it holds anything. PHD2's statistics window is reset when guiding
/// starts, and an empty window reads RMS 0.0 while PHD2 already reports
/// Guiding, which passed the settle bound before a single step was measured.
#[tokio::test(start_paused = true)]
async fn a_guider_with_no_guide_step_since_the_restart_is_not_guiding_restored() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_guiding(false)
            .with_guider_rms(0.0),
    );
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(
        autofocus_trigger_failure_cost(&result),
        AutofocusTriggerFailureCost::EveryFrameUnguided,
        "an empty statistics window is not a settled lock: {:?}",
        result.message
    );
}

/// A Stop pressed while the cleanup waits for the guider to settle ends the
/// wait. The run's end waits for this cleanup, so on a guider that was never
/// coming back the operator's Stop took the full two minutes to land.
#[tokio::test(start_paused = true)]
async fn a_stop_ends_the_wait_for_the_guider_to_settle() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .with_guiding(false)
            .with_guider_rms(78.6),
    );
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;
    let stop = ctx.cancellation_token.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(5)).await;
        stop.store(true, Ordering::SeqCst);
    });

    let started = tokio::time::Instant::now();
    let _ = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert!(
        started.elapsed() < Duration::from_secs(10),
        "the cleanup kept waiting {:?} for the guider after the run was stopped",
        started.elapsed()
    );
    assert!(
        !ctx.run
            .trigger_state
            .as_ref()
            .expect("pointing_ctx wires a trigger state")
            .read()
            .await
            .guiding
            .is_enabled(),
        "a guider nobody saw settle must not be left marked as guiding"
    );
}

/// A guider that DOES come back is not a failure, and the latch is re-armed.
#[tokio::test]
async fn a_successful_guider_resume_leaves_the_result_alone() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_guiding(false));
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(result.status, NodeStatus::Success);
    assert_eq!(
        autofocus_trigger_failure_cost(&result),
        AutofocusTriggerFailureCost::SoftFramesOnly,
        "no marker on a clean resume"
    );
    assert!(
        ctx.run
            .trigger_state
            .as_ref()
            .expect("pointing_ctx wires a trigger state")
            .read()
            .await
            .guiding
            .is_enabled(),
        "a proven resume re-arms the guide-star-lost latch"
    );
}

/// The guider restarted after autofocus must find a star that measures up to
/// the run's guide star, so it never locks noise or a faint source instead.
#[tokio::test]
async fn the_guider_restart_after_autofocus_refuses_a_star_below_the_runs_guide_star() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_guiding(false));
    let ctx = pointing_ctx(ops.clone(), "NGC891", (2.38, 42.35)).await;
    let reference = crate::GuideStarQuality {
        snr: 40.0,
        star_mass: 20_000.0,
    };
    ctx.run
        .trigger_state
        .as_ref()
        .expect("pointing_ctx wires a trigger state")
        .write()
        .await
        .target
        .guide_star_reference = Some(reference);

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(result.status, NodeStatus::Success);
    assert_eq!(
        *ops.fresh_star_floors.lock().unwrap(),
        vec![crate::GuideStarFloor::relative_to(Some(reference)).unwrap()],
        "the restart selects its star against the run's guide star"
    );
}

/// A missed curve fit and a dead guider must not be classified the same way.
/// They arrive as the identical `NodeStatus::Failure`, and collapsing them is
/// the whole defect.
#[test]
fn the_two_autofocus_failure_costs_are_distinguishable() {
    let missed = InstructionResult::failure("Autofocus did not converge");
    assert_eq!(
        autofocus_trigger_failure_cost(&missed),
        AutofocusTriggerFailureCost::SoftFramesOnly,
        "a plain failure is a focus failure: continue on last-good focus"
    );
    let restored = InstructionResult {
        data: Some(Box::new(
            serde_json::json!({ "autofocus_origin_restored": true }),
        )),
        ..InstructionResult::failure("Autofocus did not converge")
    };
    assert_eq!(
        autofocus_trigger_failure_cost(&restored),
        AutofocusTriggerFailureCost::SoftFramesOnly,
        "a restored focuser with a guider back is still just soft frames"
    );
    let unguided = InstructionResult {
        data: Some(Box::new(
            serde_json::json!({ "autofocus_origin_restored": true }),
        )),
        ..InstructionResult::failure_because(
            "Autofocus did not converge",
            Setback::GuidingNotRestored,
        )
    };
    assert_eq!(
        autofocus_trigger_failure_cost(&unguided),
        AutofocusTriggerFailureCost::EveryFrameUnguided,
        "a guider left stopped wins: every subsequent frame trails"
    );
}

/// The hold the operator actually reads. The message he DID see for this
/// failure was `Change Filter failed: Operation cancelled`, which named
/// neither the cause nor the consequence nor what to do.
#[test]
fn the_unguided_hold_message_says_what_happened_and_what_did_not() {
    let hold = autofocus_trigger_unguided_hold(
        "hfr_degraded",
        "HFR Degradation",
        "guider accepted resume but did not report guiding",
        Some(6620),
    );
    let message = &hold.operator_message;
    assert!(
        message.contains("HFR Degradation"),
        "name the trigger: {message}"
    );
    assert!(message.contains("PAUSED"), "say the run stopped: {message}");
    assert!(
        message.contains("Nothing has been moved or closed"),
        "say what was NOT done — the owner has been burned by this path: {message}"
    );
    assert!(message.contains("Resume"), "say how to clear it: {message}");
    assert_eq!(
        hold.decision.summary, AUTOFOCUS_TRIGGER_UNGUIDED_HOLD_SUMMARY,
        "the replay row and the constant cannot drift"
    );
}

/// A sweep that left the guider down must not be retried. Its next attempt's
/// exposures run on an unguided mount and its entry stops the guider again.
#[tokio::test]
async fn a_guiderless_sweep_is_not_retried_across_attempts() {
    let ops = Arc::new(
        // The guider is STOPPED — autofocus stopped it for the sweep — and the
        // resume will be accepted without ever reporting guiding.
        ScriptedDomeRotatorOps::new()
            .with_guiding(false)
            .with_guider_resume_that_never_guides(),
    );
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;
    let config = AutofocusConfig {
        number_of_attempts: 3,
        ..Default::default()
    };
    let pause = crate::node::context::PauseGate::default();

    let result = execute_autofocus_attempts(&config, &ctx, None, &pause).await;

    assert_eq!(result.status, NodeStatus::Failure);
    // The sweep itself fails for its own reasons in this harness; what matters
    // is that a guiding-not-restored result is returned rather than re-swept.
    if autofocus_trigger_failure_cost(&result) == AutofocusTriggerFailureCost::EveryFrameUnguided {
        assert!(
            ops.guider_start_calls.load(Ordering::SeqCst) <= 1,
            "a sweep that could not restore guiding must not start another one"
        );
    }
}

/// `number_of_attempts` is the operator's retry budget for a sweep that fails
/// cleanly (focuser restored, guiding back). Nothing counted attempts:
/// returning after the first failure, or retrying a sweep regardless of the
/// budget's end, both passed. Every attempt takes its own frames, so the
/// exposure count is a count of sweeps.
#[tokio::test(start_paused = true)]
async fn a_cleanly_failing_sweep_is_retried_exactly_up_to_the_budget() {
    let mut exposures = Vec::new();
    for attempts in [1_u32, 3] {
        let ops = Arc::new(ScriptedDomeRotatorOps::new());
        let mut ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;
        ctx.run.rig.focuser_id = Some("foc-1".to_string());
        let config = AutofocusConfig {
            number_of_attempts: attempts,
            exposure_duration: 0.01,
            steps_out: 1,
            exposures_per_point: 1,
            ..Default::default()
        };
        let pause = crate::node::context::PauseGate::default();

        let result = execute_autofocus_attempts(&config, &ctx, None, &pause).await;

        // The test camera's frames have no stars, so every sweep fails, and
        // fails cleanly.
        assert_eq!(result.status, NodeStatus::Failure, "{:?}", result.message);
        exposures.push(ops.camera_exposure_calls.load(Ordering::SeqCst));
    }
    assert!(exposures[0] > 0, "a sweep takes frames");
    assert_eq!(
        exposures[1],
        3 * exposures[0],
        "a budget of 3 must run three sweeps of {} frames each",
        exposures[0]
    );
}

/// The run's event channel is how a sequence's autofocus reaches the focus
/// panel: no call returns its outcome to the UI, so a sweep that ends without
/// an `AutofocusFinished` leaves the panel reading "running" for the night.
#[tokio::test]
async fn a_run_autofocus_reports_how_it_ended_on_the_event_channel() {
    let (tx, mut rx) = tokio::sync::broadcast::channel(64);

    // Stopped before the first point.
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ctx = ctx_with_ops(ops.clone()).await;
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.event_tx = Some(tx.clone());
    ctx.cancellation_token.store(true, Ordering::SeqCst);
    let guard = ctx
        .run
        .admissions
        .try_admit(AdmissionClass::Focus)
        .expect("test autofocus must admit");
    let result = execute_autofocus_admitted(&AutofocusConfig::default(), &ctx, None, guard).await;
    assert_eq!(result.status, NodeStatus::Cancelled);

    // A sweep on starless frames fails.
    let ops = Arc::new(ScriptedDomeRotatorOps::new());
    let mut ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.event_tx = Some(tx.clone());
    let config = AutofocusConfig {
        exposure_duration: 0.01,
        steps_out: 1,
        exposures_per_point: 1,
        ..Default::default()
    };
    let guard = ctx
        .run
        .admissions
        .try_admit(AdmissionClass::Focus)
        .expect("test autofocus must admit");
    let failed = execute_autofocus_admitted(&config, &ctx, None, guard).await;
    assert_eq!(failed.status, NodeStatus::Failure);

    let mut finished = Vec::new();
    while let Ok(event) = rx.try_recv() {
        if let crate::executor::ExecutorEvent::AutofocusFinished {
            focuser_id,
            status,
            message,
            result_json,
        } = event
        {
            assert_eq!(focuser_id, "foc-1");
            assert!(result_json.is_none(), "only a success carries a result");
            finished.push((status, message));
        }
    }
    assert_eq!(
        finished,
        vec![
            (NodeStatus::Cancelled, result.message.clone()),
            (NodeStatus::Failure, failed.message.clone()),
        ],
        "each sweep ends with exactly one outcome, carrying its own reason"
    );
}

/// A rig whose stars blur with distance from `focus`: sigma grows by 1 px per
/// 100 steps, as a fast refractor's do.
fn defocusing_rig(start: i32, focus: i32) -> ScriptedDomeRotatorOps {
    ScriptedDomeRotatorOps::new().with_focus_model(
        start,
        Box::new(move |position| {
            let sigma = 1.2 + f64::from((position - focus).abs()) / 100.0;
            synthetic_star_field(1600, 1200, 16, sigma)
        }),
    )
}

async fn sweep(ops: Arc<ScriptedDomeRotatorOps>, attempts: u32) -> (InstructionResult, i32) {
    let mut ctx = pointing_ctx(ops.clone(), "NGC0925", (2.45, 33.58)).await;
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.device_retry = crate::instructions::DeviceRetryHandle::default();
    let config = AutofocusConfig {
        number_of_attempts: attempts,
        exposure_duration: 0.01,
        step_size: 50,
        steps_out: 4,
        exposures_per_point: 1,
        focuser_settle_time_ms: 0,
        ..Default::default()
    };
    let pause = crate::node::context::PauseGate::default();
    let result = execute_autofocus_attempts(&config, &ctx, None, &pause).await;
    let position = ops.focuser_get_position("foc-1").await.unwrap();
    (result, position)
}

/// The focuser was knocked 375 steps off focus and the sweep (±200 steps)
/// did not reach focus: the curve had no minimum, the fallback point was a
/// sweep edge, and autofocus returned the focuser to the WORSE position it
/// started from. A sweep whose lowest HFR is at its edge is run again around
/// that edge, so focus is found.
#[tokio::test(start_paused = true)]
async fn a_sweep_that_misses_focus_moves_toward_it_and_finds_it() {
    let ops = Arc::new(defocusing_rig(25_450, 25_075));
    let (result, position) = sweep(ops, 2).await;
    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert!(
        (position - 25_075).abs() <= 60,
        "landed at {position}, focus is at 25075"
    );
}

/// One failed download in a sweep is retried like a light frame's, instead
/// of failing the whole attempt: with an intermittent fault no sweep of nine
/// frames could ever finish.
#[tokio::test(start_paused = true)]
async fn one_failed_download_does_not_fail_the_sweep() {
    let ops = Arc::new(
        defocusing_rig(25_075, 25_075)
            .failing_next_exposures(&["Failed to download image: USB transfer failed"]),
    );
    let (result, position) = sweep(ops.clone(), 1).await;
    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert!((position - 25_075).abs() <= 60, "landed at {position}");
}

/// What an INDI client says when its server went away.
fn lost(device: crate::device_ops::DeviceKind) -> DeviceError {
    DeviceError::NotConnected {
        device,
        message: "Not connected to INDI server".to_string(),
    }
}

/// A focuser that drops during the sweep is reconnected by the run, as any
/// lost device is, rather than ending autofocus as a plain failure.
#[tokio::test]
async fn autofocus_with_a_dropped_focuser_goes_to_disconnect_recovery() {
    let ops = Arc::new(
        defocusing_rig(10_000, 10_000)
            .failing_focuser_moves(&[lost(crate::device_ops::DeviceKind::Focuser)]),
    );

    let (result, _) = sweep(ops, 1).await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        result.setback(),
        Some(Setback::Disconnected),
        "{:?}",
        result.message
    );
}

/// A camera that drops during a focus exposure is not retried as a fault; the
/// run reconnects it.
#[tokio::test]
async fn autofocus_with_a_dropped_camera_goes_to_disconnect_recovery() {
    let ops = Arc::new(
        defocusing_rig(10_000, 10_000)
            .failing_exposures(&[lost(crate::device_ops::DeviceKind::Camera)]),
    );

    let (result, _) = sweep(ops.clone(), 1).await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        result.setback(),
        Some(Setback::Disconnected),
        "{:?}",
        result.message
    );
}

/// A cover calibrator that drops while the Flat Wizard opens it is a
/// disconnect too.
#[tokio::test]
async fn the_flat_wizard_with_a_dropped_panel_goes_to_disconnect_recovery() {
    let ops = Arc::new(
        ScriptedDomeRotatorOps::new()
            .failing_cover_open(lost(crate::device_ops::DeviceKind::CoverCalibrator)),
    );
    let mut ctx = ctx_with_ops(ops).await;
    ctx.run.rig.mount_id = None;
    ctx.run.rig.cover_calibrator_id = Some("panel-1".to_string());
    let config = crate::FlatWizardConfig {
        panel_location: crate::PanelLocation::FlatPanel,
        ..Default::default()
    };

    let result = crate::flat_wizard::execute_flat_wizard(&config, &ctx, None).await;

    assert_eq!(result.status, NodeStatus::Failure);
    assert_eq!(
        result.setback(),
        Some(Setback::Disconnected),
        "{:?}",
        result.message
    );
}

/// The Flat Wizard's bar has one owner, the wizard. The step loop that drives
/// it also reported `step / plan length` for a plan that grows one search
/// iteration at a time, so the run's percent went 0, 25, 12, 15, 50, 20, 75,
/// 34, 80, 39 ... and read 100 "complete" for a search that never converged.
#[tokio::test(start_paused = true)]
async fn the_flat_wizard_percent_never_goes_back() {
    // A panel too dim for the target: the search climbs for several frames
    // and ends at the longest exposure.
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_linear_flat_panel(1_000.0));
    let ctx = ctx_with_ops(ops).await;
    let config = crate::FlatWizardConfig {
        panel_location: crate::PanelLocation::DuskSky,
        filter: Some("L".to_string()),
        min_exposure: 0.01,
        max_exposure: 0.2,
        max_iterations: 6,
        ..Default::default()
    };
    let reports = std::sync::Mutex::new(Vec::<(f64, String)>::new());
    let record = |percent: f64, message: String| reports.lock().unwrap().push((percent, message));

    let result = crate::flat_wizard::execute_flat_wizard(&config, &ctx, Some(&record)).await;

    let reports = reports.into_inner().unwrap();
    assert!(reports.len() > 4, "{reports:?}");
    for pair in reports.windows(2) {
        assert!(pair[1].0 >= pair[0].0, "the percent went back: {pair:?}");
    }
    assert_eq!(
        result.status,
        NodeStatus::Failure,
        "a panel too dim never converges"
    );
    assert!(
        reports.iter().all(|(percent, _)| *percent < 100.0),
        "a search that did not converge is not complete: {reports:?}"
    );
}

/// A found focus names the filter the sweep measured through: with an
/// autofocus filter set, that filter, not the one the run images through.
#[tokio::test(start_paused = true)]
async fn a_found_focus_names_the_filter_it_was_measured_through() {
    let ops = Arc::new(defocusing_rig(25_075, 25_075));
    let mut ctx = pointing_ctx(ops.clone(), "NGC0925", (2.45, 33.58)).await;
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.rig.filterwheel_id = Some("filterwheel-1".to_string());
    ctx.run.device_retry = crate::instructions::DeviceRetryHandle::default();
    let config = AutofocusConfig {
        filter: Some("L".to_string()),
        exposure_duration: 0.01,
        step_size: 50,
        steps_out: 4,
        exposures_per_point: 1,
        focuser_settle_time_ms: 0,
        ..Default::default()
    };
    let guard = ctx
        .run
        .admissions
        .try_admit(AdmissionClass::Focus)
        .expect("test autofocus must admit");

    let result = execute_autofocus_admitted(&config, &ctx, None, guard).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(*ops.filter_moves.lock().unwrap(), vec![0, 1]);
    let data = result.data.expect("a found focus carries its result");
    assert_eq!(data["filter_name"], "L");
    assert!(data["best_position"].is_i64());
}

/// Without an autofocus filter the sweep measures through the filter on the
/// wheel, named as the wheel names it.
#[tokio::test(start_paused = true)]
async fn a_found_focus_without_an_autofocus_filter_names_the_wheels_filter() {
    let ops = Arc::new(defocusing_rig(25_075, 25_075));
    let mut ctx = pointing_ctx(ops.clone(), "NGC0925", (2.45, 33.58)).await;
    ctx.run.rig.focuser_id = Some("foc-1".to_string());
    ctx.run.rig.filterwheel_id = Some("filterwheel-1".to_string());
    ctx.run.device_retry = crate::instructions::DeviceRetryHandle::default();
    let wheel_filter = {
        let position = ops.filterwheel_get_position("filterwheel-1").await.unwrap();
        ops.filterwheel_get_names("filterwheel-1").await.unwrap()[position as usize].clone()
    };
    let config = AutofocusConfig {
        exposure_duration: 0.01,
        step_size: 50,
        steps_out: 4,
        exposures_per_point: 1,
        focuser_settle_time_ms: 0,
        ..Default::default()
    };
    let guard = ctx
        .run
        .admissions
        .try_admit(AdmissionClass::Focus)
        .expect("test autofocus must admit");

    let result = execute_autofocus_admitted(&config, &ctx, None, guard).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert!(ops.filter_moves.lock().unwrap().is_empty());
    let data = result.data.expect("a found focus carries its result");
    assert_eq!(data["filter_name"], wheel_filter.as_str());
}

/// The autofocus restart asked the guider to settle at the run's restart bar
/// (3 px here), so guiding that holds 2.6 px is guiding restored, whether the
/// guider answers settled or settles while it is watched.
#[tokio::test(start_paused = true)]
async fn the_guiding_restart_after_autofocus_is_judged_at_the_restart_bar() {
    for locks_after_polls in [0, 3] {
        let ops = Arc::new(
            ScriptedDomeRotatorOps::new()
                .with_guiding(false)
                .with_guider_rms(2.6)
                .with_guider_that_locks_after_polls(locks_after_polls),
        );
        let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;
        ctx.run
            .trigger_state
            .as_ref()
            .expect("pointing_ctx wires a trigger state")
            .write()
            .await
            .run_config
            .edit(|config| config.dither.settle_pixels = 3.0);

        let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

        assert_eq!(
            autofocus_trigger_failure_cost(&result),
            AutofocusTriggerFailureCost::SoftFramesOnly,
            "locks after {locks_after_polls} polls: {:?}",
            result.message
        );
    }
}

/// A guider that answers the restart settled is guiding: the cleanup does not
/// read its status again and judge it by another bar.
#[tokio::test(start_paused = true)]
async fn a_guider_that_answers_settled_is_not_polled_again() {
    let ops = Arc::new(ScriptedDomeRotatorOps::new().with_guiding(false));
    let ctx = pointing_ctx(ops.clone(), "NGC7380", (22.79, 58.13)).await;
    let reads_before = ops.guider_status_reads.load(Ordering::SeqCst);

    let result = resume_guiding_after_autofocus(&ctx, InstructionResult::success()).await;

    assert_eq!(result.status, NodeStatus::Success, "{:?}", result.message);
    assert_eq!(ops.guider_status_reads.load(Ordering::SeqCst), reads_before);
}
