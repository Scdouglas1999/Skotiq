//! Normalization on real subs from the owner's rig (ASI1600MM, whose 12-bit
//! samples arrive as multiples of 16 ADU).

use skotiq_imaging::normalization::{estimate_normalization, CoverageMask, NormalizationConfig};
use skotiq_imaging::read_fits;

fn plane(file: &str) -> (Vec<f64>, usize, usize) {
    let path = skotiq_wire_fixtures::real_fixture("rig-2026-09-14").join(file);
    let (image, _) = read_fits(&path).unwrap_or_else(|e| panic!("{file}: {e}"));
    (
        image.samples_f64(),
        image.width as usize,
        image.height as usize,
    )
}

/// Two 2 s L subs half an hour apart: the later sky is darker and its noise
/// about 6% lower (PixInsight's IKSS reads 87.5 against 82.6 ADU). A median
/// absolute deviation reads 64 against 48 ADU, the steps of the camera.
#[test]
fn stepped_rig_subs_keep_a_continuous_scale() {
    let (reference, w, h) = plane("focused_L_0005.fits");
    let (frame, _, _) = plane("focused_L_0006.fits");
    let coeffs = estimate_normalization(
        &frame,
        &reference,
        &CoverageMask::full(w, h),
        w,
        h,
        &NormalizationConfig::default(),
    )
    .unwrap();
    assert!(
        (coeffs.scale - 1.06).abs() < 0.02,
        "scale {:.4}",
        coeffs.scale
    );
}
