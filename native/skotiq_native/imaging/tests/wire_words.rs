//! The words a stacking request names each engine choice by, held to
//! `test_fixtures/wire_words/`. The app's integration settings enums
//! (`integration_enums.dart`) read the same files. Regenerate with
//! `SKOTIQ_WRITE_FIXTURES=1 cargo test -p skotiq_imaging --test wire_words`.

use skotiq_imaging::frame_weighting::WeightFormula;
use skotiq_imaging::normalization::NormMode;
use skotiq_imaging::{Combine, DrizzleKernel, Interpolator, TransformKind};

fn pin(file: &str, words: Vec<&str>) {
    skotiq_wire_fixtures::pin_json(
        &format!("wire_words/{file}"),
        &serde_json::json!(words),
        &format!("a word in {file} changed; regenerate the fixture and update the app's enum"),
    );
}

#[test]
fn resamplers() {
    skotiq_wire_fixtures::assert_lists_every_variant!(
        Interpolator::ALL,
        [
            Interpolator::Bilinear,
            Interpolator::CatmullRom,
            Interpolator::Lanczos3
        ]
    );
    for kernel in Interpolator::ALL {
        assert_eq!(Interpolator::from_wire(kernel.as_wire()), Some(kernel));
    }
    pin(
        "resamplers.json",
        Interpolator::ALL.iter().map(|k| k.as_wire()).collect(),
    );
}

#[test]
fn transform_models() {
    skotiq_wire_fixtures::assert_lists_every_variant!(
        TransformKind::ALL,
        [
            TransformKind::Similarity,
            TransformKind::Affine,
            TransformKind::Homography
        ]
    );
    for kind in TransformKind::ALL {
        assert_eq!(TransformKind::from_wire(kind.as_wire()), Some(kind));
    }
    pin(
        "transform_models.json",
        TransformKind::ALL.iter().map(|k| k.as_wire()).collect(),
    );
}

#[test]
fn drizzle_kernels() {
    skotiq_wire_fixtures::assert_lists_every_variant!(
        DrizzleKernel::ALL,
        [
            DrizzleKernel::Square,
            DrizzleKernel::Gaussian,
            DrizzleKernel::Point
        ]
    );
    for kernel in DrizzleKernel::ALL {
        assert_eq!(DrizzleKernel::from_wire(kernel.as_wire()), Some(kernel));
    }
    pin(
        "drizzle_kernels.json",
        DrizzleKernel::ALL.iter().map(|k| k.as_wire()).collect(),
    );
}

#[test]
fn combine_modes() {
    skotiq_wire_fixtures::assert_lists_every_variant!(
        Combine::ALL,
        [Combine::Mean, Combine::Median]
    );
    for combine in Combine::ALL {
        assert_eq!(Combine::from_wire(combine.as_wire()), Some(combine));
    }
    pin(
        "combine_modes.json",
        Combine::ALL.iter().map(|c| c.as_wire()).collect(),
    );
}

#[test]
fn weight_formulas() {
    let all = [
        WeightFormula::Snr,
        WeightFormula::SnrSquared,
        WeightFormula::FwhmInverse,
        WeightFormula::Custom {
            snr_pow: 2.0,
            fwhm_pow: 1.0,
            ecc_pow: 0.5,
        },
    ];
    skotiq_wire_fixtures::assert_lists_every_variant!(
        all,
        [
            WeightFormula::Snr,
            WeightFormula::SnrSquared,
            WeightFormula::FwhmInverse,
            WeightFormula::Custom { .. }
        ]
    );
    for formula in all {
        assert_eq!(
            WeightFormula::from_wire(formula.as_wire(), 2.0, 1.0, 0.5),
            Some(formula)
        );
    }
    pin(
        "weight_formulas.json",
        all.iter().map(WeightFormula::as_wire).collect(),
    );
}

#[test]
fn normalization_modes() {
    let all = [NormMode::Global, NormMode::Local { rows: 4, cols: 6 }];
    skotiq_wire_fixtures::assert_lists_every_variant!(
        all,
        [NormMode::Global, NormMode::Local { .. }]
    );
    for mode in all {
        assert_eq!(NormMode::from_wire(mode.as_wire(), 4, 6), Some(mode));
    }
    pin(
        "normalization_modes.json",
        all.iter().map(NormMode::as_wire).collect(),
    );
}
