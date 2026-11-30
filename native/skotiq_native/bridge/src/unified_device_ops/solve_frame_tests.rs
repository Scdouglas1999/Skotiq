//! The FITS file a polar alignment frame is solved from.

fn raw_frame(width: u32, height: u32, data: Vec<u16>) -> skotiq_device::ImageData {
    skotiq_device::ImageData {
        width,
        height,
        data,
        bits_per_pixel: 16,
        metadata: skotiq_device::ImageMetadata {
            exposure_time: 2.0,
            gain: Some(139),
            offset: Some(21),
            timestamp: chrono::Utc::now(),
            ..Default::default()
        },
        ..Default::default()
    }
}

/// The solver reads the frame the camera delivered, sample for sample, not
/// the stretched 8-bit preview the screen draws: a star 40 ADU above a 1000
/// ADU sky and the difference between two bright stars both survive.
#[tokio::test]
async fn the_solve_frame_is_the_cameras_own_samples() {
    use crate::solver::SolveHints;

    let (width, height) = (16u32, 8u32);
    let mut data = vec![1000u16; (width * height) as usize];
    data[3 * width as usize + 4] = 1040;
    data[5 * width as usize + 10] = 52_000;
    data[5 * width as usize + 11] = 61_000;

    let path = crate::util::temp_fits::create_unique_temp_fits_path("polar_raw_solve_test");
    let path_str = path.to_string_lossy().to_string();
    super::plate_solve::write_solve_frame(
        raw_frame(width, height, data.clone()),
        &path_str,
        &SolveHints::default(),
    )
    .await
    .expect("solve frame write");

    let (image, header) = skotiq_imaging::read_frame(&path).expect("read back the solve frame");
    let _ = std::fs::remove_file(&path);
    assert_eq!((image.width, image.height), (width, height));
    assert_eq!(image.as_u16(), Some(data));
    assert_eq!(header.get_float("EXPTIME"), Some(2.0));
    assert_eq!(header.get_int("GAIN"), Some(139));
}

/// The frame polar alignment hands the solver must carry the field scale the
/// operator already configured. Without `FOCALLEN` and the
/// binned pixel pitch, ASTAP has no scale to work from and sweeps its
/// field-of-view ladder — the slow path that fails on fields it would
/// otherwise solve, three times per alignment run.
#[tokio::test]
async fn the_solve_frame_carries_the_field_scale_hints() {
    use crate::solver::SolveHints;

    let path = crate::util::temp_fits::create_unique_temp_fits_path("polar_hint_test");
    let path_str = path.to_string_lossy().to_string();
    // A 416 mm scope and a 3.76 um sensor binned 2x2 — the operator's own
    // profile entry and what the camera reports.
    let hints = SolveHints {
        focal_length_mm: Some(416.0),
        pixel_size_um: Some((3.76, 3.76)),
        binning: (2, 2),
    };
    super::plate_solve::write_solve_frame(raw_frame(8, 6, vec![500; 48]), &path_str, &hints)
        .await
        .expect("solve frame write");

    let (_data, header) = skotiq_imaging::read_frame(&path).expect("read back the solve frame");
    let _ = std::fs::remove_file(&path);
    assert_eq!(header.get_float("FOCALLEN"), Some(416.0));
    let xpixsz = header.get_float("XPIXSZ").expect("XPIXSZ card");
    let ypixsz = header.get_float("YPIXSZ").expect("YPIXSZ card");
    assert!(
        (xpixsz - 7.52).abs() < 1e-6 && (ypixsz - 7.52).abs() < 1e-6,
        "a 3.76 um sensor binned 2x2 has 7.52 um effective pixels, got {xpixsz} x {ypixsz}"
    );
}

/// A rig that reports neither optic nor pitch contributes no card, and the
/// solver behaves exactly as it did before — no invented numbers.
#[tokio::test]
async fn the_solve_frame_omits_scale_cards_when_nothing_is_known() {
    use crate::solver::SolveHints;

    let path = crate::util::temp_fits::create_unique_temp_fits_path("polar_hint_absent_test");
    let path_str = path.to_string_lossy().to_string();
    super::plate_solve::write_solve_frame(
        raw_frame(4, 4, vec![0; 16]),
        &path_str,
        &SolveHints::default(),
    )
    .await
    .expect("solve frame write");

    let (_data, header) = skotiq_imaging::read_frame(&path).expect("read back the solve frame");
    let _ = std::fs::remove_file(&path);
    assert_eq!(header.get_float("FOCALLEN"), None);
    assert_eq!(header.get_float("XPIXSZ"), None);
}
