use super::*;

#[test]
fn vignetted_sky_and_faint_outer_structure_survive_the_live_preview() {
    let side = 256usize;
    // Equal sky behind a lopsided illumination gradient. Two diffuse objects
    // of equal surface brightness lie near the center and near the dim rim.
    for channels in [1, 3] {
        let mut pixels = Vec::new();
        for y in 0..side {
            for x in 0..side {
                let nx = 2.0 * x as f64 / 255.0 - 1.0;
                let ny = 2.0 * y as f64 / 255.0 - 1.0;
                let sky = 4100.0 + 55.0 * nx - 320.0 * nx * nx - 240.0 * ny * ny;
                let object = [(100., 110.), (32., 30.)]
                    .into_iter()
                    .map(|(cx, cy)| {
                        24.0 * (-((x as f64 - cx).powi(2) + (y as f64 - cy).powi(2)) / 60.0).exp()
                    })
                    .sum::<f64>();
                let noise = ((31 * x + 19 * y) % 17) as f64 - 8.0;
                let star = if (x + 29 * y) % 251 == 0 { 7000.0 } else { 0.0 };
                for c in 0..channels {
                    pixels.push(((sky + object + noise + star) * (1 + c) as f64) as f32);
                }
            }
        }
        let image = render_preview(side as u32, side as u32, channels, &pixels, 5, 128).unwrap();
        for c in 0..channels as usize {
            let median = |cx: usize, cy: usize| {
                let mut patch: Vec<u8> = (cy - 2..=cy + 2)
                    .flat_map(|y| (cx - 2..=cx + 2).map(move |x| (y * 128 + x) * 4 + c))
                    .map(|p| image.rgba[p])
                    .collect();
                patch.sort_unstable();
                patch[patch.len() / 2]
            };
            let sky =
                [(7, 9), (119, 12), (11, 120), (120, 118), (71, 62)].map(|(x, y)| median(x, y));
            assert!(
                sky.iter().all(|v| (15..=85).contains(v)),
                "sky levels {sky:?}"
            );
            assert!(
                sky.iter().max().unwrap() - sky.iter().min().unwrap() < 18,
                "sky levels {sky:?}"
            );
            for (cx, cy) in [(50, 55), (16, 15)] {
                assert!(
                    median(cx, cy) > median(cx + 12, cy) + 20,
                    "diffuse object at ({cx},{cy})"
                );
            }
        }
    }
}

#[test]
fn a_localized_cloud_of_emission_on_flat_sky_is_not_a_field_gradient() {
    let mut field = vec![1200.0; 192 * 192];
    for (p, v) in field.iter_mut().enumerate() {
        let (x, y) = (p % 192, p / 192);
        let r2 = (x as f64 - 94.0).powi(2) + (y as f64 - 101.0).powi(2);
        *v += (500.0 * (-r2 / 300.0).exp()) as f32;
    }
    assert!(fit_sky(&field, 192, 192, 1, 0).is_none());
    for row in field.chunks_mut(192) {
        row[..112].fill(0.0);
    }
    assert!(fit_sky(&field, 192, 192, 1, 0).is_none());
    let image = render_preview(192, 192, 1, &field, 5, 0).unwrap();
    assert!(image
        .rgba
        .as_chunks::<{ 192 * 4 }>()
        .0
        .iter()
        .all(|row| row[..112 * 4]
            .as_chunks::<4>()
            .0
            .iter()
            .all(|p| *p == [0, 0, 0, 255])));
}

#[test]
fn low_surface_brightness_arms_remain_distinct_from_the_interarm_disk() {
    // The arm signal is about half a native pixel's noise. A display can
    // preserve the sky histogram and still leave those arms invisible.
    let (width, height) = (768, 576);
    let mut pixels = Vec::with_capacity(width * height);
    let mut state = 5249u32;
    for y in 0..height {
        for x in 0..width {
            let (nx, ny) = normalize_xy(x as f64, y as f64, width as u32, height as u32);
            let r = nx.hypot(ny);
            let phase = 2.0 * (ny.atan2(nx) - 7.0 * r);
            let disk = (-r * r / 0.035).exp();
            let galaxy = disk * (48.0 + 40.0 * phase.cos());
            let sky = 4200.0 - 390.0 * nx * nx - 210.0 * ny * ny
                + 120.0 * nx.powi(4)
                + 65.0 * nx * ny * ny;
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            let noise = (f64::from(state) / f64::from(u32::MAX) - 0.5) * 205.0;
            pixels.push((galaxy + sky + noise) as f32);
        }
    }
    let image = render_preview(width as u32, height as u32, 1, &pixels, 5, 192).unwrap();
    let (mut arm, mut gap, mut outer_sky) = (Vec::new(), Vec::new(), Vec::new());
    for (p, rgba) in image.rgba.as_chunks::<4>().0.iter().enumerate() {
        let (x, y) = normalize_xy(
            ((p % 192) * 4) as f64 + 1.5,
            ((p / 192) * 4) as f64 + 1.5,
            width as u32,
            height as u32,
        );
        let r = x.hypot(y);
        let phase = (2.0 * (y.atan2(x) - 7.0 * r)).cos();
        if (0.07..0.18).contains(&r) {
            if phase > 0.6 {
                arm.push(rgba[0]);
            }
            if phase < -0.6 {
                gap.push(rgba[0]);
            }
        } else if r > 0.8 {
            outer_sky.push(rgba[0]);
        }
    }
    let median = |values: &mut Vec<u8>| {
        values.sort_unstable();
        values[values.len() / 2]
    };
    let (arm, gap, sky) = (median(&mut arm), median(&mut gap), median(&mut outer_sky));
    assert!(
        (9..=22).contains(&(i16::from(arm) - i16::from(gap))),
        "arm {arm}, interarm {gap}, sky {sky}"
    );
    assert!(arm > sky + 12, "arm {arm}, sky {sky}");
    assert!(outer_sky[outer_sky.len() / 100] > 4, "dark sky clipped");
}

#[test]
fn preview_noise_filter_preserves_isolated_high_signal_and_empty_neighbors() {
    let mut patch = vec![100.0; 32 * 32];
    let center = 16 * 32 + 16;
    patch[center] = 1000.0;
    let result = denoise_strip(&patch, 32, 32, 20.0, [17.82, 4.02, 1.72]).unwrap();
    assert!((result[center] - 1000.0).abs() < 1.0);
    patch[center] = 110.0;
    let result = denoise_strip(&patch, 32, 32, 20.0, [17.82, 4.02, 1.72]).unwrap();
    assert!((100.0..105.0).contains(&result[center]));
    patch[center + 1] = f64::NAN;
    let result = denoise_strip(&patch, 32, 32, 20.0, [17.82, 4.02, 1.72]).unwrap();
    assert_eq!(result[center], 110.0);
    assert!(result[center + 1].is_nan());
}

#[test]
fn a_broad_central_target_cannot_steer_the_nonparabolic_sky_correction() {
    let side = 512;
    let sky_level = |x: f64, y: f64| {
        4000.0 - 600.0 * x * x - 300.0 * y * y + 225.0 * x.powi(4) + 80.0 * x * y * y
    };
    let mut blank = Vec::with_capacity(side * side);
    let mut with_target = Vec::with_capacity(side * side);
    for i in 0..side * side {
        let (x, y) = normalize_xy(
            (i % side) as f64,
            (i / side) as f64,
            side as u32,
            side as u32,
        );
        let sky = sky_level(x, y) as f32;
        let target = 180.0 * (1.0 - (x * x + y * y) / 0.30f64.powi(2)).max(0.0);
        blank.push(sky);
        with_target.push(sky + target as f32);
    }
    let clean = fit_sky(&blank, side, side, 1, 0).unwrap();
    let framed = fit_sky(&with_target, side, side, 1, 0).unwrap();
    let mut sky_levels = Vec::new();
    // Independent samples span the rim, including regions a quadratic misses.
    for row in 0..20 {
        for col in 0..20 {
            let x = (col as f64 + 0.3) / 10.0 - 1.0;
            let y = (row as f64 + 0.7) / 10.0 - 1.0;
            assert_eq!(clean.variation(x, y), framed.variation(x, y));
            if x.hypot(y) > 0.5 {
                sky_levels.push(sky_level(x, y) - framed.variation(x, y));
            }
        }
    }
    sky_levels.sort_unstable_by(f64::total_cmp);
    let span = percentile_lower_rank(&sky_levels, 0.95) - percentile_lower_rank(&sky_levels, 0.05);
    assert!(span < 25.0, "residual sky span {span:.1} ADU");
}

#[test]
fn a_deep_stack_keeps_the_sky_dark_without_clipping_it_or_hiding_the_target() {
    let side = 512;
    let mut state = 137u32;
    let mut data = Vec::with_capacity(side * side);
    for y in 0..side {
        for x in 0..side {
            let (nx, ny) = normalize_xy(x as f64, y as f64, side as u32, side as u32);
            let target = 55.0 * (-(nx * nx + ny * ny) * 120.0).exp();
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            let noise = 110.0 * (f64::from(state) / f64::from(u32::MAX) - 0.5);
            data.push((4300.0 + 70.0 * nx - 90.0 * ny * ny + noise + target) as f32);
        }
    }
    let preview = render_preview(side as u32, side as u32, 1, &data, 27, 256).unwrap();
    let mut sky = Vec::new();
    let mut core = Vec::new();
    for (index, pixel) in preview.rgba.as_chunks::<4>().0.iter().enumerate() {
        let r = (index % 256).abs_diff(128).max((index / 256).abs_diff(128));
        if (35..114).contains(&r) {
            sky.push(pixel[0]);
        } else if r < 5 {
            core.push(pixel[0]);
        }
    }
    sky.sort_unstable();
    core.sort_unstable();
    let mid = sky[sky.len() / 2];
    assert!((20..=34).contains(&mid), "sky median {mid}/255");
    assert!(
        sky[sky.len() * 9 / 10] < mid + 17,
        "sky noise dominates the display"
    );
    assert!(sky[sky.len() / 100] >= 4, "sky clipped to black");
    assert!(
        (16..=55).contains(&(i16::from(core[core.len() / 2]) - i16::from(mid))),
        "core {} against sky {mid}",
        core[core.len() / 2]
    );
}

#[test]
fn dark_impulses_do_not_punch_holes_beside_stars_in_the_preview() {
    let mut field = vec![4000.; 48 * 48];
    for y in 0..48 {
        for x in 0..48 {
            let r2 = (x as f64 - 18.).powi(2) + (y as f64 - 24.).powi(2);
            field[y * 48 + x] += 4500.0 * (-r2 / 8.0).exp();
            if x > 28 && x < 35 {
                field[y * 48 + x] -= 150.0;
            }
        }
    }
    let pit = 24 * 48 + 25;
    field[pit] -= 200.0;
    let rendered = denoise_strip(&field, 48, 48, 20.0, [17.82, 4.02, 1.72]).unwrap();
    assert!(
        rendered[pit] > 3960.0,
        "isolated dark pixel {}",
        rendered[pit]
    );
    assert!(rendered[24 * 48 + 32] < 3890.0, "resolved dark lane erased");
    assert!(rendered[24 * 48 + 18] > 8400.0, "stellar peak attenuated");
    let curve = LiveStackChannelStretch::Sky {
        median: 4000.0,
        scale: 30.0,
        white: 65535.0,
        noise: 20.0,
    };
    let levels = [3500., 3880., 3970., 4000.].map(|v| curve.apply(v));
    assert!(
        levels[0] >= 16 && levels.windows(2).all(|p| p[0] < p[1]),
        "sky shadow levels {levels:?}"
    );
}

#[test]
fn display_limits_a_single_pixel_pit_but_preserves_connected_dark_lanes() {
    let mut tile = [80u8; 9];
    tile[4] = 30;
    assert_eq!(soften_isolated_shadow(&tile, 3, 4), 64);
    tile[0] = 32;
    tile[8] = 31;
    assert_eq!(soften_isolated_shadow(&tile, 3, 4), 30);
    tile[4] = 220;
    assert_eq!(soften_isolated_shadow(&tile, 3, 4), 220);
    tile[4] = 0;
    assert_eq!(soften_isolated_shadow(&tile, 3, 4), 0);
}

#[test]
fn natural_stretch_has_no_contrast_surge_above_the_sky() {
    let curve = LiveStackChannelStretch::Sky {
        median: 4000.,
        scale: 30.,
        white: 65535.,
        noise: 30.,
    };
    let levels = [0., 0.5, 1., 1.5, 2., 2.5, 3., 3.5, 4.].map(|z| curve.apply(4000. + 30. * z));
    assert_eq!(levels[0], 29);
    assert!(
        levels
            .windows(2)
            .all(|pair| (1..=14).contains(&(i16::from(pair[1]) - i16::from(pair[0])))),
        "midtones {levels:?}"
    );
    assert_eq!(curve.apply(65535.), 255);
}
