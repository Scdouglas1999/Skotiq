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
