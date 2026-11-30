//! The flat-exposure search: where the first test exposure goes and where
//! each measured ADU sends the next one.
//!
//! The same search as the flat-wizard screen's
//! (`FlatWizardService.calculateNextExposure` in skotiq_core); both sides are
//! held to `test_fixtures/flat_exposure_search.json`.

/// The first test exposure: the geometric middle of the range.
pub(crate) fn first_exposure(min: f64, max: f64) -> f64 {
    (min * max).sqrt().clamp(min, max)
}

/// The next test exposure after `current` measured `adu` against `target`.
///
/// The exposure is scaled by the ADU ratio, held to 1/3..3 per step, and a
/// ratio past 2 or under 1/2 is damped by 30%, so a noisy or saturated frame
/// cannot throw the search across the range. A frame with no signal goes to
/// the middle of the range.
pub(crate) fn next_exposure(current: f64, adu: f64, target: f64, min: f64, max: f64) -> f64 {
    if adu <= 0.0 {
        return (min + max) / 2.0;
    }
    let ratio = (target / adu).clamp(0.33, 3.0);
    let ratio = if !(0.5..=2.0).contains(&ratio) {
        1.0 + (ratio - 1.0) * 0.7
    } else {
        ratio
    };
    (current * ratio).clamp(min, max)
}

/// Whether the next exposure is the current one: the search is at a limit
/// of the range. At millisecond exposures a sub-millisecond step is still a
/// change.
pub(crate) fn cannot_change(current: f64, next: f64) -> bool {
    (next - current).abs() <= f64::max(1e-9, current * 1e-6)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> serde_json::Value {
        skotiq_wire_fixtures::fixture_json("flat_exposure_search.json")
    }

    #[test]
    fn the_first_exposure_is_the_screens() {
        for case in fixture()["start"].as_array().unwrap() {
            let n = |key: &str| case[key].as_f64().unwrap();
            assert_eq!(first_exposure(n("min"), n("max")), n("start"), "{case}");
        }
    }

    #[test]
    fn each_step_is_the_screens() {
        for case in fixture()["steps"].as_array().unwrap() {
            let n = |key: &str| case[key].as_f64().unwrap();
            let next = next_exposure(n("current"), n("adu"), n("target"), n("min"), n("max"));
            assert!((next - n("next")).abs() <= 1e-12, "{case}: {next}");
        }
    }
}
